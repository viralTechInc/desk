import Foundation
import SwiftData
import Observation

enum SaveState: Equatable, Sendable {
    case idle
    case saving
    case saved(Date)
    case failed(String)
}

/// Which instances an edit to a recurring occurrence applies to.
enum EditScope: Sendable {
    case thisOccurrence
    case entireSeries
}

/// The single source of truth for planner data. All reads and writes go through here.
///
/// - Block/rule mutations are deterministic transactions: each captures a snapshot of the
///   affected records before and after, registers an undo that restores the snapshot, and
///   saves immediately.
/// - Notebook text is written into the model objects synchronously (so no view can ever
///   observe stale data) and persisted to disk with a short debounce; `flush()` forces it.
@MainActor
@Observable
final class PlannerStore {
    let container: ModelContainer
    let context: ModelContext
    var calendar: DeskCalendar {
        didSet { revision &+= 1 }
    }
    let undoManager = UndoManager()
    let now: @Sendable () -> Date

    /// Incremented on every data change so views re-derive occurrences.
    private(set) var revision = 0
    /// Incremented when pages are replaced wholesale (import, demo data) so notebook views reload.
    private(set) var pageGeneration = 0
    private(set) var saveState: SaveState = .idle

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var editors: [LocalDate: DayPageEditor] = [:]
    @ObservationIgnored private var weekEditors: [LocalDate: WeekPageEditor] = [:]
    @ObservationIgnored private var projectEditors: [UUID: ProjectEditor] = [:]
    @ObservationIgnored private var touchedPages: Set<LocalDate> = []
    @ObservationIgnored private var touchedWeeks: Set<LocalDate> = []

    init(container: ModelContainer, calendar: DeskCalendar = DeskCalendar(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.container = container
        self.context = container.mainContext
        self.context.autosaveEnabled = false
        self.calendar = calendar
        self.now = now
        undoManager.levelsOfUndo = 200
        // Explicit grouping: each transaction is one undo step regardless of run-loop timing.
        undoManager.groupsByEvent = false
    }

    // MARK: - Reads

    func occurrences(in range: ClosedRange<LocalDate>) -> [EventOccurrence] {
        let lo = range.lowerBound.key, hi = range.upperBound.key
        let blocks = fetch(FetchDescriptor<TimeBlock>(predicate: #Predicate { $0.dateKey >= lo && $0.dateKey <= hi }))
        let rules = fetch(FetchDescriptor<RecurrenceRule>(predicate: #Predicate { $0.effectiveStartKey <= hi }))
            .filter { $0.effectiveEndKey == nil || $0.effectiveEndKey! >= lo }
        let overrides = overrides(forRules: rules.map(\.id))
        return RecurrenceEngine.occurrences(
            in: range, rules: rules.map(\.input), overrides: overrides.map(\.input),
            singles: blocks.map(\.input), calendar: calendar)
    }

    func occurrences(on date: LocalDate) -> [EventOccurrence] {
        occurrences(in: date...date)
    }

    func occurrence(withID id: String, in range: ClosedRange<LocalDate>) -> EventOccurrence? {
        occurrences(in: range).first { $0.id == id }
    }

    func rule(withID id: UUID) -> RuleRecord? {
        fetchRule(id)?.record
    }

    var isEmpty: Bool {
        count(DailyPage.self) == 0 && count(TimeBlock.self) == 0 && count(RecurrenceRule.self) == 0 && count(Project.self) == 0
    }

    // MARK: - Notebook pages

    func editor(for date: LocalDate) -> DayPageEditor {
        if let e = editors[date] { return e }
        let page = fetchPage(date)
        let e = DayPageEditor(date: date, priorities: page?.priorities ?? [], brainDump: page?.brainDump ?? "",
                              tasks: page?.tasks ?? [], store: self)
        editors[date] = e
        return e
    }

    func weekEditor(for weekStart: LocalDate) -> WeekPageEditor {
        if let e = weekEditors[weekStart] { return e }
        let page = fetchWeek(weekStart)
        let e = WeekPageEditor(weekStart: weekStart, intentions: page?.intentions ?? [], brainDump: page?.brainDump ?? "",
                               tasks: page?.tasks ?? [], store: self)
        weekEditors[weekStart] = e
        return e
    }

    func setPriorities(_ priorities: [String], for date: LocalDate) {
        let page = fetchPage(date) ?? insertPage(date)
        guard page.priorities != priorities else { return }
        page.priorities = priorities
        page.updatedAt = now()
        touchedPages.insert(date)
        scheduleSave()
    }

    func setBrainDump(_ text: String, for date: LocalDate) {
        let page = fetchPage(date) ?? insertPage(date)
        guard page.brainDump != text else { return }
        page.brainDump = text
        page.updatedAt = now()
        touchedPages.insert(date)
        scheduleSave()
    }

    func setTasks(_ tasks: [TaskItem], for date: LocalDate) {
        let page = fetchPage(date) ?? insertPage(date)
        let kept = tasks.trimmedForStorage
        guard page.tasks != kept else { return }
        page.tasks = kept
        page.updatedAt = now()
        touchedPages.insert(date)
        scheduleSave()
    }

    func setIntentions(_ intentions: [String], for weekStart: LocalDate) {
        let page = fetchWeek(weekStart) ?? insertWeek(weekStart)
        guard page.intentions != intentions else { return }
        page.intentions = intentions
        page.updatedAt = now()
        touchedWeeks.insert(weekStart)
        scheduleSave()
    }

    func setWeekBrainDump(_ text: String, for weekStart: LocalDate) {
        let page = fetchWeek(weekStart) ?? insertWeek(weekStart)
        guard page.brainDump != text else { return }
        page.brainDump = text
        page.updatedAt = now()
        touchedWeeks.insert(weekStart)
        scheduleSave()
    }

    func setWeekTasks(_ tasks: [TaskItem], for weekStart: LocalDate) {
        let page = fetchWeek(weekStart) ?? insertWeek(weekStart)
        let kept = tasks.trimmedForStorage
        guard page.tasks != kept else { return }
        page.tasks = kept
        page.updatedAt = now()
        touchedWeeks.insert(weekStart)
        scheduleSave()
    }

    /// Carries every unfinished task from earlier days onto `today`, oldest first, above
    /// today's own tasks. Earlier pages keep only what was finished on them, so a task lives on
    /// until it's done and then stays on the day it was done. Returns how many tasks moved.
    @discardableResult
    func rollOverTasks(into today: LocalDate) -> Int {
        let todayKey = today.key
        let earlier = fetch(FetchDescriptor<DailyPage>(
            predicate: #Predicate { $0.dateKey < todayKey && $0.tasksRaw != nil },
            sortBy: [SortDescriptor(\.dateKey)]))
        var carried: [TaskItem] = []
        for page in earlier {
            guard let date = LocalDate(key: page.dateKey) else { continue }
            let tasks = editors[date]?.tasks ?? page.tasks
            let open = tasks.filter { !$0.isDone && !$0.isBlankText }
            guard !open.isEmpty else { continue }
            let finished = tasks.filter(\.isDone)
            if let e = editors[date] { e.tasks = finished } else { setTasks(finished, for: date) }
            carried += open
        }
        guard !carried.isEmpty else { return 0 }
        let todayEditor = editor(for: today)
        let present = Set(todayEditor.tasks.map(\.id))
        todayEditor.tasks = carried.filter { !present.contains($0.id) } + todayEditor.tasks
        return carried.count
    }

    /// Days and weeks after today's that hold open tasks, for the To-dos board.
    func upcomingLists(after today: LocalDate, week: LocalDate) -> [BoardList] {
        let todayKey = today.key, weekKey = week.key
        let days = fetch(FetchDescriptor<DailyPage>(predicate: #Predicate { $0.dateKey > todayKey && $0.tasksRaw != nil },
                                                    sortBy: [SortDescriptor(\.dateKey)]))
        let weeks = fetch(FetchDescriptor<WeeklyPage>(predicate: #Predicate { $0.weekStartKey > weekKey && $0.tasksRaw != nil },
                                                    sortBy: [SortDescriptor(\.weekStartKey)]))
        let lists = days.compactMap { LocalDate(key: $0.dateKey) }.map {
            BoardList(source: .day($0), title: calendar.nearDayString($0, today: today), tasks: editor(for: $0).tasks)
        } + weeks.compactMap { LocalDate(key: $0.weekStartKey) }.map {
            BoardList(source: .week($0), title: calendar.nearWeekString($0, today: today), tasks: weekEditor(for: $0).tasks)
        }
        return lists.filter { $0.tasks.contains { !$0.isDone } }
    }

    func weekReview(for weekStart: LocalDate) -> WeekReview? { fetchWeek(weekStart)?.review }

    /// Saves the end-of-week review on its week (debounced like other notebook text). Views
    /// that show whether a review is done re-derive when that changes.
    func setWeekReview(_ review: WeekReview?, for weekStart: LocalDate) {
        let page = fetchWeek(weekStart) ?? insertWeek(weekStart)
        guard page.reviewRaw != review?.storageJSON else { return }
        let wasCompleted = page.review?.isCompleted == true
        page.review = review
        page.updatedAt = now()
        if (review?.isCompleted == true) != wasCompleted { revision &+= 1 }
        touchedWeeks.insert(weekStart)
        scheduleSave()
    }

    /// At the start of a new week, the week brain dump follows: unfinished tasks from every
    /// earlier week move onto this week's list (finished ones stay on the week they were done),
    /// and the notes of the most recent earlier week that has any are copied in above anything
    /// already written here. Happens once per week, marked on the page, so clearing the text
    /// afterwards never brings it back. Returns whether anything was carried.
    @discardableResult
    func carryOverWeek(into weekStart: LocalDate) -> Bool {
        if fetchWeek(weekStart)?.carriedFromKey != nil { return false }
        let key = weekStart.key
        let earlier = fetch(FetchDescriptor<WeeklyPage>(
            predicate: #Predicate { $0.weekStartKey < key },
            sortBy: [SortDescriptor(\.weekStartKey)]))
        guard let latest = earlier.last else { return false }

        var carried: [TaskItem] = []
        for page in earlier {
            guard let start = LocalDate(key: page.weekStartKey) else { continue }
            let tasks = weekEditors[start]?.tasks ?? page.tasks
            let open = tasks.filter { !$0.isDone && !$0.isBlankText }
            guard !open.isEmpty else { continue }
            let finished = tasks.filter(\.isDone)
            if let e = weekEditors[start] { e.tasks = finished } else { setWeekTasks(finished, for: start) }
            carried += open
        }
        let notes = earlier.last { !$0.brainDump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { weekEditors[LocalDate(key: $0.weekStartKey)!]?.brainDump ?? $0.brainDump }
        guard !carried.isEmpty || notes != nil else { return false }

        let editor = weekEditor(for: weekStart)
        if !carried.isEmpty {
            let present = Set(editor.tasks.map(\.id))
            editor.tasks = carried.filter { !present.contains($0.id) } + editor.tasks
        }
        if let notes {
            let current = editor.brainDump
            editor.brainDump = current.isEmpty ? notes : notes + "\n\n" + current
        }
        let page = fetchWeek(weekStart) ?? insertWeek(weekStart)
        page.carriedFromKey = latest.weekStartKey
        page.updatedAt = now()
        touchedWeeks.insert(weekStart)
        scheduleSave()
        return true
    }

    func pageRecord(for date: LocalDate) -> PageRecord? { fetchPage(date)?.record }
    func weekRecord(for weekStart: LocalDate) -> WeekRecord? { fetchWeek(weekStart)?.record }

    private func insertPage(_ date: LocalDate) -> DailyPage {
        let p = DailyPage(dateKey: date.key, now: now())
        context.insert(p)
        return p
    }

    private func insertWeek(_ weekStart: LocalDate) -> WeeklyPage {
        let p = WeeklyPage(weekStartKey: weekStart.key, now: now())
        context.insert(p)
        return p
    }

    // MARK: - Every day

    /// The whole "Every day" list, ended habits included, in list order.
    func habitRecords() -> [HabitRecord] {
        _ = revision
        return DailyChecklist.sorted(fetch(FetchDescriptor<DailyHabit>()).map(\.record))
    }

    /// The habits still on the list from today on: what the list editor shows.
    func currentHabits() -> [HabitRecord] {
        let today = calendar.today(now: now())
        return habitRecords().filter { $0.isOnList(from: today) }
    }

    /// `date`'s checklist. Views that show it re-derive on every change.
    func habitLines(on date: LocalDate) -> [HabitLine] {
        _ = revision
        return DailyChecklist.lines(on: date, habits: habitRecords(), checks: fetchPage(date)?.habits ?? [])
    }

    /// Ticks a habit off on `date`, or back on.
    func toggleHabit(_ id: UUID, on date: LocalDate) {
        let page = fetchPage(date)
        let before = page?.habits ?? []
        let after = DailyChecklist.toggling(id, on: date, habits: habitRecords(), checks: before, now: now())
        guard after != before else { return }
        let model = page ?? insertPage(date)
        model.habits = after
        model.updatedAt = now()
        touchedPages.insert(date)
        revision &+= 1
        scheduleSave()
    }

    /// Adds a habit at the end of the list, from today on. Returns nil for blank text.
    @discardableResult
    func addHabit(_ text: String) -> HabitRecord? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let order = (fetch(FetchDescriptor<DailyHabit>()).map(\.sortOrder).max() ?? -1) + 1
        let record = HabitRecord(text: text, sortOrder: order, startsOn: calendar.today(now: now()), createdAt: now())
        context.insert(DailyHabit(record: record))
        commit()
        return record
    }

    /// Changes a habit's words on every day that hasn't ticked it off yet (ticked days keep
    /// the words they had). Blank text changes nothing.
    func renameHabit(_ id: UUID, to text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let habit = fetchHabit(id), habit.text != text else { return }
        habit.text = text
        habit.updatedAt = now()
        revision &+= 1
        scheduleSave()
    }

    /// Takes a habit off the list from today on. Earlier days keep it; one added today is
    /// deleted outright. Today keeps it only if it was already ticked off.
    func removeHabit(_ id: UUID) {
        guard let habit = fetchHabit(id) else { return }
        let today = calendar.today(now: now())
        if habit.startsOnKey >= today.key {
            context.delete(habit)
        } else {
            habit.endsAfterKey = calendar.adding(days: -1, to: today).key
            habit.updatedAt = now()
        }
        commit()
    }

    /// Reorders the list the editor shows (`currentHabits`), like `Array.move`.
    func moveHabits(fromOffsets source: IndexSet, toOffset destination: Int) {
        var ids = currentHabits().map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        reorderHabits(ids)
    }

    /// Puts the listed habits in this order (others keep theirs, after them).
    func reorderHabits(_ ids: [UUID]) {
        var changed = false
        for (index, id) in ids.enumerated() {
            guard let habit = fetchHabit(id), habit.sortOrder != index else { continue }
            habit.sortOrder = index
            habit.updatedAt = now()
            changed = true
        }
        guard changed else { return }
        commit()
    }

    private func fetchHabit(_ id: UUID) -> DailyHabit? {
        var d = FetchDescriptor<DailyHabit>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return fetch(d).first
    }

    // MARK: - Projects

    /// Folders in sidebar order.
    func folderRecords() -> [FolderRecord] {
        fetch(FetchDescriptor<ProjectFolder>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)])).map(\.record)
    }

    func folderRecord(_ id: UUID) -> FolderRecord? { fetchFolder(id)?.record }

    /// Projects in `folderID` (nil = top level), in sidebar order.
    func projectRecords(in folderID: UUID?) -> [ProjectRecord] {
        allProjects().filter { $0.folderID == folderID }.map(\.record)
    }

    func projectRecord(_ id: UUID) -> ProjectRecord? { fetchProject(id)?.record }

    var projectCount: Int { count(Project.self) }

    /// The editing object for a project, or nil once it has been deleted.
    func projectEditor(for id: UUID) -> ProjectEditor? {
        if let e = projectEditors[id] { return e }
        guard let p = fetchProject(id) else { return nil }
        let e = ProjectEditor(record: p.record, store: self)
        projectEditors[id] = e
        return e
    }

    /// Editors for every project in `folderID`, in sidebar order (rows observe these so a
    /// title being typed updates the sidebar at once).
    func projectEditors(in folderID: UUID?) -> [ProjectEditor] {
        projectRecords(in: folderID).compactMap { projectEditor(for: $0.id) }
    }

    func setProjectTitle(_ title: String, for id: UUID) {
        guard let p = fetchProject(id), p.title != title else { return }
        p.title = title
        p.updatedAt = now()
        scheduleSave()
    }

    func setProjectNotes(_ notes: String, for id: UUID) {
        guard let p = fetchProject(id), p.notes != notes else { return }
        p.notes = notes
        p.updatedAt = now()
        scheduleSave()
    }

    func setProjectTasks(_ tasks: [TaskItem], for id: UUID) {
        guard let p = fetchProject(id) else { return }
        let kept = tasks.trimmedForStorage
        guard p.tasks != kept else { return }
        p.tasks = kept
        p.updatedAt = now()
        scheduleSave()
    }

    @discardableResult
    func createFolder(named name: String) -> FolderRecord? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var created: FolderRecord?
        projectTransaction("New Folder", folders: [], projects: []) {
            let order = (fetch(FetchDescriptor<ProjectFolder>()).map(\.sortOrder).max() ?? -1) + 1
            let f = ProjectFolder(name: trimmed.isEmpty ? "Untitled folder" : trimmed, sortOrder: order, now: now())
            context.insert(f)
            created = f.record
            return ([f.id], [])
        }
        return created
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let f = fetchFolder(id), !trimmed.isEmpty, f.name != trimmed else { return }
        projectTransaction("Rename Folder", folders: [id], projects: []) {
            f.name = trimmed
            f.updatedAt = now()
            return ([], [])
        }
    }

    /// Removes a folder. Its projects are kept and move to the top level, after the ones
    /// already there. Undo puts everything back.
    func deleteFolder(_ id: UUID) {
        guard let f = fetchFolder(id) else { return }
        let inside = allProjects().filter { $0.folderID == id }
        projectTransaction("Delete Folder", folders: [id], projects: Set(inside.map(\.id))) {
            var order = (allProjects().filter { $0.folderID == nil }.map(\.sortOrder).max() ?? -1) + 1
            for p in inside {
                p.folderID = nil
                p.sortOrder = order
                p.updatedAt = now()
                order += 1
            }
            context.delete(f)
            return ([], [])
        }
    }

    @discardableResult
    func createProject(title: String = "", in folderID: UUID? = nil) -> ProjectRecord? {
        let folder = folderID.flatMap { fetchFolder($0) }?.id
        var created: ProjectRecord?
        projectTransaction("New Project", folders: [], projects: []) {
            let order = (allProjects().filter { $0.folderID == folder }.map(\.sortOrder).max() ?? -1) + 1
            let p = Project(folderID: folder, title: title.trimmingCharacters(in: .whitespacesAndNewlines), sortOrder: order, now: now())
            context.insert(p)
            created = p.record
            return ([], [p.id])
        }
        return created
    }

    /// Moves a project into `folderID` (nil = top level), after the projects already there.
    func moveProject(_ id: UUID, to folderID: UUID?) {
        guard let p = fetchProject(id), p.folderID != folderID else { return }
        if let folderID, fetchFolder(folderID) == nil { return }
        projectTransaction("Move Project", folders: [], projects: [id]) {
            p.folderID = folderID
            p.sortOrder = (allProjects().filter { $0.folderID == folderID && $0.id != id }.map(\.sortOrder).max() ?? -1) + 1
            p.updatedAt = now()
            return ([], [])
        }
    }

    func deleteProject(_ id: UUID) {
        guard let p = fetchProject(id) else { return }
        projectTransaction("Delete Project", folders: [], projects: [id]) {
            context.delete(p)
            return ([], [])
        }
    }

    /// Adds what a life-data import planned, as one undoable step. A folder whose name is
    /// already in the sidebar is reused, and a project whose title is already in that folder
    /// gets the new notes added below its own, so importing again never doubles a page.
    @discardableResult
    func applyLifeImport(_ planned: [PlannedFolder]) -> (folders: Int, projects: Int) {
        func key(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let folders = fetch(FetchDescriptor<ProjectFolder>())
        let projects = allProjects()
        var existingFolder: [String: ProjectFolder] = [:]
        for f in folders where existingFolder[key(f.name)] == nil { existingFolder[key(f.name)] = f }
        var touchedProjects = Set<UUID>()
        for folder in planned {
            guard let f = existingFolder[key(folder.name)] else { continue }
            let titles = Set(folder.projects.map { key($0.title) })
            for p in projects where p.folderID == f.id && titles.contains(key(p.title)) { touchedProjects.insert(p.id) }
        }
        var counts = (folders: 0, projects: 0)
        guard !planned.isEmpty else { return counts }
        projectTransaction("Import", folders: Set(existingFolder.values.map(\.id)), projects: touchedProjects,
                           restoringNotesOf: touchedProjects) {
            var createdFolders = Set<UUID>()
            var createdProjects = Set<UUID>()
            var folderOrder = (folders.map(\.sortOrder).max() ?? -1) + 1
            for plan in planned where !plan.projects.isEmpty {
                let folder: ProjectFolder
                if let f = existingFolder[key(plan.name)] {
                    folder = f
                } else {
                    let name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    folder = ProjectFolder(name: name.isEmpty ? "Imported" : name, sortOrder: folderOrder, now: now())
                    folderOrder += 1
                    context.insert(folder)
                    existingFolder[key(plan.name)] = folder
                    createdFolders.insert(folder.id)
                    counts.folders += 1
                }
                let inside = projects.filter { $0.folderID == folder.id }
                var order = (inside.map(\.sortOrder).max() ?? -1) + 1
                for project in plan.projects {
                    if let match = inside.first(where: { key($0.title) == key(project.title) }) {
                        let joiner = match.notes.isEmpty ? "" : "\n\n———\n\n"
                        match.notes += joiner + project.notes
                        match.updatedAt = now()
                        projectEditors[match.id]?.load(title: match.title, notes: match.notes, tasks: match.tasks)
                    } else {
                        let p = Project(folderID: folder.id, title: project.title.trimmingCharacters(in: .whitespacesAndNewlines),
                                        notes: project.notes, sortOrder: order, now: now())
                        order += 1
                        context.insert(p)
                        createdProjects.insert(p.id)
                        counts.projects += 1
                    }
                }
            }
            return (createdFolders, createdProjects)
        }
        return counts
    }

    private func allProjects() -> [Project] {
        fetch(FetchDescriptor<Project>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]))
    }

    /// Drops editors whose project no longer exists (after undo/redo or a bulk change).
    private func pruneProjectEditors() {
        for id in projectEditors.keys where fetchProject(id) == nil { projectEditors[id] = nil }
    }

    // MARK: - Meeting transcripts

    /// Every transcript, newest first.
    func meetingRecords() -> [MeetingRecord] {
        fetch(FetchDescriptor<MeetingNote>(sortBy: [SortDescriptor(\.startedAt, order: .reverse)])).map(\.record)
    }

    /// Transcripts recorded for one calendar event on one day, newest first.
    func meetingRecords(forEvent eventIdentifier: String, on date: LocalDate) -> [MeetingRecord] {
        let key = date.key
        let d = FetchDescriptor<MeetingNote>(predicate: #Predicate { $0.dateKey == key && $0.eventIdentifier == eventIdentifier },
                                             sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        return fetch(d).map(\.record)
    }

    /// Saves a finished recording at once (a transcript is never left waiting on a debounce),
    /// and files it as a page in the Projects folder "Meetings".
    @discardableResult
    func addMeeting(title: String, eventIdentifier: String?, startedAt: Date, endedAt: Date, transcript: String,
                    about: String? = nil, copilotNotes: String? = nil) -> MeetingRecord {
        func kept(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        let note = MeetingNote(dateKey: calendar.localDate(from: startedAt).key, eventIdentifier: eventIdentifier,
                               title: title.trimmingCharacters(in: .whitespacesAndNewlines), startedAt: startedAt,
                               endedAt: endedAt, transcript: transcript, about: kept(about),
                               copilotNotes: kept(copilotNotes), now: now())
        context.insert(note)
        fileInProjects(note)
        revision &+= 1
        flush()
        return note.record
    }

    /// The name of the Projects folder every meeting is filed in.
    static let meetingsFolderName = "Meetings"

    /// Files meetings recorded before meetings went into Projects. A meeting whose page was
    /// deleted later is not filed again. Returns how many were filed.
    @discardableResult
    func fileUnfiledMeetings() -> Int {
        let unfiled = fetch(FetchDescriptor<MeetingNote>(predicate: #Predicate { $0.projectID == nil },
                                                         sortBy: [SortDescriptor(\.startedAt)]))
        guard !unfiled.isEmpty else { return 0 }
        for note in unfiled { fileInProjects(note) }
        commit()
        return unfiled.count
    }

    /// The "Meetings" folder, made when it isn't there yet. Not undoable: it comes with a
    /// recording, not with an edit.
    private func meetingsFolder() -> ProjectFolder {
        let name = Self.meetingsFolderName
        let folders = fetch(FetchDescriptor<ProjectFolder>())
        if let f = folders.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame }) {
            return f
        }
        let f = ProjectFolder(name: name, sortOrder: (folders.map(\.sortOrder).max() ?? -1) + 1, now: now())
        context.insert(f)
        return f
    }

    /// Adds the meeting's page at the top of Projects › Meetings (newest first) and links it.
    private func fileInProjects(_ note: MeetingNote) {
        let folder = meetingsFolder()
        let first = (allProjects().filter { $0.folderID == folder.id }.map(\.sortOrder).min() ?? 1) - 1
        let title = note.title.isEmpty ? "Meeting \(note.startedAt.formatted(date: .abbreviated, time: .shortened))" : note.title
        let project = Project(folderID: folder.id, title: title, notes: note.record.projectNotes, sortOrder: first, now: now())
        context.insert(project)
        note.projectID = project.id
    }

    /// Saves what the AI copilot wrote after the meeting was saved (its summary arrives a little
    /// later) and rewrites the meeting's page to match, unless that page was edited since.
    func setMeetingCopilotNotes(_ id: UUID, to notes: String) {
        guard let note = fetchMeeting(id) else { return }
        let pageBefore = note.record.projectNotes
        note.copilotNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pid = note.projectID, let p = fetchProject(pid), p.notes == pageBefore {
            p.notes = note.record.projectNotes
            p.updatedAt = now()
            projectEditors[pid]?.load(title: p.title, notes: p.notes, tasks: p.tasks)
        }
        commit()
    }

    /// A new transcript for a meeting (transcribed again from its kept audio). Its page in
    /// Projects follows while nobody has edited it.
    func setMeetingTranscript(_ id: UUID, to transcript: String) {
        guard let note = fetchMeeting(id) else { return }
        let pageBefore = note.record.projectNotes
        note.transcript = transcript
        if let pid = note.projectID, let p = fetchProject(pid), p.notes == pageBefore {
            p.notes = note.record.projectNotes
            p.updatedAt = now()
            projectEditors[pid]?.load(title: p.title, notes: p.notes, tasks: p.tasks)
        }
        commit()
    }

    func renameMeeting(_ id: UUID, to title: String) {
        guard let note = fetchMeeting(id) else { return }
        // The page in Projects follows while it still has the meeting's name.
        if let pid = note.projectID, let p = fetchProject(pid), p.title == note.title {
            p.title = title
            p.updatedAt = now()
            projectEditors[pid]?.load(title: p.title, notes: p.notes, tasks: p.tasks)
        }
        note.title = title
        revision &+= 1
        scheduleSave()
    }

    /// Not undoable; the transcripts view confirms first. The meeting's page in Projects stays.
    func deleteMeeting(_ id: UUID) {
        guard let note = fetchMeeting(id) else { return }
        context.delete(note)
        revision &+= 1
        flush()
    }

    private func fetchMeeting(_ id: UUID) -> MeetingNote? {
        var d = FetchDescriptor<MeetingNote>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return fetch(d).first
    }

    // MARK: - Block mutations

    /// Creates a one-off block, or a weekly routine when the draft has weekdays.
    @discardableResult
    func createBlock(_ draft: BlockDraft, undoName: String = "Add Block") -> EventOccurrence? {
        let d = normalized(draft)
        var createdID: String?
        transaction(undoName, blocks: [], rules: []) {
            if d.isRecurring {
                let rule = RecurrenceRule(title: d.title, category: d.category, note: d.note,
                                          startMinutes: d.startMinutes, endMinutes: d.endMinutes,
                                          weekdays: d.weekdays, effectiveStart: d.date, now: now())
                context.insert(rule)
                createdID = EventOccurrence(source: .recurring(ruleID: rule.id, originalDate: d.date), date: d.date,
                                            title: "", startMinutes: 0, endMinutes: 0, category: .work, note: "",
                                            isException: false).id
                return ([], [rule.id])
            } else {
                let block = TimeBlock(dateKey: d.date.key, title: d.title, startMinutes: d.startMinutes,
                                      endMinutes: d.endMinutes, category: d.category, note: d.note, now: now())
                context.insert(block)
                createdID = EventOccurrence(source: .single(blockID: block.id), date: d.date, title: "",
                                            startMinutes: 0, endMinutes: 0, category: .work, note: "",
                                            isException: false).id
                return ([block.id], [])
            }
        }
        guard let createdID else { return nil }
        // When a routine is created on a day it doesn't repeat on, the occurrence shown is
        // the first generated one; look it up in a week window.
        let window = d.date...calendar.adding(days: 7, to: d.date)
        return occurrence(withID: createdID, in: window) ?? occurrences(in: window).first { occ in
            if case .recurring(let rid, _) = occ.source, case .recurring(let cid, _)? = parseSource(createdID) { return rid == cid }
            return false
        }
    }

    /// Applies an edited draft to an occurrence.
    func update(_ occ: EventOccurrence, with draft: BlockDraft, scope: EditScope) {
        let d = normalized(draft)
        switch occ.source {
        case .single(let blockID):
            updateSingle(blockID: blockID, draft: d)
        case .recurring(let ruleID, let originalDate):
            switch scope {
            case .thisOccurrence:
                overrideOccurrence(ruleID: ruleID, originalDate: originalDate, draft: d)
            case .entireSeries:
                updateSeries(ruleID: ruleID, anchor: occ, draft: d)
            }
        }
    }

    /// Moves an occurrence to a new date/start time, preserving its duration.
    func move(_ occ: EventOccurrence, toDate date: LocalDate, startMinutes: Int, scope: EditScope) {
        let duration = occ.durationMinutes
        var draft = BlockDraft(from: occ, weekdays: currentWeekdays(for: occ))
        draft.date = date
        draft.startMinutes = startMinutes
        draft.endMinutes = startMinutes + duration
        update(occ, with: draft, scope: scope)
    }

    /// Changes an occurrence's end time.
    func resize(_ occ: EventOccurrence, endMinutes: Int, scope: EditScope) {
        var draft = BlockDraft(from: occ, weekdays: currentWeekdays(for: occ))
        draft.endMinutes = endMinutes
        update(occ, with: draft, scope: scope)
    }

    func delete(_ occ: EventOccurrence, scope: EditScope) {
        switch occ.source {
        case .single(let blockID):
            transaction("Delete Block", blocks: [blockID], rules: []) {
                if let b = fetchBlock(blockID) { context.delete(b) }
                return ([], [])
            }
        case .recurring(let ruleID, let originalDate):
            switch scope {
            case .thisOccurrence:
                transaction("Skip Occurrence", blocks: [], rules: [ruleID]) {
                    let o = fetchOverride(ruleID: ruleID, originalDate: originalDate)
                        ?? insertOverride(ruleID: ruleID, originalDate: originalDate)
                    o.isCancelled = true
                    o.updatedAt = now()
                    return ([], [])
                }
            case .entireSeries:
                transaction("Delete Routine", blocks: [], rules: [ruleID]) {
                    deleteRuleAndOverrides(ruleID)
                    return ([], [])
                }
            }
        }
    }

    /// Creates a one-off copy of the occurrence on the same date.
    @discardableResult
    func duplicate(_ occ: EventOccurrence) -> EventOccurrence? {
        let draft = BlockDraft(title: occ.title, date: occ.date, startMinutes: occ.startMinutes,
                               endMinutes: occ.endMinutes, category: occ.category, note: occ.note)
        var result: EventOccurrence?
        transaction("Duplicate Block", blocks: [], rules: []) {
            let block = TimeBlock(dateKey: draft.date.key, title: draft.title, startMinutes: draft.startMinutes,
                                  endMinutes: draft.endMinutes, category: draft.category, note: draft.note, now: now())
            context.insert(block)
            result = EventOccurrence(source: .single(blockID: block.id), date: draft.date, title: draft.title,
                                     startMinutes: draft.startMinutes, endMinutes: draft.endMinutes,
                                     category: draft.category, note: draft.note, isException: false)
            return ([block.id], [])
        }
        return result
    }

    /// The weekday set of the series an occurrence belongs to (empty for single blocks).
    func currentWeekdays(for occ: EventOccurrence) -> WeekdaySet {
        if case .recurring(let ruleID, _) = occ.source, let r = fetchRule(ruleID) { return r.weekdays }
        return .none
    }

    // MARK: Mutation internals

    private func normalized(_ draft: BlockDraft) -> BlockDraft {
        var d = draft
        let n = TimeRules.normalized(start: d.startMinutes, end: d.endMinutes)
        d.startMinutes = n.start
        d.endMinutes = n.end
        d.title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return d
    }

    private func updateSingle(blockID: UUID, draft d: BlockDraft) {
        guard let block = fetchBlock(blockID) else { return }
        if d.isRecurring {
            // Promote a one-off block into a weekly routine starting on its date.
            transaction("Repeat Block", blocks: [blockID], rules: []) {
                context.delete(block)
                let rule = RecurrenceRule(title: d.title, category: d.category, note: d.note,
                                          startMinutes: d.startMinutes, endMinutes: d.endMinutes,
                                          weekdays: d.weekdays, effectiveStart: d.date, now: now())
                context.insert(rule)
                return ([], [rule.id])
            }
        } else {
            transaction("Edit Block", blocks: [blockID], rules: []) {
                block.title = d.title
                block.dateKey = d.date.key
                block.startMinutes = d.startMinutes
                block.endMinutes = d.endMinutes
                block.category = d.category
                block.note = d.note
                block.updatedAt = now()
                return ([], [])
            }
        }
    }

    private func overrideOccurrence(ruleID: UUID, originalDate: LocalDate, draft d: BlockDraft) {
        guard let rule = fetchRule(ruleID) else { return }
        transaction("Edit Occurrence", blocks: [], rules: [ruleID]) {
            let o = fetchOverride(ruleID: ruleID, originalDate: originalDate)
                ?? insertOverride(ruleID: ruleID, originalDate: originalDate)
            o.isCancelled = false
            o.title = d.title == rule.title ? nil : d.title
            o.dateKey = d.date == originalDate ? nil : d.date.key
            o.startMinutes = d.startMinutes == rule.startMinutes ? nil : d.startMinutes
            o.endMinutes = d.endMinutes == rule.endMinutes ? nil : d.endMinutes
            o.category = d.category == rule.category ? nil : d.category
            o.note = d.note == rule.note ? nil : d.note
            o.updatedAt = now()
            if o.isNoOp { context.delete(o) }
            return ([], [])
        }
    }

    /// Series edit policy (see RecurrenceEngine docs):
    /// - Fields the user changed are written to the rule. For the anchor occurrence (the one
    ///   being edited), any override on those same fields is cleared so the edit is visible there.
    /// - Other exceptions keep the fields they explicitly overrode and follow the series otherwise.
    /// - A date change rotates the weekday set by the moved number of days.
    /// - Turning recurrence off converts the series into a single block on the edited date.
    /// - Overrides whose original date the rule no longer generates are deleted.
    private func updateSeries(ruleID: UUID, anchor: EventOccurrence, draft d: BlockDraft) {
        guard let rule = fetchRule(ruleID), case .recurring(_, let originalDate) = anchor.source else { return }
        if !d.isRecurring {
            transaction("Stop Repeating", blocks: [], rules: [ruleID]) {
                deleteRuleAndOverrides(ruleID)
                let block = TimeBlock(dateKey: d.date.key, title: d.title, startMinutes: d.startMinutes,
                                      endMinutes: d.endMinutes, category: d.category, note: d.note, now: now())
                context.insert(block)
                return ([block.id], [])
            }
            return
        }
        transaction("Edit Routine", blocks: [], rules: [ruleID]) {
            let anchorOverride = fetchOverride(ruleID: ruleID, originalDate: originalDate)
            // "Changed" is judged against what the anchor currently displays (so an edit made
            // through an overridden occurrence is detected), but values are applied to the
            // rule as absolutes.
            if d.title != anchor.title { rule.title = d.title; anchorOverride?.title = nil }
            if d.category != anchor.category { rule.category = d.category; anchorOverride?.category = nil }
            if d.note != anchor.note { rule.note = d.note; anchorOverride?.note = nil }
            if d.startMinutes != anchor.startMinutes || d.endMinutes != anchor.endMinutes {
                rule.startMinutes = d.startMinutes
                rule.endMinutes = d.endMinutes
                anchorOverride?.startMinutes = nil
                anchorOverride?.endMinutes = nil
            }
            var weekdays = d.weekdays
            if d.date != anchor.date {
                // Rotate the pattern so the anchor's original weekday lands on the target weekday.
                let dayDelta = ((calendar.days(from: originalDate, to: d.date) % 7) + 7) % 7
                weekdays = WeekdaySet(weekdays.days.map { wd in
                    Weekday(rawValue: (wd.rawValue - 1 + dayDelta) % 7 + 1)!
                })
                anchorOverride?.dateKey = nil
            }
            if weekdays != rule.weekdays {
                rule.weekdays = weekdays
            }
            // Make sure the day the user is looking at is covered by the series.
            if d.date.key < rule.effectiveStartKey { rule.effectiveStartKey = d.date.key }
            rule.updatedAt = now()
            if let o = anchorOverride, o.isNoOp { context.delete(o) }
            pruneOrphanOverrides(for: rule)
            return ([], [])
        }
    }

    private func pruneOrphanOverrides(for rule: RecurrenceRule) {
        let input = rule.input
        for o in overrides(forRules: [rule.id]) {
            let original = LocalDate(key: o.originalDateKey)!
            if !input.generates(on: original, calendar: calendar) || o.isNoOp {
                context.delete(o)
            }
        }
    }

    private func deleteRuleAndOverrides(_ ruleID: UUID) {
        for o in overrides(forRules: [ruleID]) { context.delete(o) }
        if let r = fetchRule(ruleID) { context.delete(r) }
    }

    private func insertOverride(ruleID: UUID, originalDate: LocalDate) -> OccurrenceOverride {
        let o = OccurrenceOverride(ruleID: ruleID, originalDate: originalDate, now: now())
        context.insert(o)
        return o
    }

    private func parseSource(_ id: String) -> OccurrenceSource? {
        let parts = id.split(separator: ":")
        if parts.count == 2, parts[0] == "single", let u = UUID(uuidString: String(parts[1])) { return .single(blockID: u) }
        if parts.count == 3, parts[0] == "rule", let u = UUID(uuidString: String(parts[1])),
           let k = Int(parts[2]), let d = LocalDate(key: k) { return .recurring(ruleID: u, originalDate: d) }
        return nil
    }

    // MARK: - Transactions & undo

    /// Snapshot of a set of blocks and rules (with all their overrides). Restoring a snapshot
    /// deletes everything in scope and re-inserts the captured records.
    struct Snapshot: Sendable {
        var blockIDs: Set<UUID>
        var ruleIDs: Set<UUID>
        var blocks: [BlockRecord]
        var rules: [RuleRecord]
        var overrides: [OverrideRecord]
        var folderIDs: Set<UUID> = []
        var projectIDs: Set<UUID> = []
        var folders: [FolderRecord] = []
        var projects: [ProjectRecord] = []
        /// Projects whose notes this snapshot restores too (an import that merged into them);
        /// other projects only get their placement back, as notes are edited outside undo.
        var notesProjectIDs: Set<UUID> = []
    }

    private func snapshot(blocks: Set<UUID>, rules: Set<UUID>, folders: Set<UUID> = [], projects: Set<UUID> = []) -> Snapshot {
        Snapshot(blockIDs: blocks, ruleIDs: rules,
                 blocks: blocks.compactMap { fetchBlock($0)?.record },
                 rules: rules.compactMap { fetchRule($0)?.record },
                 overrides: overrides(forRules: Array(rules)).map(\.record),
                 folderIDs: folders, projectIDs: projects,
                 folders: folders.compactMap { fetchFolder($0)?.record },
                 projects: projects.compactMap { fetchProject($0)?.record })
    }

    /// The projects counterpart of `transaction`: scope is folders and projects.
    private func projectTransaction(_ name: String, folders: Set<UUID>, projects: Set<UUID>,
                                    restoringNotesOf notesProjects: Set<UUID> = [],
                                    _ body: () -> (folders: Set<UUID>, projects: Set<UUID>)) {
        var before = snapshot(blocks: [], rules: [], folders: folders, projects: projects)
        let created = body()
        let scopeFolders = folders.union(created.folders)
        let scopeProjects = projects.union(created.projects)
        before.folderIDs = scopeFolders
        before.projectIDs = scopeProjects
        before.notesProjectIDs = notesProjects
        var after = snapshot(blocks: [], rules: [], folders: scopeFolders, projects: scopeProjects)
        after.notesProjectIDs = notesProjects
        registerUndo(name: name, restoring: before, redoing: after)
        pruneProjectEditors()
        commit()
    }

    /// Runs `body` as an undoable transaction. `body` returns the IDs it created so they join
    /// the snapshot scope.
    private func transaction(_ name: String, blocks: Set<UUID>, rules: Set<UUID>,
                             _ body: () -> (blocks: Set<UUID>, rules: Set<UUID>)) {
        var before = snapshot(blocks: blocks, rules: rules)
        let created = body()
        let scopeBlocks = blocks.union(created.blocks)
        let scopeRules = rules.union(created.rules)
        before.blockIDs = scopeBlocks
        before.ruleIDs = scopeRules
        let after = snapshot(blocks: scopeBlocks, rules: scopeRules)
        registerUndo(name: name, restoring: before, redoing: after)
        commit()
    }

    private func registerUndo(name: String, restoring before: Snapshot, redoing after: Snapshot) {
        let needsGroup = !undoManager.isUndoing && !undoManager.isRedoing
        if needsGroup { undoManager.beginUndoGrouping() }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.restore(before)
                store.registerUndo(name: name, restoring: after, redoing: before)
            }
        }
        undoManager.setActionName(name)
        if needsGroup { undoManager.endUndoGrouping() }
    }

    private func restore(_ s: Snapshot) {
        // Update in place where an object with the same ID still exists: deleting and
        // re-inserting a model with the same unique attribute in one transaction is merged
        // by SwiftData and the record would vanish.
        let blockRecords = Dictionary(uniqueKeysWithValues: s.blocks.map { ($0.id, $0) })
        for id in s.blockIDs {
            switch (fetchBlock(id), blockRecords[id]) {
            case (let existing?, let record?): existing.apply(record)
            case (let existing?, nil): context.delete(existing)
            case (nil, let record?): context.insert(TimeBlock(record: record))
            case (nil, nil): break
            }
        }
        let ruleRecords = Dictionary(uniqueKeysWithValues: s.rules.map { ($0.id, $0) })
        for id in s.ruleIDs {
            switch (fetchRule(id), ruleRecords[id]) {
            case (let existing?, let record?): existing.apply(record)
            case (let existing?, nil): context.delete(existing)
            case (nil, let record?): context.insert(RecurrenceRule(record: record))
            case (nil, nil): break
            }
        }
        let overrideRecords = Dictionary(uniqueKeysWithValues: s.overrides.map { ($0.id, $0) })
        let existingOverrides = overrides(forRules: Array(s.ruleIDs))
        var seen: Set<UUID> = []
        for o in existingOverrides {
            if let record = overrideRecords[o.id] { o.apply(record); seen.insert(o.id) } else { context.delete(o) }
        }
        for (id, record) in overrideRecords where !seen.contains(id) {
            context.insert(OccurrenceOverride(record: record))
        }
        let folderRecords = Dictionary(uniqueKeysWithValues: s.folders.map { ($0.id, $0) })
        for id in s.folderIDs {
            switch (fetchFolder(id), folderRecords[id]) {
            case (let existing?, let record?): existing.apply(record)
            case (let existing?, nil): context.delete(existing)
            case (nil, let record?): context.insert(ProjectFolder(record: record))
            case (nil, nil): break
            }
        }
        let projectRecords = Dictionary(uniqueKeysWithValues: s.projects.map { ($0.id, $0) })
        for id in s.projectIDs {
            switch (fetchProject(id), projectRecords[id]) {
            case (let existing?, let record?):
                existing.applyPlacement(record)
                if s.notesProjectIDs.contains(id), existing.notes != record.notes {
                    existing.notes = record.notes
                    projectEditors[id]?.load(title: existing.title, notes: record.notes, tasks: existing.tasks)
                }
            case (let existing?, nil): context.delete(existing)
            case (nil, let record?): context.insert(Project(record: record))
            case (nil, nil): break
            }
        }
        pruneProjectEditors()
        commit()
    }

    /// Saves immediately and notifies observers.
    private func commit() {
        revision &+= 1
        flush()
    }

    // MARK: - Saving

    func scheduleSave(after delay: Duration = .milliseconds(600)) {
        saveTask?.cancel()
        if case .saving = saveState {} else { saveState = .saving }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes all pending changes to disk now. Safe to call at any time.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        pruneBlankPages()
        guard context.hasChanges else {
            if case .saving = saveState { saveState = .saved(now()) }
            return
        }
        do {
            try context.save()
            saveState = .saved(now())
        } catch {
            saveState = .failed(error.localizedDescription)
        }
    }

    /// Pages that end up with no text are removed so the store never fills with empty days.
    private func pruneBlankPages() {
        for date in touchedPages {
            if let p = fetchPage(date), p.isBlank { context.delete(p) }
        }
        touchedPages.removeAll()
        for week in touchedWeeks {
            if let p = fetchWeek(week), p.isBlank { context.delete(p) }
        }
        touchedWeeks.removeAll()
    }

    // MARK: - Backup

    func exportBackup() throws -> Data {
        try BackupDocument.encoder().encode(backupDocument())
    }

    /// Everything in the store as one value; also what a shared desk publishes.
    func backupDocument() -> BackupDocument {
        flush()
        return BackupDocument(
            exportedAt: now(), timeZone: calendar.timeZone.identifier,
            pages: fetch(FetchDescriptor<DailyPage>(sortBy: [SortDescriptor(\.dateKey)])).map(\.record),
            weeks: fetch(FetchDescriptor<WeeklyPage>(sortBy: [SortDescriptor(\.weekStartKey)])).map(\.record),
            blocks: fetch(FetchDescriptor<TimeBlock>(sortBy: [SortDescriptor(\.dateKey), SortDescriptor(\.startMinutes)])).map(\.record),
            rules: fetch(FetchDescriptor<RecurrenceRule>(sortBy: [SortDescriptor(\.createdAt)])).map(\.record),
            overrides: fetch(FetchDescriptor<OccurrenceOverride>(sortBy: [SortDescriptor(\.originalDateKey)])).map(\.record),
            folders: folderRecords(),
            projects: allProjects().map(\.record),
            meetings: meetingRecords(),
            habits: DailyChecklist.sorted(fetch(FetchDescriptor<DailyHabit>()).map(\.record)))
    }

    static func decodeBackup(_ data: Data) throws -> BackupDocument {
        let doc = try BackupDocument.decoder().decode(BackupDocument.self, from: data)
        guard doc.version <= DeskSchema.backupVersion else {
            throw BackupError.newerVersion(doc.version)
        }
        return doc
    }

    /// Replaces all data with the backup's contents. Not undoable; callers confirm first.
    func importBackup(_ doc: BackupDocument) throws {
        flush()
        deleteAllData()
        insert(doc)
        try context.save()
        afterBulkChange()
    }

    func insert(_ doc: BackupDocument) {
        for r in doc.pages { context.insert(DailyPage(record: r)) }
        for r in doc.weeks { context.insert(WeeklyPage(record: r)) }
        for r in doc.blocks { context.insert(TimeBlock(record: r)) }
        for r in doc.rules { context.insert(RecurrenceRule(record: r)) }
        for r in doc.overrides { context.insert(OccurrenceOverride(record: r)) }
        for r in doc.folders { context.insert(ProjectFolder(record: r)) }
        for r in doc.projects { context.insert(Project(record: r)) }
        for r in doc.meetings { context.insert(MeetingNote(record: r)) }
        for r in doc.habits { context.insert(DailyHabit(record: r)) }
    }

    /// Removes exactly the records `SeedData` adds for the week containing `date`, leaving
    /// everything the user made alone. Matching is by content, since demo IDs are random.
    /// Returns how many rules, blocks and pages were removed.
    @discardableResult
    func removeDemoData(weekContaining date: LocalDate) -> Int {
        let seed = SeedData.document(weekContaining: date, calendar: calendar)
        var removed = 0

        let rules = fetch(FetchDescriptor<RecurrenceRule>())
        var removedRuleIDs: Set<UUID> = []
        for seedRule in seed.rules {
            if let match = rules.first(where: { r in
                !removedRuleIDs.contains(r.id) && Self.matches(r, seedRule)
            }) {
                removedRuleIDs.insert(match.id)
                context.delete(match)
                removed += 1
            }
        }
        if !removedRuleIDs.isEmpty {
            for o in overrides(forRules: Array(removedRuleIDs)) { context.delete(o) }
        }

        let blocks = fetch(FetchDescriptor<TimeBlock>())
        for seedBlock in seed.blocks {
            if let match = blocks.first(where: { Self.matches($0, seedBlock) }) {
                context.delete(match)
                removed += 1
            }
        }

        for seedPage in seed.pages {
            if let page = fetchPage(seedPage.date), page.priorities == seedPage.priorities, page.brainDump == seedPage.brainDump,
               page.tasks.map(\.text) == seedPage.tasks.map(\.text) {
                context.delete(page)
                removed += 1
            }
        }
        for seedWeek in seed.weeks {
            if let week = fetchWeek(seedWeek.weekStart),
               DayPageEditor.trimmed(week.intentions) == DayPageEditor.trimmed(seedWeek.intentions), week.brainDump.isEmpty,
               week.tasks.map(\.text) == seedWeek.tasks.map(\.text) {
                context.delete(week)
                removed += 1
            }
        }
        afterBulkChange()
        return removed
    }

    private static func matches(_ r: RecurrenceRule, _ seed: RuleRecord) -> Bool {
        guard r.title == seed.title, r.categoryRaw == seed.category.rawValue, r.note == seed.note else { return false }
        guard r.startMinutes == seed.startMinutes, r.endMinutes == seed.endMinutes else { return false }
        return r.weekdayMask == seed.weekdays.mask && r.effectiveStartKey == seed.effectiveStart.key && r.effectiveEndKey == nil
    }

    private static func matches(_ b: TimeBlock, _ seed: BlockRecord) -> Bool {
        guard b.dateKey == seed.date.key, b.title == seed.title, b.categoryRaw == seed.category.rawValue else { return false }
        return b.startMinutes == seed.startMinutes && b.endMinutes == seed.endMinutes && b.note == seed.note
    }

    func deleteAllData() {
        for p in fetch(FetchDescriptor<DailyPage>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<WeeklyPage>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<TimeBlock>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<RecurrenceRule>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<OccurrenceOverride>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<ProjectFolder>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<Project>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<MeetingNote>()) { context.delete(p) }
        for p in fetch(FetchDescriptor<DailyHabit>()) { context.delete(p) }
    }

    /// Call after bulk replacement so editors and undo don't refer to stale objects.
    func afterBulkChange() {
        editors.removeAll()
        weekEditors.removeAll()
        projectEditors.removeAll()
        touchedPages.removeAll()
        touchedWeeks.removeAll()
        undoManager.removeAllActions()
        revision &+= 1
        pageGeneration &+= 1
        flush()
    }

    enum BackupError: LocalizedError {
        case newerVersion(Int)
        var errorDescription: String? {
            switch self {
            case .newerVersion(let v): "This backup was made by a newer version of Desk (format \(v))."
            }
        }
    }

    // MARK: - Device sync

    /// What "Sync my devices" works on: everything except meeting transcripts, which stay
    /// on the device that recorded them.
    func syncDocument() -> BackupDocument {
        var doc = backupDocument()
        doc.meetings = []
        return doc
    }

    /// Makes the planner match `target` (the merged result of every device), touching only
    /// what differs: rows are changed in place, pages being edited keep their editors, and
    /// meeting transcripts are left alone. Returns whether anything changed.
    @discardableResult
    func applySync(_ target: BackupDocument) -> Bool {
        let current = syncDocument()
        guard !current.hasSameContent(as: target) else { return false }

        // Daily pages. A page missing from the target has been emptied everywhere.
        let wantedPages = Dictionary(target.pages.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.pages where wantedPages[old.date] == nil {
            if let model = fetchPage(old.date) { context.delete(model) }
            editors[old.date]?.load(priorities: [], brainDump: "", tasks: [])
        }
        let currentPages = Dictionary(current.pages.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        for r in target.pages {
            let old = currentPages[r.date]
            if let old, old.priorities == r.priorities, old.brainDump == r.brainDump, old.tasks == r.tasks,
               old.habits == r.habits { continue }
            if let model = fetchPage(r.date) {
                model.priorities = r.priorities
                model.brainDump = r.brainDump
                model.tasks = r.tasks
                model.habits = r.habits
                model.updatedAt = r.updatedAt
            } else {
                context.insert(DailyPage(record: r))
            }
            editors[r.date]?.load(priorities: r.priorities, brainDump: r.brainDump, tasks: r.tasks)
        }

        // Weekly pages.
        let wantedWeeks = Dictionary(target.weeks.map { ($0.weekStart, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.weeks where wantedWeeks[old.weekStart] == nil {
            if let model = fetchWeek(old.weekStart) { context.delete(model) }
            weekEditors[old.weekStart]?.load(intentions: [], brainDump: "", tasks: [])
        }
        let currentWeeks = Dictionary(current.weeks.map { ($0.weekStart, $0) }, uniquingKeysWith: { a, _ in a })
        for r in target.weeks {
            if let old = currentWeeks[r.weekStart], old.intentions == r.intentions, old.brainDump == r.brainDump,
               old.tasks == r.tasks, old.carriedFrom == r.carriedFrom, old.review == r.review { continue }
            if let model = fetchWeek(r.weekStart) {
                model.intentions = r.intentions
                model.brainDump = r.brainDump
                model.tasks = r.tasks
                model.carriedFromKey = r.carriedFrom?.key
                model.review = r.review
                model.updatedAt = r.updatedAt
            } else {
                context.insert(WeeklyPage(record: r))
            }
            weekEditors[r.weekStart]?.load(intentions: r.intentions, brainDump: r.brainDump, tasks: r.tasks)
        }

        // Blocks, routines and folders: whole records, by id.
        let wantedBlocks = Dictionary(target.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.blocks {
            switch wantedBlocks[old.id] {
            case nil: if let model = fetchBlock(old.id) { context.delete(model) }
            case let r? where r != old: fetchBlock(old.id)?.apply(r)
            default: break
            }
        }
        let haveBlocks = Set(current.blocks.map(\.id))
        for r in target.blocks where !haveBlocks.contains(r.id) { context.insert(TimeBlock(record: r)) }

        let wantedRules = Dictionary(target.rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.rules {
            switch wantedRules[old.id] {
            case nil: if let model = fetchRule(old.id) { context.delete(model) }
            case let r? where r != old: fetchRule(old.id)?.apply(r)
            default: break
            }
        }
        let haveRules = Set(current.rules.map(\.id))
        for r in target.rules where !haveRules.contains(r.id) { context.insert(RecurrenceRule(record: r)) }

        let wantedFolders = Dictionary(target.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.folders {
            switch wantedFolders[old.id] {
            case nil: if let model = fetchFolder(old.id) { context.delete(model) }
            case let r? where r != old: fetchFolder(old.id)?.apply(r)
            default: break
            }
        }
        let haveFolders = Set(current.folders.map(\.id))
        for r in target.folders where !haveFolders.contains(r.id) { context.insert(ProjectFolder(record: r)) }

        let wantedHabits = Dictionary(target.habits.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.habits {
            switch wantedHabits[old.id] {
            case nil: if let model = fetchHabit(old.id) { context.delete(model) }
            case let r? where r != old: fetchHabit(old.id)?.apply(r)
            default: break
            }
        }
        let haveHabits = Set(current.habits.map(\.id))
        for r in target.habits where !haveHabits.contains(r.id) { context.insert(DailyHabit(record: r)) }

        // Overrides are one per occurrence (routine + day), whatever id each device gave its own.
        func occurrence(_ r: OverrideRecord) -> String { SyncKey.override(rule: r.ruleID, original: r.originalDate) }
        let wantedOverrides = Dictionary(target.overrides.map { (occurrence($0), $0) }, uniquingKeysWith: { a, _ in a })
        var haveOverrides: Set<String> = []
        for old in current.overrides {
            let key = occurrence(old)
            guard haveOverrides.insert(key).inserted, let r = wantedOverrides[key] else {
                // Gone everywhere, or a second override of the same occurrence.
                let id = old.id
                for model in fetch(FetchDescriptor<OccurrenceOverride>(predicate: #Predicate { $0.id == id })) { context.delete(model) }
                continue
            }
            if r != old, let model = fetchOverride(ruleID: old.ruleID, originalDate: old.originalDate) {
                model.apply(r)
                if model.id != r.id { model.id = r.id }
            }
        }
        for r in target.overrides where !haveOverrides.contains(occurrence(r)) { context.insert(OccurrenceOverride(record: r)) }

        // Projects: their text is edited live, so an open editor follows.
        let wantedProjects = Dictionary(target.projects.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for old in current.projects {
            guard let r = wantedProjects[old.id] else {
                if let model = fetchProject(old.id) { context.delete(model) }
                continue
            }
            if r.folderID == old.folderID, r.sortOrder == old.sortOrder, r.title == old.title, r.notes == old.notes,
               r.tasks == old.tasks, r.createdAt == old.createdAt { continue }
            guard let model = fetchProject(old.id) else { continue }
            model.folderID = r.folderID
            model.sortOrder = r.sortOrder
            model.title = r.title
            model.notes = r.notes
            model.tasks = r.tasks
            model.createdAt = r.createdAt
            model.updatedAt = r.updatedAt
            projectEditors[r.id]?.load(title: r.title, notes: r.notes, tasks: r.tasks)
        }
        let haveProjects = Set(current.projects.map(\.id))
        for r in target.projects where !haveProjects.contains(r.id) { context.insert(Project(record: r)) }

        pruneProjectEditors()
        commit()
        return true
    }

    // MARK: - Fetch helpers

    private func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) -> [T] {
        do { return try context.fetch(descriptor) } catch {
            saveState = .failed("Couldn't read data: \(error.localizedDescription)")
            return []
        }
    }

    private func count<T: PersistentModel>(_ type: T.Type) -> Int {
        (try? context.fetchCount(FetchDescriptor<T>())) ?? 0
    }

    private func fetchPage(_ date: LocalDate) -> DailyPage? {
        let key = date.key
        var d = FetchDescriptor<DailyPage>(predicate: #Predicate { $0.dateKey == key })
        d.fetchLimit = 1
        return fetch(d).first
    }

    private func fetchWeek(_ weekStart: LocalDate) -> WeeklyPage? {
        let key = weekStart.key
        var d = FetchDescriptor<WeeklyPage>(predicate: #Predicate { $0.weekStartKey == key })
        d.fetchLimit = 1
        return fetch(d).first
    }

    private func fetchBlock(_ id: UUID) -> TimeBlock? {
        var d = FetchDescriptor<TimeBlock>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return fetch(d).first
    }

    private func fetchRule(_ id: UUID) -> RecurrenceRule? {
        var d = FetchDescriptor<RecurrenceRule>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return fetch(d).first
    }

    private func fetchOverride(ruleID: UUID, originalDate: LocalDate) -> OccurrenceOverride? {
        let key = originalDate.key
        var d = FetchDescriptor<OccurrenceOverride>(predicate: #Predicate { $0.ruleID == ruleID && $0.originalDateKey == key })
        d.fetchLimit = 1
        return fetch(d).first
    }

    private func overrides(forRules ids: [UUID]) -> [OccurrenceOverride] {
        guard !ids.isEmpty else { return [] }
        return fetch(FetchDescriptor<OccurrenceOverride>(predicate: #Predicate { ids.contains($0.ruleID) }))
    }

    private func fetchFolder(_ id: UUID) -> ProjectFolder? {
        var d = FetchDescriptor<ProjectFolder>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return fetch(d).first
    }

    private func fetchProject(_ id: UUID) -> Project? {
        var d = FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return fetch(d).first
    }
}

/// View-facing editing object for one project: its title, notes and task list write through
/// to the store synchronously (disk save debounced), like a notebook page. Where the project
/// sits (folder, order) is changed through store transactions instead, so it can be undone.
@MainActor
@Observable
final class ProjectEditor: Identifiable {
    let id: UUID
    let createdAt: Date
    var title: String {
        didSet { store?.setProjectTitle(title, for: id) }
    }
    var notes: String {
        didSet { store?.setProjectNotes(notes, for: id) }
    }
    var tasks: [TaskItem] {
        didSet { store?.setProjectTasks(tasks, for: id) }
    }
    @ObservationIgnored private weak var store: PlannerStore?

    init(record: ProjectRecord, store: PlannerStore?) {
        self.id = record.id
        self.createdAt = record.createdAt
        self.title = record.title
        self.notes = record.notes
        self.tasks = record.tasks
        self.store = store
    }

    /// Shows what another device wrote, without writing it back to the store.
    func load(title: String, notes: String, tasks: [TaskItem]) {
        let owner = store
        store = nil
        defer { store = owner }
        if self.title != title { self.title = title }
        if self.notes != notes { self.notes = notes }
        if self.tasks.trimmedForStorage != tasks { self.tasks = tasks }
    }

    var isUntitled: Bool { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var displayTitle: String { isUntitled ? "Untitled project" : title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var openTaskCount: Int { tasks.filter { !$0.isDone && !$0.isBlankText }.count }
}

/// View-facing editing object for one day's notebook. Writes through to the store
/// synchronously; the store debounces the disk write.
@MainActor
@Observable
final class DayPageEditor {
    let date: LocalDate
    private(set) var priorities: [String]
    var brainDump: String {
        didSet { store?.setBrainDump(brainDump, for: date) }
    }
    /// The brain dump's task list. Edited through the array helpers on `[TaskItem]`.
    var tasks: [TaskItem] {
        didSet { store?.setTasks(tasks, for: date) }
    }
    @ObservationIgnored private weak var store: PlannerStore?

    static let minimumRows = 3

    init(date: LocalDate, priorities: [String], brainDump: String, tasks: [TaskItem] = [], store: PlannerStore?) {
        self.date = date
        self.priorities = Self.padded(priorities)
        self.brainDump = brainDump
        self.tasks = tasks
        self.store = store
    }

    var isBlank: Bool {
        brainDump.isEmpty && tasks.trimmedForStorage.isEmpty
            && priorities.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Shows what another device wrote, without writing it back to the store. Only the
    /// parts that differ are touched, so typing elsewhere on the page is not disturbed.
    func load(priorities: [String], brainDump: String, tasks: [TaskItem]) {
        let owner = store
        store = nil
        defer { store = owner }
        if Self.trimmed(self.priorities) != priorities { self.priorities = Self.padded(priorities) }
        if self.brainDump != brainDump { self.brainDump = brainDump }
        if self.tasks.trimmedForStorage != tasks { self.tasks = tasks }
    }

    func setPriority(_ text: String, at index: Int) {
        guard priorities.indices.contains(index), priorities[index] != text else { return }
        priorities[index] = text
        persistPriorities()
    }

    /// Adds a row after `index` and returns the new row's index.
    @discardableResult
    func insertPriority(after index: Int) -> Int {
        let at = min(index + 1, priorities.count)
        priorities.insert("", at: at)
        persistPriorities()
        return at
    }

    /// Removes an empty row (never below the minimum). Returns true if removed.
    @discardableResult
    func removePriorityIfEmpty(at index: Int) -> Bool {
        guard priorities.count > Self.minimumRows, priorities.indices.contains(index),
              priorities[index].isEmpty else { return false }
        priorities.remove(at: index)
        persistPriorities()
        return true
    }

    private func persistPriorities() {
        store?.setPriorities(Self.trimmed(priorities), for: date)
    }

    static func padded(_ rows: [String]) -> [String] {
        var r = rows
        while r.count < minimumRows { r.append("") }
        return r
    }

    /// Stored form: trailing empty rows dropped (the UI always pads back to the minimum).
    static func trimmed(_ rows: [String]) -> [String] {
        var r = rows
        while let last = r.last, last.isEmpty { r.removeLast() }
        return r
    }
}

@MainActor
@Observable
final class WeekPageEditor {
    let weekStart: LocalDate
    private(set) var intentions: [String]
    var brainDump: String {
        didSet { store?.setWeekBrainDump(brainDump, for: weekStart) }
    }
    var tasks: [TaskItem] {
        didSet { store?.setWeekTasks(tasks, for: weekStart) }
    }
    @ObservationIgnored private weak var store: PlannerStore?
    static let rows = 3

    init(weekStart: LocalDate, intentions: [String], brainDump: String = "", tasks: [TaskItem] = [], store: PlannerStore?) {
        self.weekStart = weekStart
        var r = intentions
        while r.count < Self.rows { r.append("") }
        self.intentions = Array(r.prefix(Self.rows))
        self.brainDump = brainDump
        self.tasks = tasks
        self.store = store
    }

    func setIntention(_ text: String, at index: Int) {
        guard intentions.indices.contains(index), intentions[index] != text else { return }
        intentions[index] = text
        store?.setIntentions(DayPageEditor.trimmed(intentions), for: weekStart)
    }

    /// Shows what another device wrote, without writing it back to the store.
    func load(intentions: [String], brainDump: String, tasks: [TaskItem]) {
        let owner = store
        store = nil
        defer { store = owner }
        if DayPageEditor.trimmed(self.intentions) != intentions {
            var rows = intentions
            while rows.count < Self.rows { rows.append("") }
            self.intentions = Array(rows.prefix(Self.rows))
        }
        if self.brainDump != brainDump { self.brainDump = brainDump }
        if self.tasks.trimmedForStorage != tasks { self.tasks = tasks }
    }
}
