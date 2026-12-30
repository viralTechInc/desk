import Foundation

// The To-dos board reads and writes the lists through the same editors the Day, Week and
// Projects pages use, so a page that is open follows and the change is saved and synced alike.
extension PlannerStore {
    /// Today's list, this week's, then every project's in sidebar order. Unfinished tasks from
    /// earlier days and weeks have already been carried into these.
    func boardLists(today: LocalDate) -> [BoardList] {
        _ = revision
        let week = calendar.startOfWeek(containing: today)
        var lists = [
            BoardList(source: .day(today), title: "Today", tasks: editor(for: today).tasks),
            BoardList(source: .week(week), title: "This week", tasks: weekEditor(for: week).tasks),
        ]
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

    /// Moves a task to another list, keeping its id, words and column.
    func moveTask(_ id: UUID, from source: TaskSource, to target: TaskSource) {
        guard source != target else { return }
        if case .project(let project) = target, projectEditor(for: project) == nil { return }
        var moved: TaskItem?
        editTasks(in: source) { tasks in
            moved = tasks.first { $0.id == id }
            tasks.remove(id: id)
        }
        guard let moved else { return }
        editTasks(in: target) { $0.append(moved) }
    }
}
