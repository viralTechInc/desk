import Foundation

// What the tools share: reading their arguments, describing them to the AI, and turning
// planner records into the plain JSON a tool returns.

typealias JSON = [String: Any]

// MARK: - Arguments

struct Args {
    let raw: JSON

    func has(_ key: String) -> Bool {
        guard let value = raw[key] else { return false }
        return !(value is NSNull)
    }

    func string(_ key: String) throws -> String? {
        guard has(key) else { return nil }
        if let s = raw[key] as? String { return s }
        if let n = raw[key] as? NSNumber { return n.stringValue }
        throw ToolError("“\(key)” must be text.")
    }

    func require(_ key: String) throws -> String {
        guard let s = try string(key), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError("“\(key)” is required.")
        }
        return s
    }

    func bool(_ key: String) throws -> Bool? {
        guard has(key) else { return nil }
        if let b = raw[key] as? Bool { return b }
        if let s = raw[key] as? String, ["true", "false"].contains(s.lowercased()) { return s.lowercased() == "true" }
        throw ToolError("“\(key)” must be true or false.")
    }

    func int(_ key: String) throws -> Int? {
        guard has(key) else { return nil }
        if let i = raw[key] as? Int { return i }
        if let s = raw[key] as? String, let i = Int(s) { return i }
        throw ToolError("“\(key)” must be a whole number.")
    }

    func strings(_ key: String) throws -> [String]? {
        guard has(key) else { return nil }
        if let list = raw[key] as? [String] { return list }
        if let s = raw[key] as? String { return [s] }
        throw ToolError("“\(key)” must be a list of text.")
    }

    func object(_ key: String) throws -> JSON? {
        guard has(key) else { return nil }
        guard let o = raw[key] as? JSON else { throw ToolError("“\(key)” must be an object.") }
        return o
    }

    func uuid(_ key: String) throws -> UUID? {
        guard let s = try string(key) else { return nil }
        guard let id = UUID(uuidString: s.trimmingCharacters(in: .whitespaces)) else {
            throw ToolError("“\(key)” is not an id from Desk: \(s)")
        }
        return id
    }

    func requireUUID(_ key: String) throws -> UUID {
        guard let id = try uuid(key) else { throw ToolError("“\(key)” is required.") }
        return id
    }

    /// A day: yyyy-mm-dd, or today, tomorrow, yesterday.
    @MainActor
    func date(_ key: String, _ session: Session) throws -> LocalDate? {
        guard let s = try string(key)?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
        switch s {
        case "today": return session.today
        case "tomorrow": return session.calendar.adding(days: 1, to: session.today)
        case "yesterday": return session.calendar.adding(days: -1, to: session.today)
        default:
            guard let d = LocalDate(isoString: s), session.calendar.localDate(from: session.calendar.noon(d)) == d else {
                throw ToolError("“\(key)” must be a date like 2026-12-08, or today, tomorrow, yesterday. Got: \(s)")
            }
            return d
        }
    }

    /// A time of day as minutes from midnight: 14:30, 2:30pm, 9.
    func minutes(_ key: String) throws -> Int? {
        guard let s = try string(key) else { return nil }
        guard let m = TimeFormat.parse(s) else { throw ToolError("“\(key)” must be a time like 14:30 or 2:30pm. Got: \(s)") }
        return m
    }

    func category(_ key: String) throws -> BlockCategory? {
        guard let s = try string(key) else { return nil }
        let wanted = s.lowercased().filter(\.isLetter)
        guard let found = BlockCategory.allCases.first(where: {
            $0.rawValue.lowercased() == wanted || $0.label.lowercased().filter(\.isLetter) == wanted
        }) else {
            throw ToolError("“\(key)” must be one of: \(BlockCategory.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return found
    }

    func weekdays(_ key: String) throws -> WeekdaySet? {
        guard let names = try strings(key) else { return nil }
        var set = WeekdaySet.none
        for name in names {
            let n = name.lowercased().trimmingCharacters(in: .whitespaces)
            switch n {
            case "weekdays": WeekdaySet.weekdays.days.forEach { set.insert($0) }
            case "weekends": set.insert(.saturday); set.insert(.sunday)
            case "every day", "everyday", "daily": Weekday.allCases.forEach { set.insert($0) }
            default:
                guard n.count >= 3, let day = Weekday.allCases.first(where: { $0.fullName.lowercased().hasPrefix(n) }) else {
                    throw ToolError("“\(key)” must list days like mon, tue, wed. Got: \(name)")
                }
                set.insert(day)
            }
        }
        return set
    }
}

// MARK: - Describing a tool

enum Prop {
    static func text(_ description: String) -> JSON { ["type": "string", "description": description] }
    static func flag(_ description: String) -> JSON { ["type": "boolean", "description": description] }
    static func number(_ description: String) -> JSON { ["type": "integer", "description": description] }
    static func list(_ description: String) -> JSON {
        ["type": "array", "items": ["type": "string"], "description": description]
    }
    static func choice(_ description: String, _ values: [String]) -> JSON {
        ["type": "string", "enum": values, "description": description]
    }

    static let day = "A day as yyyy-mm-dd, or today, tomorrow, yesterday."
    static let time = "A time of day, 24-hour, like 14:30."
    static let categories = BlockCategory.allCases.map(\.rawValue)
    static let scope = "For a block that belongs to a routine: “this” changes only that day, “all” the whole routine. Ask the user which they mean when it is not clear."
}

struct Tool {
    enum Kind { case read, edit, destructive }

    let name: String
    let title: String
    let description: String
    let properties: JSON
    let required: [String]
    let kind: Kind
    let run: @MainActor (Args, Session) throws -> JSON

    init(_ name: String, _ title: String, _ kind: Kind, _ description: String, _ properties: JSON = [:],
         required: [String] = [], run: @escaping @MainActor (Args, Session) throws -> JSON) {
        self.name = name
        self.title = title
        self.kind = kind
        self.description = description
        self.properties = properties
        self.required = required
        self.run = run
    }

    var listing: JSON {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as JSON,
            "annotations": [
                "title": title,
                "readOnlyHint": kind == .read,
                "destructiveHint": kind == .destructive,
                "openWorldHint": false,
            ] as JSON,
        ]
    }
}

// MARK: - Records as JSON

func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

func folded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
}

extension RuleRecord {
    var input: RuleInput {
        RuleInput(id: id, title: title, category: category, note: note, startMinutes: startMinutes, endMinutes: endMinutes,
                  weekdays: weekdays, effectiveStart: effectiveStart, effectiveEnd: effectiveEnd)
    }
}

extension OverrideRecord {
    var input: OverrideInput {
        OverrideInput(ruleID: ruleID, originalDate: originalDate, isCancelled: isCancelled, date: date, title: title,
                      startMinutes: startMinutes, endMinutes: endMinutes, category: category, note: note)
    }

    /// Changes nothing: such an override is not kept.
    var isNoOp: Bool {
        !isCancelled && date == nil && title == nil && startMinutes == nil && endMinutes == nil && category == nil && note == nil
    }
}

extension BlockRecord {
    var input: SingleBlockInput {
        SingleBlockInput(id: id, date: date, title: title, category: category, note: note,
                         startMinutes: startMinutes, endMinutes: endMinutes)
    }
}

extension Session {
    func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = calendar.calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    func json(_ task: TaskItem) -> JSON {
        var j: JSON = ["id": task.id.uuidString, "text": task.text, "done": task.isDone]
        if task.stage == .doing { j["in_progress"] = true }
        if !task.isDone, task.stage != .todo { j["column"] = task.stage.label }
        if let due = task.dueDate { j["due"] = due.isoString }
        if let flag = task.priority { j["flag"] = flag.rawValue }
        if let notes = task.notes, !notes.isEmpty { j["notes"] = notes }
        switch task.plan {
        case .day(let day): j["planned_day"] = day.isoString
        case .week(let day): j["planned_week"] = calendar.startOfWeek(containing: day).isoString
        case nil: break
        }
        if let at = task.doneAt { j["done_at"] = stamp(at) }
        return j
    }

    func occurrences(in range: ClosedRange<LocalDate>) -> [EventOccurrence] {
        RecurrenceEngine.occurrences(in: range, rules: doc.rules.map(\.input), overrides: doc.overrides.map(\.input),
                                     singles: doc.blocks.map(\.input), calendar: calendar)
    }

    func json(_ occ: EventOccurrence) -> JSON {
        var j: JSON = [
            "id": occ.id, "date": occ.date.isoString, "title": occ.displayTitle,
            "start": clock(occ.startMinutes), "end": clock(occ.endMinutes), "category": occ.category.rawValue,
        ]
        if !occ.note.isEmpty { j["note"] = occ.note }
        if case .recurring(let ruleID, _) = occ.source {
            j["routine"] = true
            if let rule = doc.rules.first(where: { $0.id == ruleID }) {
                j["repeats"] = rule.weekdays.summary(startingAt: calendar.firstWeekday)
            }
            if occ.isException { j["changed_for_this_day"] = true }
        }
        return j
    }

    func json(_ rule: RuleRecord) -> JSON {
        var j: JSON = [
            "id": "rule:\(rule.id.uuidString)", "title": rule.title, "start": clock(rule.startMinutes), "end": clock(rule.endMinutes),
            "category": rule.category.rawValue, "repeats": rule.weekdays.summary(startingAt: calendar.firstWeekday),
            "days": rule.weekdays.days.map { $0.shortName.lowercased() }, "from": rule.effectiveStart.isoString,
        ]
        if !rule.note.isEmpty { j["note"] = rule.note }
        if let end = rule.effectiveEnd { j["until"] = end.isoString }
        return j
    }

    func everyDay(on date: LocalDate) -> [JSON] {
        let checks = doc.pages.first { $0.date == date }?.habits ?? []
        return DailyChecklist.lines(on: date, habits: doc.habits, checks: checks).map {
            ["id": $0.id.uuidString, "text": $0.text, "done": $0.isDone]
        }
    }

    func dayJSON(_ date: LocalDate, blocks: [EventOccurrence]?) -> JSON {
        let page = doc.pages.first { $0.date == date }
        var j: JSON = ["date": date.isoString, "weekday": calendar.weekday(of: date).fullName]
        j["priorities"] = (page?.priorities ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        j["brain_dump"] = page?.brainDump ?? ""
        j["tasks"] = (page?.tasks ?? []).map { json($0) }
        j["every_day"] = everyDay(on: date)
        if let blocks { j["blocks"] = blocks.filter { $0.date == date }.map { json($0) } }
        return j
    }

    func weekJSON(_ start: LocalDate) -> JSON {
        let week = doc.weeks.first { $0.weekStart == start }
        var j: JSON = [
            "week_start": start.isoString, "week_end": calendar.adding(days: 6, to: start).isoString,
            "intentions": (week?.intentions ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
            "brain_dump": week?.brainDump ?? "",
            "tasks": (week?.tasks ?? []).map { json($0) },
        ]
        if let review = week?.review, !review.isEmpty {
            var r: JSON = [:]
            var answers: [JSON] = []
            for question in WeekReview.allQuestions where !review.answer(question.id).isEmpty {
                answers.append(["id": question.id, "question": question.prompt, "answer": review.answer(question.id)])
            }
            r["answers"] = answers
            if let energy = review.energy { r["energy_1_to_5"] = energy }
            if let at = review.completedAt { r["completed_at"] = stamp(at) }
            j["review"] = r
        }
        if let carried = week?.carriedFrom { j["brain_dump_carried_from_week"] = carried.isoString }
        return j
    }

    func projectJSON(_ project: ProjectRecord, full: Bool) -> JSON {
        var j: JSON = ["id": project.id.uuidString, "title": project.displayTitle]
        if let folder = project.folderID, let name = doc.folders.first(where: { $0.id == folder })?.name { j["folder"] = name }
        if full {
            j["notes"] = project.notes
            j["tasks"] = project.tasks.map { json($0) }
            j["created"] = stamp(project.createdAt)
            j["updated"] = stamp(project.updatedAt)
        } else {
            j["open_tasks"] = project.tasks.count - project.tasks.doneCount
            j["done_tasks"] = project.tasks.doneCount
            if !project.notes.isEmpty { j["notes_length"] = project.notes.count }
        }
        return j
    }
}
