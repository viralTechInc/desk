import Foundation

/// One line of a brain dump's task list. Lives inside a daily or weekly page; stored as JSON
/// in the page row so adding it needed no schema migration.
struct TaskItem: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var text: String
    var isDone: Bool
    var doneAt: Date?
    /// Day (`LocalDate.key`) whose page the task was checked off on. A finished week task
    /// shows only on that day; absent on tasks finished before this existed (see `isVisible`).
    var doneOn: Int?
    /// Started but not finished: the To-dos board's Doing column (see `stage`). Absent otherwise,
    /// so tasks that never use it are stored as they always were.
    var isDoing: Bool?

    // Everything below is optional and absent until used, so a plain task is stored exactly as
    // it always was. Columns and flags are kept as text: a value from a newer Desk that this
    // one doesn't know is ignored rather than making the whole list unreadable.

    /// The board column of an open task that is neither To do nor Doing (`TaskStage.rawValue`).
    var column: String?
    var notes: String?
    /// Due day (`LocalDate.key`).
    var due: Int?
    /// `TaskFlag.rawValue`.
    var flag: String?
    /// Day or week a project's task is planned for (`LocalDate.key`; any day of that week). It
    /// stays in its project and also shows on that day or week. Unused on day and week lists,
    /// whose tasks already are on a day or week.
    var planDay: Int?
    var planWeek: Int?
    /// Where the task came from.
    var mail: TaskMailLink?
    var meeting: TaskMeetingLink?

    init(id: UUID = UUID(), text: String, isDone: Bool = false, doneAt: Date? = nil, doneOn: Int? = nil) {
        self.id = id
        self.text = text
        self.isDone = isDone
        self.doneAt = doneAt
        self.doneOn = doneOn
    }

    var isBlankText: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Whether a week task belongs on `day`'s page: open tasks show every day of the week,
    /// finished ones only on the day they were checked off.
    func isVisible(on day: LocalDate, calendar: DeskCalendar) -> Bool {
        guard isDone else { return true }
        if let doneOn { return doneOn == day.key }
        if let doneAt { return calendar.localDate(from: doneAt) == day }
        return true
    }
}

extension Array where Element == TaskItem {
    /// Stored form: blank lines dropped (the editor may still be showing one being typed).
    var trimmedForStorage: [TaskItem] { filter { !$0.isBlankText } }

    var doneCount: Int { filter(\.isDone).count }

    /// JSON for the page row; `nil` when there is nothing to keep.
    var storageJSON: String? {
        let kept = trimmedForStorage
        guard !kept.isEmpty, let data = try? Self.encoder.encode(kept) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func fromStorage(_ json: String?) -> [TaskItem] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? decoder.decode([TaskItem].self, from: data)) ?? []
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: Editing

    /// Appends a task, or inserts it right after `after`. Returns the new task.
    @discardableResult
    mutating func addTask(_ text: String, after: UUID? = nil, now: Date = Date()) -> TaskItem {
        let task = TaskItem(text: text)
        if let after, let i = firstIndex(where: { $0.id == after }) {
            insert(task, at: i + 1)
        } else {
            append(task)
        }
        return task
    }

    mutating func setText(_ text: String, id: UUID) {
        guard let i = firstIndex(where: { $0.id == id }), self[i].text != text else { return }
        self[i].text = text
    }

    /// Checks a task off (or back on). `day` is the page it happened on, kept in `doneOn`.
    mutating func toggle(id: UUID, on day: LocalDate? = nil, now: Date = Date()) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        self[i].isDone.toggle()
        self[i].doneAt = self[i].isDone ? now : nil
        self[i].doneOn = self[i].isDone ? day?.key : nil
        self[i].isDoing = nil
        self[i].column = nil
    }

    mutating func remove(id: UUID) {
        removeAll { $0.id == id }
    }

    // MARK: Week lists seen from one day

    /// The week tasks to show on `day`'s page (finished ones only on the day they were done).
    func visible(on day: LocalDate, calendar: DeskCalendar) -> [TaskItem] {
        filter { $0.isVisible(on: day, calendar: calendar) }
    }

    /// The whole week list after `day`'s page edited its `visible` slice: the hidden tasks
    /// (finished on other days) are kept, each near where it was.
    func replacingVisible(_ edited: [TaskItem], on day: LocalDate, calendar: DeskCalendar) -> [TaskItem] {
        let editedIDs = Set(edited.map(\.id))
        var result = edited
        for (i, task) in enumerated() where !task.isVisible(on: day, calendar: calendar) && !editedIDs.contains(task.id) {
            result.insert(task, at: Swift.min(i, result.count))
        }
        return result
    }

    /// Drops lines with no text, keeping the one still being edited.
    mutating func pruneBlank(except keep: UUID? = nil) {
        removeAll { $0.isBlankText && $0.id != keep }
    }
}

// MARK: - Details

/// The email a task was made from.
struct TaskMailLink: Codable, Hashable, Sendable {
    var account: String
    var id: String
    var subject: String
}

/// The meeting a task was made from.
struct TaskMeetingLink: Codable, Hashable, Sendable {
    var id: UUID
    var title: String
}

/// How much a task matters, highest first.
enum TaskFlag: String, CaseIterable, Identifiable, Codable, Sendable {
    case urgent, high, medium, low
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    /// Sort order: urgent first, unflagged tasks after every flag.
    var rank: Int { Self.allCases.firstIndex(of: self)! }
}

/// The day or week a task is meant to be done.
enum TaskPlan: Hashable, Sendable {
    case day(LocalDate)
    /// Any day of the week.
    case week(LocalDate)
}

extension TaskItem {
    var dueDate: LocalDate? {
        get { due.flatMap(LocalDate.init(key:)) }
        set { due = newValue?.key }
    }

    var priority: TaskFlag? {
        get { flag.flatMap(TaskFlag.init(rawValue:)) }
        set { flag = newValue?.rawValue }
    }

    var plan: TaskPlan? {
        get {
            if let day = planDay.flatMap(LocalDate.init(key:)) { return .day(day) }
            return planWeek.flatMap(LocalDate.init(key:)).map(TaskPlan.week)
        }
        set {
            planDay = nil
            planWeek = nil
            switch newValue {
            case .day(let day): planDay = day.key
            case .week(let day): planWeek = day.key
            case nil: break
            }
        }
    }

    var hasNotes: Bool { notes?.isEmpty == false }

    func isOverdue(today: LocalDate) -> Bool { !isDone && (due ?? .max) < today.key }

    /// The day this task's plan puts it on, seen from `today`: an unfinished one planned for a
    /// day gone by moves along with today, a finished one stays on the day it was done.
    func plannedDay(today: LocalDate) -> LocalDate? {
        guard case .day(let day)? = plan else { return nil }
        if isDone { return doneOn.flatMap(LocalDate.init(key:)) ?? day }
        return max(day, today)
    }

    /// Whether its week plan shows it on `day`'s page: every day of that week while open (past
    /// weeks carry over to this one), then only on the day it was done.
    func isPlannedForWeek(of day: LocalDate, today: LocalDate, calendar: DeskCalendar) -> Bool {
        guard case .week(let planned)? = plan else { return false }
        if isDone { return isVisible(on: day, calendar: calendar) && (doneOn != nil || doneAt != nil) }
        return calendar.startOfWeek(containing: max(planned, today)) == calendar.startOfWeek(containing: day)
    }

    /// What a partner may see of a day or week task: its words and whether it's done. Notes,
    /// links to mail and meetings, and anything added later stay out unless listed here.
    var forPartner: TaskItem {
        TaskItem(id: id, text: text, isDone: isDone, doneAt: doneAt, doneOn: doneOn)
    }
}
