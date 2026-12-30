import Foundation

// The To-dos board reads and writes the lists through the same editors the Day, Week and
// Projects pages use, so a page that is open follows and the change is saved and synced alike.
extension PlannerStore {
    /// Today's list, this week's, days and weeks ahead that already hold open tasks, then every
    /// project's in sidebar order. Unfinished tasks from earlier days and weeks have already
    /// been carried into the first two.
    func boardLists(today: LocalDate) -> [BoardList] {
        _ = revision
        let week = calendar.startOfWeek(containing: today)
        var lists = [
            BoardList(source: .day(today), title: "Today", tasks: editor(for: today).tasks),
            BoardList(source: .week(week), title: "This week", tasks: weekEditor(for: week).tasks),
        ]
        lists += upcomingLists(after: today, week: week)
        func add(_ folder: FolderRecord?) {
            for project in projectEditors(in: folder?.id) {
                lists.append(BoardList(source: .project(project.id), title: project.displayTitle,
                                       folderID: folder?.id, folderName: folder?.name, tasks: project.tasks))
            }
        }
        add(nil)
        folderRecords().forEach(add)
        return lists
    }

    /// Edits one list's tasks in place. Does nothing when the project is gone.
    func editTasks(in source: TaskSource, _ change: (inout [TaskItem]) -> Void) {
        switch source {
        case .day(let date):
            let editor = editor(for: date)
            change(&editor.tasks)
        case .week(let start):
            let editor = weekEditor(for: start)
            change(&editor.tasks)
        case .project(let id):
            guard let editor = projectEditor(for: id) else { return }
            change(&editor.tasks)
        }
    }

    /// The task with this id in `source`, or nil once it's gone.
    func task(_ id: UUID, in source: TaskSource) -> TaskItem? {
        _ = revision
        return switch source {
        case .day(let date): editor(for: date).tasks.first { $0.id == id }
        case .week(let start): weekEditor(for: start).tasks.first { $0.id == id }
        case .project(let project): projectEditor(for: project)?.tasks.first { $0.id == id }
        }
    }

    /// Changes one task's details in place.
    func updateTask(_ id: UUID, in source: TaskSource, _ change: (inout TaskItem) -> Void) {
        editTasks(in: source) { tasks in
            guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
            change(&tasks[i])
        }
    }

    /// Adds a ready-made task to the end of a list; false when that list no longer exists.
    @discardableResult
    func addTask(_ task: TaskItem, to source: TaskSource) -> Bool {
        if case .project(let project) = source, projectEditor(for: project) == nil { return false }
        editTasks(in: source) { $0.append(task) }
        return true
    }

    /// Moves a task to another list, keeping its id, words, column and details. A task taken
    /// from a day or week into a project stays planned for that day or week.
    func moveTask(_ id: UUID, from source: TaskSource, to target: TaskSource) {
        guard source != target else { return }
        if case .project(let project) = target, projectEditor(for: project) == nil { return }
        var moved: TaskItem?
        editTasks(in: source) { tasks in
            moved = tasks.first { $0.id == id }
            tasks.remove(id: id)
        }
        guard var moved else { return }
        switch (source, target) {
        case (.day(let date), .project): moved.plan = .day(date)
        case (.week(let start), .project): moved.plan = .week(start)
        case (_, .day), (_, .week): moved.plan = nil
        case (.project, .project): break
        }
        editTasks(in: target) { $0.append(moved) }
    }

    /// Plans a task for a day or a week and returns the list it lives in afterwards. A project's
    /// task stays in its project and shows there too; one from a day or week list moves.
    @discardableResult
    func planTask(_ id: UUID, in source: TaskSource, for plan: TaskPlan?) -> TaskSource {
        if case .project = source {
            updateTask(id, in: source) { $0.plan = plan }
            return source
        }
        let target: TaskSource
        switch plan {
        case .day(let date): target = .day(date)
        case .week(let date): target = .week(calendar.startOfWeek(containing: date))
        case nil: return source
        }
        moveTask(id, from: source, to: target)
        return target
    }

    /// Project tasks planned for `day`: the same tasks, seen from the day's page.
    func plannedTasks(on day: LocalDate, today: LocalDate) -> [BoardCard] {
        projectCards { $0.plannedDay(today: today) == day }
    }

    /// Project tasks planned for the week `day` is in.
    func plannedTasks(inWeekOf day: LocalDate, today: LocalDate) -> [BoardCard] {
        projectCards { $0.isPlannedForWeek(of: day, today: today, calendar: calendar) }
    }

    private func projectCards(where matches: (TaskItem) -> Bool) -> [BoardCard] {
        _ = revision
        return ([nil] + folderRecords().map { Optional($0.id) }).flatMap { projectEditors(in: $0) }.flatMap { project in
            project.tasks.filter { !$0.isBlankText && matches($0) }
                .map { BoardCard(task: $0, source: .project(project.id), listTitle: project.displayTitle) }
        }
    }

    /// Every task made from this meeting, wherever it is now.
    func tasks(fromMeeting id: UUID, today: LocalDate) -> [BoardCard] {
        boardLists(today: today).flatMap { list in
            list.tasks.filter { $0.meeting?.id == id }.map { BoardCard(task: $0, source: list.source, listTitle: list.title) }
        }
    }
}
