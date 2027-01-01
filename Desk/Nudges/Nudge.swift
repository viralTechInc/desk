import Foundation

/// What the background check may read. Each one is the person's to switch off.
enum NudgeSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case calendar, todos, mail, memory, recap
    var id: String { rawValue }
}

/// What a Yes does. Nothing else can come out of a check, and the question on screen is written
/// from this rather than by the model, so a Yes never does something the question didn't say.
enum NudgeAction: Codable, Hashable, Sendable {
    case todo(text: String, day: LocalDate, mail: TaskMailLink?, idea: NudgeIdea?)
    case event(title: String, day: LocalDate, start: Int, end: Int)
    /// Puts a to-do that already exists on a day.
    case plan(task: UUID, text: String, day: LocalDate)

    var text: String {
        switch self {
        case .todo(let text, _, _, _), .plan(_, let text, _): text
        case .event(let title, _, _, _): title
        }
    }

    var mail: TaskMailLink? {
        if case .todo(_, _, let mail, _) = self { return mail }
        return nil
    }

    func question(today: LocalDate, calendar: DeskCalendar) -> String {
        func named(_ day: LocalDate) -> String {
            let name = calendar.nearDayString(day, today: today)
            return calendar.days(from: today, to: day) <= 1 ? name.lowercased() : name
        }
        switch self {
        case .todo(let text, let day, _, _):
            return day <= today ? "Add “\(text)” to today's to-dos?" : "Add “\(text)” to your to-dos for \(named(day))?"
        case .event(let title, let day, let start, let end):
            return "Put “\(title)” on your calendar \(named(day)), \(TimeFormat.range(start, end))?"
        case .plan(_, let text, let day):
            return "Plan “\(text)” for \(named(day))?"
        }
    }
}

/// An idea in a day's screen recap, so the recap can show it was taken up.
struct NudgeIdea: Codable, Hashable, Sendable {
    var id: UUID
    var date: LocalDate
}

/// One suggestion: what it would do, why, and what the person said.
struct Nudge: Codable, Hashable, Identifiable, Sendable {
    enum Answer: String, Codable, Sendable {
        case yes, no
        /// Never answered, or no longer possible.
        case lapsed
    }

    var id = UUID()
    var action: NudgeAction
    var why: String
    var createdAt: Date
    /// Everything the check that made it had read. A later check is only told about it when it
    /// may read all of that too.
    var sources: Set<NudgeSource>
    var answer: Answer?
    var answeredAt: Date?
}

/// A model's suggestion as it wrote it, before anything is checked.
struct RawNudge: Hashable, Sendable {
    var action = ""
    var text = ""
    var day = ""
    var start = ""
    var end = ""
    var from = ""
    var why = ""
}

/// Something in the digest a suggestion can point back to.
enum NudgeRef: Hashable, Sendable {
    case mail(TaskMailLink)
    case task(UUID, text: String)
    case idea(NudgeIdea)
    /// An event or a memory: a reason for a to-do, with nothing to link to.
    case background
}

enum NudgeRules {
    static let furthestDay = 60
    static let longestText = 160

    /// Turns a model's words into something Desk can do, or nothing when a part is missing or wrong.
    /// It has to name what it rests on, because small models make things up when nothing was missed,
    /// and an event's time has to be in the email it cites (`lines` holds what each label said).
    static func action(_ raw: RawNudge, refs: [String: NudgeRef], lines: [String: String] = [:], now: Date, calendar: DeskCalendar) -> NudgeAction? {
        let today = calendar.today(now: now)
        let label = raw.from.uppercased().filter { $0.isLetter || $0.isNumber }
        guard let ref = refs[label] else { return nil }
        var text = MemoryText.oneLine(raw.text)
        while text.hasSuffix(".") { text.removeLast() }
        let givenDay = raw.day.trimmingCharacters(in: .whitespaces)
        // Some models write "Wednesday 2026-11-04".
        let written = givenDay.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression).map { String(givenDay[$0]) } ?? givenDay
        let day = try? CalendarTools.date(written, "day", calendar)
        if let day, day < today || calendar.days(from: today, to: day) > furthestDay { return nil }

        switch raw.action.lowercased().trimmingCharacters(in: .whitespaces) {
        case "todo":
            guard !text.isEmpty, text.count <= longestText, givenDay.isEmpty || day != nil else { return nil }
            switch ref {
            case .task: return nil // it is a to-do already
            case .mail(let link): return .todo(text: text, day: day ?? today, mail: link, idea: nil)
            case .idea(let idea): return .todo(text: text, day: day ?? today, mail: nil, idea: idea)
            case .background: return .todo(text: text, day: day ?? today, mail: nil, idea: nil)
            }
        case "event":
            guard !text.isEmpty, text.count <= longestText, let day, case .mail = ref,
                  let start = try? CalendarTools.minutes(raw.start, "start"), mentions(start, in: lines[label] ?? "") else { return nil }
            let end = (try? CalendarTools.minutes(raw.end, "end")) ?? min(start + 60, TimeRules.dayMinutes)
            guard end - start >= TimeRules.minimumDuration, day > today || start > calendar.minutesFromMidnight(now) else { return nil }
            return .event(title: text, day: day, start: start, end: end)
        case "plan":
            guard case .task(let id, let words) = ref, let day else { return nil }
            return .plan(task: id, text: words, day: day)
        default:
            return nil
        }
    }

    /// Whether a text gives this time: 14:00, 14h, 2 pm, 2:30 PM, noon.
    static func mentions(_ minutes: Int, in text: String) -> Bool {
        let h = minutes / 60, m = minutes % 60, h12 = h % 12 == 0 ? 12 : h % 12
        let mm = String(format: "%02d", m)
        var forms = ["0?\(h) ?[:hH.] ?\(mm)(?!\\d)", "\(h12)[:.]\(mm) ?\(h < 12 ? "a" : "p")\\.?m"]
        if m == 0 { forms += ["0?\(h) ?h(?![a-z0-9])", "\(h12) ?\(h < 12 ? "a" : "p")\\.?m"] }
        if minutes == 720 { forms += ["noon", "midi"] }
        return text.range(of: "(?<![0-9A-Za-z:])(\(forms.joined(separator: "|")))", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether the person was already asked this, in these or other words.
    static func wasAsked(_ action: NudgeAction, in asked: [Nudge], now: Date) -> Bool {
        asked.contains { old in
            let age = now.timeIntervalSince(old.createdAt)
            switch (action, old.action) {
            case (.plan(let a, _, _), .plan(let b, _, _)):
                return a == b && age < 7 * 86_400
            case (.todo(let a, _, let mailA, _), .todo(let b, _, let mailB, _)):
                guard age < 30 * 86_400 else { return false }
                if let mailA, let mailB { return mailA.account == mailB.account && mailA.id == mailB.id }
                return isClose(a, b)
            case (.event(let a, let dayA, _, _), .event(let b, let dayB, _, _)):
                return dayA == dayB && isClose(a, b)
            default:
                return false
            }
        }
    }

    /// Two short lines that say about the same thing.
    static func isClose(_ a: String, _ b: String) -> Bool {
        let x = MemorySearch.terms(a), y = MemorySearch.terms(b)
        guard !x.isEmpty, !y.isEmpty else { return MemoryText.key(a) == MemoryText.key(b) }
        let shared = x.filter { term in y.contains { MemorySearch.match(term, $0) > 0 } }.count
        return Double(shared) / Double(max(x.count, y.count)) >= 0.6
    }
}

/// The suggestions and the last check on disk, beside the planner. Never in the planner's
/// database, its backups, the sync folder or a partner's file, and left out of Time Machine.
struct NudgeArchive: Sendable {
    struct Contents: Codable {
        var nudges: [Nudge] = []
        var lastCheck: NudgeCheck?
        /// Emails already looked at one by one (`MailItem.id`), so each is judged once.
        var readMail: [String]?
    }

    let root: URL
    private var file: URL { root.appendingPathComponent("suggestions.json") }

    func load() -> Contents {
        guard let data = try? Data(contentsOf: file) else { return Contents() }
        return (try? JSONDecoder().decode(Contents.self, from: data)) ?? Contents()
    }

    func save(_ contents: Contents) throws {
        if !FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var folder = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        try JSONEncoder().encode(contents).write(to: file, options: .atomic)
    }
}

/// A check that went through: when, by which model, and what it had read.
struct NudgeCheck: Codable, Hashable, Sendable {
    var at: Date
    var model: String
    var isLocal: Bool
    var sources: Set<NudgeSource>
    /// Stamp of what was read, so the same desk isn't sent twice.
    var fingerprint: String
}
