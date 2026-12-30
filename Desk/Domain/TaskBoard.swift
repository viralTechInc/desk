import Foundation

// The To-dos board: every open list (each project's, today's, this week's) seen as one set of
// cards in columns. Nothing here is stored; a card is a task where it already lives, so
// the board and the lists can never disagree.

/// Where a task stands. Done is `isDone` and Doing is `isDoing`; the columns added later are
/// kept by name in `TaskItem.column`, and To do is simply none of these.
enum TaskStage: String, CaseIterable, Identifiable, Codable, Sendable {
    case backlog, todo, doing, followup, waiting, done
    var id: String { rawValue }
    var label: String {
        switch self {
        case .backlog: "Backlog"
        case .todo: "To do"
        case .doing: "Doing"
        case .followup: "Follow up"
        case .waiting: "Waiting"
        case .done: "Done"
        }
    }
    /// Columns stored by name.
    fileprivate var isNamed: Bool { self == .backlog || self == .followup || self == .waiting }
}

extension TaskItem {
    var stage: TaskStage {
        if isDone { return .done }
        if isDoing == true { return .doing }
        if let named = column.flatMap(TaskStage.init(rawValue:)), named.isNamed { return named }
        return .todo
    }
}

extension Array where Element == TaskItem {
    /// Moves a task to another column. `day` is recorded on finished tasks, as `toggle` does.
    mutating func setStage(_ stage: TaskStage, id: UUID, on day: LocalDate? = nil, now: Date = Date()) {
        guard let i = firstIndex(where: { $0.id == id }), self[i].stage != stage else { return }
        if self[i].isDone != (stage == .done) { toggle(id: id, on: day, now: now) }
        self[i].isDoing = stage == .doing ? true : nil
        self[i].column = stage.isNamed ? stage.rawValue : nil
    }
}

/// The list a task lives in.
enum TaskSource: Hashable, Sendable {
    case day(LocalDate)
    case week(LocalDate)
    case project(UUID)
}

/// One list the board draws from.
struct BoardList: Identifiable, Hashable, Sendable {
    var source: TaskSource
    var title: String
    var folderID: UUID?
    var folderName: String?
    var tasks: [TaskItem]
    var id: TaskSource { source }
}

struct BoardCard: Identifiable, Hashable, Sendable {
    var task: TaskItem
    var source: TaskSource
    var listTitle: String
    var id: UUID { task.id }
}

/// Which lists the board shows. The raw value is what's remembered between launches.
enum BoardScope: Hashable, RawRepresentable, Sendable {
    case everything
    /// Day and week lists only.
    case noProject
    case folder(UUID)
    case project(UUID)

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count == 2 ? UUID(uuidString: parts[1]) : nil) {
        case ("all", _): self = .everything
        case ("none", _): self = .noProject
        case ("folder", let id?): self = .folder(id)
        case ("project", let id?): self = .project(id)
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .everything: "all"
        case .noProject: "none"
        case .folder(let id): "folder:\(id.uuidString)"
        case .project(let id): "project:\(id.uuidString)"
        }
    }

    func includes(_ list: BoardList) -> Bool {
        switch (self, list.source) {
        case (.everything, _), (.noProject, .day), (.noProject, .week): true
        case (.folder(let id), .project): list.folderID == id
        case (.project(let id), .project(let project)): id == project
        default: false
        }
    }
}

/// Which dates the board shows. "Today" and "This week" count both due dates and plans, and
/// whatever is late.
enum BoardDates: String, CaseIterable, Identifiable, Sendable {
    case all, today, thisWeek, overdue, none
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "All dates"
        case .today: "Today"
        case .thisWeek: "This week"
        case .overdue: "Overdue"
        case .none: "No date"
        }
    }

    func includes(_ task: TaskItem, in source: TaskSource, today: LocalDate, calendar: DeskCalendar) -> Bool {
        if self == .all { return true }
        if self == .overdue { return task.isOverdue(today: today) }
        // The day, or the week, the task belongs to by its list or its plan.
        var day: LocalDate?, week: LocalDate?
        switch source {
        case .day(let date): day = date
        case .week(let date): week = date
        case .project:
            switch task.plan {
            case .day(let date): day = date
            case .week(let date): week = date
            case nil: break
            }
        }
        let due = task.dueDate
        switch self {
        case .none: return day == nil && week == nil && due == nil
        case .today: return [day, due].contains { $0.map { $0 <= today } ?? false }
        case .thisWeek:
            let end = calendar.adding(days: 6, to: calendar.startOfWeek(containing: today))
            return [day, week, due].contains { $0.map { $0 <= end } ?? false }
        case .all, .overdue: return true
        }
    }
}

/// How cards are ordered inside a column (Done is always newest first).
enum BoardSort: String, CaseIterable, Identifiable, Sendable {
    case list, due, flag, title
    var id: String { rawValue }
    var label: String {
        switch self {
        case .list: "List order"
        case .due: "Due date"
        case .flag: "Flag"
        case .title: "Name"
        }
    }

    fileprivate func precedes(_ a: TaskItem, _ b: TaskItem) -> Bool? {
        switch self {
        case .list: return nil
        case .due:
            let x = a.due ?? .max, y = b.due ?? .max
            return x == y ? nil : x < y
        case .flag:
            let x = a.priority?.rank ?? .max, y = b.priority?.rank ?? .max
            return x == y ? nil : x < y
        case .title:
            let order = a.text.localizedStandardCompare(b.text)
            return order == .orderedSame ? nil : order == .orderedAscending
        }
    }
}

/// The columns for one set of filters.
struct TaskBoard: Sendable {
    private var columns: [TaskStage: [BoardCard]] = [:]
    /// Finished tasks left out because they are older than `doneSince`.
    private(set) var olderDoneCount = 0

    /// Cards keep the order of their lists unless sorted. `search` matches the task, its notes
    /// or its list's title; a nil `doneSince` shows everything ever finished.
    init(lists: [BoardList], scope: BoardScope = .everything, dates: BoardDates = .all, sort: BoardSort = .list,
         search: String = "", doneSince: Date? = nil, today: LocalDate = DeskCalendar().today(), calendar: DeskCalendar = DeskCalendar()) {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        for list in lists where scope.includes(list) {
            for task in list.tasks where !task.isBlankText && dates.includes(task, in: list.source, today: today, calendar: calendar) {
                let haystack = "\(task.text) \(list.title) \(task.notes ?? "")"
                guard words.allSatisfy({ haystack.localizedStandardContains($0) }) else { continue }
                if task.isDone, let doneSince, (task.doneAt ?? .distantPast) < doneSince { olderDoneCount += 1; continue }
                columns[task.stage, default: []].append(BoardCard(task: task, source: list.source, listTitle: list.title))
            }
        }
        for (stage, cards) in columns {
            columns[stage] = cards.enumerated().sorted { a, b in
                if stage == .done {
                    let x = a.element.task.doneAt ?? .distantPast, y = b.element.task.doneAt ?? .distantPast
                    return x == y ? a.offset < b.offset : x > y
                }
                return sort.precedes(a.element.task, b.element.task) ?? (a.offset < b.offset)
            }.map(\.element)
        }
    }

    func cards(in stage: TaskStage) -> [BoardCard] { columns[stage] ?? [] }

    var openCount: Int { columns.reduce(0) { $0 + ($1.key == .done ? 0 : $1.value.count) } }
}
