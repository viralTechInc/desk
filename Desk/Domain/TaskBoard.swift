import Foundation

// The To-dos board: every open list (each project's, today's, this week's) seen as one set of
// cards in three columns. Nothing here is stored; a card is a task where it already lives, so
// the board and the lists can never disagree.

/// Where a task stands. `doing` is the only part that needed storing (`TaskItem.isDoing`).
enum TaskStage: String, CaseIterable, Identifiable, Codable, Sendable {
    case todo, doing, done
    var id: String { rawValue }
    var label: String {
        switch self {
        case .todo: "To do"
        case .doing: "Doing"
        case .done: "Done"
        }
    }
}

extension TaskItem {
    var stage: TaskStage { isDone ? .done : (isDoing == true ? .doing : .todo) }
}

extension Array where Element == TaskItem {
    /// Moves a task to another column. `day` is recorded on finished tasks, as `toggle` does.
    mutating func setStage(_ stage: TaskStage, id: UUID, on day: LocalDate? = nil, now: Date = Date()) {
        guard let i = firstIndex(where: { $0.id == id }), self[i].stage != stage else { return }
        if self[i].isDone != (stage == .done) { toggle(id: id, on: day, now: now) }
        self[i].isDoing = stage == .doing ? true : nil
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

/// Which lists the board shows. The raw value is what's remembered between launches; "today"
/// and "this week" stay relative, so they still mean that tomorrow.
enum BoardScope: Hashable, RawRepresentable, Sendable {
    case everything
    case today
    case thisWeek
    case folder(UUID)
    case project(UUID)

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count == 2 ? UUID(uuidString: parts[1]) : nil) {
        case ("all", _): self = .everything
        case ("today", _): self = .today
        case ("week", _): self = .thisWeek
        case ("folder", let id?): self = .folder(id)
        case ("project", let id?): self = .project(id)
        default: return nil
        }
    }

    var rawValue: String {
        switch self {
        case .everything: "all"
        case .today: "today"
        case .thisWeek: "week"
        case .folder(let id): "folder:\(id.uuidString)"
        case .project(let id): "project:\(id.uuidString)"
        }
    }

    func includes(_ list: BoardList) -> Bool {
        switch (self, list.source) {
        case (.everything, _), (.today, .day), (.thisWeek, .week): true
        case (.folder(let id), .project): list.folderID == id
        case (.project(let id), .project(let project)): id == project
        default: false
        }
    }
}

/// The three columns for one set of filters.
struct TaskBoard: Sendable {
    private(set) var todo: [BoardCard] = []
    private(set) var doing: [BoardCard] = []
    /// Newest first.
    private(set) var done: [BoardCard] = []
    /// Finished tasks left out because they are older than `doneSince`.
    private(set) var olderDoneCount = 0

    /// Cards keep the order of their lists. `search` matches the task or its list's title;
    /// a nil `doneSince` shows everything ever finished.
    init(lists: [BoardList], scope: BoardScope = .everything, search: String = "", doneSince: Date? = nil) {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        for list in lists where scope.includes(list) {
            for task in list.tasks where !task.isBlankText {
                let haystack = "\(task.text) \(list.title)"
                guard words.allSatisfy({ haystack.localizedStandardContains($0) }) else { continue }
                let card = BoardCard(task: task, source: list.source, listTitle: list.title)
                switch task.stage {
                case .todo: todo.append(card)
                case .doing: doing.append(card)
                case .done:
                    if let doneSince, (task.doneAt ?? .distantPast) < doneSince { olderDoneCount += 1 } else { done.append(card) }
                }
            }
        }
        done = done.enumerated().sorted { a, b in
            let x = a.element.task.doneAt ?? .distantPast, y = b.element.task.doneAt ?? .distantPast
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }

    func cards(in stage: TaskStage) -> [BoardCard] {
        switch stage {
        case .todo: todo
        case .doing: doing
        case .done: done
        }
    }
}
