import Foundation

// The weekly review's "check my week" step: what the model is shown, what it may answer
// with, and the pure helpers around both. Nothing here talks to a model; see
// `AppleWeekAdvisor` and `ClaudeWeekAdvisor`.

/// A span of minutes within one day.
struct MinuteSpan: Hashable, Sendable {
    var start: Int
    var end: Int
    var duration: Int { end - start }
}

/// Everything the advisor sees, already reduced to text-friendly pieces.
struct WeekPlanContext: Sendable {
    struct Entry: Sendable {
        var title: String
        var startMinutes: Int
        var endMinutes: Int
        /// "block" for my own plan, "meeting" for a calendar event.
        var kind: String
        var category: BlockCategory?
    }

    struct Day: Sendable {
        var date: LocalDate
        var weekdayName: String
        var entries: [Entry]
        var freeSlots: [MinuteSpan]
    }

    var today: LocalDate
    var reviewedWeekLabel: String
    var planningWeekLabel: String
    var review: WeekReview?
    var reviewedIntentions: [String]
    var reviewedTasksDone: Int
    var reviewedTasksOpen: [String]
    var planningIntentions: [String]
    var planningTasks: [String]
    var days: [Day]
    var visibleStartMinutes: Int
    var visibleEndMinutes: Int

    var planningDates: Set<LocalDate> { Set(days.map(\.date)) }

    /// The context as compact text. `limit` caps the result; long answers are trimmed first.
    func rendered(limit: Int) -> String {
        func clean(_ s: String, _ max: Int) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " / ")
            return t.count <= max ? t : String(t.prefix(max - 1)) + "…"
        }
        let answerLimit = limit > 6000 ? 1200 : 280
        var lines: [String] = []
        lines.append("Today: \(today.isoString). Reviewing: \(reviewedWeekLabel). Planning: \(planningWeekLabel).")
        let clock = WeekPlanner.clock24
        lines.append("Visible hours: \(clock(visibleStartMinutes))–\(clock(visibleEndMinutes)). Categories: \(BlockCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
        lines.append("")
        lines.append("WEEK IN REVIEW")
        let intentions = reviewedIntentions.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !intentions.isEmpty { lines.append("Intentions: " + intentions.map { clean($0, 120) }.joined(separator: "; ")) }
        var tasks = "Tasks: \(reviewedTasksDone) done"
        if !reviewedTasksOpen.isEmpty { tasks += ", still open: " + reviewedTasksOpen.prefix(8).map { clean($0, 80) }.joined(separator: "; ") }
        lines.append(tasks)
        if let energy = review?.energy { lines.append("Energy: \(energy)/5") }
        for q in WeekReview.lookingBack {
            let a = review?.answer(q.id) ?? ""
            if !a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append("\(q.prompt) \(clean(a, answerLimit))") }
        }
        lines.append("")
        lines.append("NEXT WEEK")
        let next = planningIntentions.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !next.isEmpty { lines.append("Intentions: " + next.map { clean($0, 120) }.joined(separator: "; ")) }
        if !planningTasks.isEmpty { lines.append("Tasks: " + planningTasks.prefix(12).map { clean($0, 80) }.joined(separator: "; ")) }
        for q in WeekReview.lookingAhead {
            let a = review?.answer(q.id) ?? ""
            if !a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append("\(q.prompt) \(clean(a, answerLimit))") }
        }
        lines.append("")
        lines.append("PLAN FOR NEXT WEEK (block = my own plan, meeting = calendar event)")
        for day in days {
            var parts: [String] = []
            for e in day.entries {
                let tag = e.kind == "meeting" ? "meeting" : "block, \(e.category?.rawValue ?? "work")"
                parts.append("\(clock(e.startMinutes))–\(clock(e.endMinutes)) \(clean(e.title, 40)) (\(tag))")
            }
            let planned = parts.isEmpty ? "nothing planned" : parts.joined(separator: "; ")
            let free = day.freeSlots.isEmpty ? "none" : day.freeSlots.map { "\(clock($0.start))–\(clock($0.end))" }.joined(separator: ", ")
            lines.append("\(day.weekdayName) \(day.date.isoString): \(planned). Free: \(free).")
        }
        var text = lines.joined(separator: "\n")
        if text.count > limit { text = String(text.prefix(limit - 1)) + "…" }
        return text
    }
}

/// Pure planning helpers.
enum WeekPlanner {
    /// The open stretches of at least `minimum` minutes between `from` and `to` once the
    /// `busy` spans are taken out. Overlapping busy spans are merged first.
    static func freeSlots(busy: [MinuteSpan], from: Int, to: Int, minimum: Int = 45) -> [MinuteSpan] {
        let sorted = busy.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var merged: [MinuteSpan] = []
        for span in sorted {
            if let last = merged.last, span.start <= last.end {
                merged[merged.count - 1].end = max(last.end, span.end)
            } else {
                merged.append(span)
            }
        }
        var result: [MinuteSpan] = []
        var cursor = from
        for span in merged where span.end > from && span.start < to {
            if span.start - cursor >= minimum { result.append(MinuteSpan(start: cursor, end: span.start)) }
            cursor = max(cursor, span.end)
        }
        if to - cursor >= minimum { result.append(MinuteSpan(start: cursor, end: to)) }
        return result
    }

    /// Whether a new block at `span` can join the day's `entries`: no overlap with a meeting,
    /// and any block it overlaps must contain it whole (then it nests inside that block).
    static func fits(_ span: MinuteSpan, among entries: [WeekPlanContext.Entry]) -> Bool {
        for e in entries where span.start < e.endMinutes && e.startMinutes < span.end {
            if e.kind == "meeting" { return false }
            let contained = e.startMinutes <= span.start && e.endMinutes >= span.end
                && (e.endMinutes - e.startMinutes) > span.duration
            if !contained { return false }
        }
        return true
    }

    /// Minutes from midnight as "HH:MM" on a 24-hour clock, the form the model is asked to use.
    static func clock24(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// "9:30", "09:30", "9", "9h30", "14h" → minutes from midnight (24-hour clock).
    static func minutes(from text: String) -> Int? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "h", with: ":")
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard let h = Int(parts.first ?? ""), (0...24).contains(h) else { return nil }
        var m = 0
        if parts.count > 1, !parts[1].isEmpty {
            guard let mm = Int(parts[1]), (0..<60).contains(mm) else { return nil }
            m = mm
        }
        let total = h * 60 + m
        return total <= TimeRules.dayMinutes ? total : nil
    }

    /// Which of the first three days of a week count as "the week has just started", when
    /// the review looks back at the previous week rather than the current one.
    static let freshWeekDays = 3
}

// MARK: - What the advisor answers with

/// A block the advisor proposes; the person adds it with one click.
struct BlockSuggestion: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var date: LocalDate
    var startMinutes: Int
    var endMinutes: Int
    var category: BlockCategory
    var reason: String

    init(id: UUID = UUID(), title: String, date: LocalDate, startMinutes: Int, endMinutes: Int, category: BlockCategory, reason: String) {
        self.id = id
        self.title = title
        self.date = date
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.category = category
        self.reason = reason
    }

    var draft: BlockDraft {
        BlockDraft(title: title, date: date, startMinutes: startMinutes, endMinutes: endMinutes, category: category)
    }
}

struct WeekAdvice: Sendable {
    var message: String
    var suggestions: [BlockSuggestion]
}

/// One side of the conversation in the review's last step.
struct AdvisorTurn: Identifiable, Sendable {
    enum Role: Sendable { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    var suggestions: [BlockSuggestion] = []
}

/// A suggestion as a model writes it, before it is checked against the week.
struct RawSuggestion: Codable, Sendable {
    var date: String
    var start: String
    var end: String
    var title: String
    var category: String
    var reason: String
}

struct RawAdvice: Codable, Sendable {
    var message: String
    var suggestions: [RawSuggestion]
}

extension WeekAdvice {
    /// Keeps only suggestions that fall on a planning-week day, parse as times, last at least
    /// fifteen minutes and don't collide with the plan: a suggestion may sit entirely inside a
    /// longer block (the nesting the timeline draws), but never cross a block's edge or touch
    /// a meeting. Times snap to the quarter hour; unknown categories become Work.
    static func make(message: String, raw: [RawSuggestion], context: WeekPlanContext) -> WeekAdvice {
        var suggestions: [BlockSuggestion] = []
        for r in raw {
            guard let date = LocalDate(isoString: r.date.trimmingCharacters(in: .whitespaces)), context.planningDates.contains(date),
                  let s = WeekPlanner.minutes(from: r.start), let e = WeekPlanner.minutes(from: r.end) else { continue }
            let start = TimeRules.snap(s)
            let end = TimeRules.snap(e)
            guard end - start >= TimeRules.minimumDuration else { continue }
            let title = r.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            guard WeekPlanner.fits(MinuteSpan(start: start, end: end), among: context.days.first { $0.date == date }?.entries ?? []) else { continue }
            suggestions.append(BlockSuggestion(
                title: title, date: date, startMinutes: start, endMinutes: end,
                category: BlockCategory.named(r.category), reason: r.reason.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return WeekAdvice(message: message.trimmingCharacters(in: .whitespacesAndNewlines), suggestions: suggestions)
    }
}

extension BlockCategory {
    /// "work", "Own projects", "own_projects", "ownProjects" → the category; anything else is Work.
    static func named(_ text: String) -> BlockCategory {
        let key = text.lowercased().filter { $0.isLetter }
        return allCases.first { $0.rawValue.lowercased() == key || $0.label.lowercased().filter { $0.isLetter } == key } ?? .work
    }
}

// MARK: - Providers

/// Something that can look at the coming week and talk about it.
protocol WeekAdvisor: Sendable {
    /// Shown in the review: "Apple Intelligence on this Mac", "Claude".
    var displayName: String { get }
    /// Whether the person's words leave the Mac.
    var isCloud: Bool { get }
    /// `transcript` is empty for the first check; afterwards it ends with the person's message.
    func advise(context: WeekPlanContext, transcript: [AdvisorTurn]) async throws -> WeekAdvice
}

enum AdvisorError: LocalizedError, Sendable {
    case unavailable
    case missingKey
    case network(String)
    case api(Int, String)
    case tooLong
    case declined
    case badReply

    var errorDescription: String? {
        switch self {
        case .unavailable: "No AI is available on this Mac. Turn on Apple Intelligence, or add a Claude key in Settings."
        case .missingKey: "Add your Claude API key in Settings → AI first."
        case .network(let m): "Couldn’t reach Claude: \(m)"
        case .api(let code, let m): "Claude answered with an error (\(code)): \(m)"
        case .tooLong: "There’s too much for the on-device model to read in one go. Try Claude, or shorten the answers."
        case .declined: "The model wouldn’t answer this one."
        case .badReply: "The answer came back in a shape Desk couldn’t read. Try again."
        }
    }
}

enum AdvisorPrompts {
    /// How the advisor behaves, whichever model is behind it.
    static let role = """
        You are the thinking partner inside Desk, a calm personal planner. The person has just \
        reviewed the week that is ending and is setting up the coming week. Look at what they \
        wrote, their intentions and tasks, the blocks they planned and their meetings, and the \
        open time. Say what looks good, what is missing or too much, and where the open time is. \
        Be concrete and brief: a few sentences, warm but direct, in the person's own language. \
        Never invent events. Suggest at most five blocks, only inside the free slots listed, \
        inside the visible hours, never overlapping anything planned; prefer a few well-placed \
        blocks over many. If the week looks packed, say so and suggest rest or buffer instead.
        """

    /// Appended for models that answer with free text: the JSON shape Desk reads back.
    static let jsonFormat = """
        Answer with one JSON object and nothing else: {"message": "<your reply>", \
        "suggestions": [{"date": "yyyy-mm-dd", "start": "HH:MM", "end": "HH:MM", \
        "title": "<short block title>", "category": "<work|personal|admin|relationships|fitness|ownProjects>", \
        "reason": "<one sentence>"}]}. "suggestions" may be empty.
        """
}
