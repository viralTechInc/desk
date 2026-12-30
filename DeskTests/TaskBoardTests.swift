import Testing
import Foundation
@testable import Desk

@Suite("To-dos board", .serialized)
@MainActor
struct TaskBoardTests {
    let today = TestSupport.d(2026, 11, 4)
    let now = Date(timeIntervalSince1970: 1_793_800_000)

    @Test func stagesMoveBothWays() throws {
        var tasks: [TaskItem] = []
        let id = tasks.addTask("Write the brief").id
        #expect(tasks[0].stage == .todo)

        tasks.setStage(.doing, id: id, on: today, now: now)
        #expect(tasks[0].stage == .doing)
        #expect(!tasks[0].isDone && tasks[0].doneAt == nil)

        tasks.setStage(.done, id: id, on: today, now: now)
        #expect(tasks[0].stage == .done)
        #expect(tasks[0].doneAt == now && tasks[0].doneOn == today.key)
        #expect(tasks[0].isDoing == nil)

        // Straight back to Doing clears the finish date.
        tasks.setStage(.doing, id: id, on: today, now: now)
        #expect(tasks[0].stage == .doing)
        #expect(tasks[0].doneAt == nil && tasks[0].doneOn == nil)

        // Ticking it off on another page finishes it; unticking starts it over.
        tasks.toggle(id: id, on: today, now: now)
        #expect(tasks[0].stage == .done)
        tasks.toggle(id: id, on: today, now: now)
        #expect(tasks[0].stage == .todo)
    }

    @Test func doingIsStoredAndOldTasksStillLoad() throws {
        var tasks: [TaskItem] = []
        let id = tasks.addTask("A").id
        // A task that was never started is stored exactly as before the board existed.
        #expect(tasks.storageJSON?.contains("isDoing") == false)
        tasks.setStage(.doing, id: id)
        #expect([TaskItem].fromStorage(tasks.storageJSON).first?.stage == .doing)
        let old = #"[{"id":"\#(UUID().uuidString)","isDone":false,"text":"Old"}]"#
        #expect([TaskItem].fromStorage(old).map(\.stage) == [.todo])
    }

    @Test func boardGathersEveryListAndFilters() throws {
        let store = try TestSupport.store()
        let week = store.calendar.startOfWeek(containing: today)
        let folder = try #require(store.createFolder(named: "Clients"))
        let site = try #require(store.createProject(title: "Website", in: folder.id))
        let garden = try #require(store.createProject(title: "Garden"))
        store.editor(for: today).tasks.addTask("Call the bank")
        store.weekEditor(for: week).tasks.addTask("Plan the trip")
        store.projectEditor(for: site.id)?.tasks.addTask("Write the brief")
        store.projectEditor(for: site.id)?.tasks.addTask("")   // a line being typed is no card
        store.projectEditor(for: garden.id)?.tasks.addTask("Order seeds")

        let lists = store.boardLists(today: today)
        #expect(lists.map(\.title) == ["Today", "This week", "Garden", "Website"])
        func todo(_ scope: BoardScope, _ search: String = "") -> [String] {
            TaskBoard(lists: lists, scope: scope, search: search).todo.map(\.task.text)
        }
        #expect(todo(.everything) == ["Call the bank", "Plan the trip", "Order seeds", "Write the brief"])
        #expect(todo(.today) == ["Call the bank"])
        #expect(todo(.thisWeek) == ["Plan the trip"])
        #expect(todo(.folder(folder.id)) == ["Write the brief"])
        #expect(todo(.project(garden.id)) == ["Order seeds"])
        #expect(todo(.everything, "ORDER") == ["Order seeds"])
        #expect(todo(.everything, "website brief") == ["Write the brief"])   // the list's title counts
        #expect(todo(.today, "seeds").isEmpty)
    }

    @Test func doneIsNewestFirstAndOlderIsCounted() throws {
        func done(_ text: String, daysAgo: Double?) -> TaskItem {
            TaskItem(text: text, isDone: true, doneAt: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) })
        }
        let list = BoardList(source: .project(UUID()), title: "P",
                             tasks: [done("three", daysAgo: 3), done("undated", daysAgo: nil), done("one", daysAgo: 1), done("thirty", daysAgo: 30)])
        let recent = TaskBoard(lists: [list], doneSince: now.addingTimeInterval(-7 * 86_400))
        #expect(recent.done.map(\.task.text) == ["one", "three"])
        #expect(recent.olderDoneCount == 2)
        let all = TaskBoard(lists: [list])
        #expect(all.done.map(\.task.text) == ["one", "three", "thirty", "undated"])
        #expect(all.olderDoneCount == 0)
    }

    @Test func editsReachTheListsAndTheDisk() throws {
        let store = try TestSupport.store()
        let a = try #require(store.createProject(title: "A"))
        let b = try #require(store.createProject(title: "B"))
        let open = try #require(store.projectEditor(for: a.id))
        let id = open.tasks.addTask("Ship it").id

        store.editTasks(in: .project(a.id)) { $0.setStage(.doing, id: id, on: today) }
        #expect(open.tasks.first?.stage == .doing)   // the open project page follows

        store.moveTask(id, from: .project(a.id), to: .project(b.id))
        #expect(open.tasks.isEmpty)
        // A list that no longer exists must not swallow the task.
        store.moveTask(id, from: .project(b.id), to: .project(UUID()))
        store.flush()

        let reopened = PlannerStore(container: store.container, calendar: store.calendar)
        #expect(reopened.projectRecord(a.id)?.tasks.isEmpty == true)
        #expect(reopened.projectRecord(b.id)?.tasks.map(\.id) == [id])
        #expect(reopened.projectRecord(b.id)?.tasks.first?.stage == .doing)
    }

    @Test func scopeIsRemembered() {
        let id = UUID()
        for scope in [BoardScope.everything, .today, .thisWeek, .folder(id), .project(id)] {
            #expect(BoardScope(rawValue: scope.rawValue) == scope)
        }
        #expect(BoardScope(rawValue: "project:nonsense") == nil)
    }
}
