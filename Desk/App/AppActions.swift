import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Commands shared by menus, shortcuts and views. Owns the file dialogs and the
/// "ask which scope" step for recurring occurrences.
@MainActor
final class AppActions {
    let store: PlannerStore
    let appState: AppState
    let settings: AppSettings
    weak var window: NSWindow?

    init(store: PlannerStore, appState: AppState, settings: AppSettings) {
        self.store = store
        self.appState = appState
        self.settings = settings
    }

    // MARK: Blocks

    var lastCategory: BlockCategory {
        get { BlockCategory(rawValue: UserDefaults.standard.string(forKey: "lastCategory") ?? "") ?? .work }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lastCategory") }
    }

    /// "A" / ⌘N: adds a one-hour block at a sensible slot and opens its editor.
    func addBlock() {
        addBlock(at: appState.defaultNewBlockSlot())
    }

    func addBlock(on date: LocalDate) {
        addBlock(at: appState.newBlockSlot(on: date))
    }

    private func addBlock(at slot: (date: LocalDate, start: Int)) {
        createBlock(date: slot.date, start: slot.start, end: min(slot.start + 60, TimeRules.dayMinutes))
    }

    func createBlock(date: LocalDate, start: Int, end: Int) {
        let draft = BlockDraft(title: "", date: date, startMinutes: start, endMinutes: end, category: lastCategory)
        if let occ = store.createBlock(draft) {
            appState.edit(occ, isNew: true)
        }
    }

    func move(_ occ: EventOccurrence, toDate date: LocalDate, startMinutes: Int) {
        guard occ.date != date || occ.startMinutes != startMinutes else { return }
        withScope(for: occ, verb: "Move") { [store] scope in
            store.move(occ, toDate: date, startMinutes: startMinutes, scope: scope)
        }
    }

    func resize(_ occ: EventOccurrence, endMinutes: Int) {
        guard occ.endMinutes != endMinutes else { return }
        withScope(for: occ, verb: "Resize") { [store] scope in
            store.resize(occ, endMinutes: endMinutes, scope: scope)
        }
    }

    func delete(_ occ: EventOccurrence) {
        if occ.isRecurring {
            appState.scopePrompt = ScopePrompt(
                title: "Remove “\(occ.displayTitle)”",
                message: "Skip just this occurrence, or delete the whole routine?",
                apply: { [weak self] scope in
                    guard let self else { return }
                    switch scope {
                    case .thisOccurrence: self.store.delete(occ, scope: .thisOccurrence)
                    case .entireSeries: self.appState.seriesDeletion = occ
                    }
                })
        } else {
            store.delete(occ, scope: .thisOccurrence)
        }
        if appState.editingOccurrenceID == occ.id { appState.editingOccurrenceID = nil }
    }

    func deleteSeriesConfirmed(_ occ: EventOccurrence) {
        store.delete(occ, scope: .entireSeries)
        if appState.editingOccurrenceID == occ.id { appState.editingOccurrenceID = nil }
    }

    func duplicate(_ occ: EventOccurrence) {
        if let copy = store.duplicate(occ) {
            appState.selectedOccurrenceID = copy.id
        }
    }

    private func withScope(for occ: EventOccurrence, verb: String, _ apply: @escaping @MainActor (EditScope) -> Void) {
        if occ.isRecurring {
            appState.scopePrompt = ScopePrompt(
                title: "\(verb) “\(occ.displayTitle)”",
                message: "Change only this occurrence, or every week of the routine?",
                apply: apply)
        } else {
            apply(.thisOccurrence)
        }
    }

    // MARK: Projects

    /// ⇧⌘N: a new project, shown with its title ready to type. From the Projects view it
    /// lands beside the project being looked at (same folder); elsewhere at the top level.
    func newProject(in folderID: UUID? = nil) {
        let folder = folderID ?? (appState.viewMode == .projects
            ? appState.selectedProjectID.flatMap { store.projectRecord($0)?.folderID } : nil)
        guard let project = store.createProject(in: folder) else { return }
        appState.showProjects(selecting: project.id)
        appState.pendingTitleFocusProjectID = project.id
    }

    /// ⌥⌘N: a new folder, its name ready to type in the sidebar.
    func newFolder() {
        guard let folder = store.createFolder(named: "New Folder") else { return }
        appState.showProjects()
        appState.renamingFolderID = folder.id
    }

    func deleteProject(_ id: UUID) {
        store.deleteProject(id)
        if appState.selectedProjectID == id { appState.selectedProjectID = nil }
    }

    // MARK: Clipboard

    /// The block the keyboard shortcuts act on: the selected one on the page being viewed.
    var selectedOccurrence: EventOccurrence? {
        guard let id = appState.selectedOccurrenceID else { return nil }
        return store.occurrence(withID: id, in: appState.visibleRange)
    }

    /// ⌘C: copies the selected block (text fields keep their own copy). A routine's
    /// occurrence is copied as a one-off block.
    func copy() {
        if textOwnsTheKeyboard { NSApp.sendAction(Selector(("copy:")), to: nil, from: nil); return }
        if let occ = selectedOccurrence { copy(occ) }
    }

    func copy(_ occ: EventOccurrence) {
        appState.copiedBlock = BlockDraft(from: occ)
        appState.selectedOccurrenceID = occ.id
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("\(occ.displayTitle) · \(TimeFormat.range(occ.startMinutes, occ.endMinutes))", forType: .string)
    }

    /// ⌘X: copy, then remove (a routine asks for the scope, as Delete does).
    func cut() {
        if textOwnsTheKeyboard { NSApp.sendAction(Selector(("cut:")), to: nil, from: nil); return }
        guard let occ = selectedOccurrence else { return }
        copy(occ)
        delete(occ)
    }

    /// ⌘V: pastes the copied block at its own time on the day being looked at (the
    /// highlighted day in Month view) — in Week view, the same weekday of the week on screen. Pasting onto a day that already has that
    /// exact block puts the copy right after it instead of on top of it.
    func paste() {
        if textOwnsTheKeyboard { NSApp.sendAction(Selector(("paste:")), to: nil, from: nil); return }
        pasteCopiedBlock()
    }

    func pasteCopiedBlock() {
        guard let copied = appState.copiedBlock else { return }
        var draft = copied
        draft.date = pasteDate(for: copied)
        let duration = draft.durationMinutes
        let same = store.occurrences(on: draft.date).filter { $0.title == draft.title && $0.durationMinutes == duration }
        var start = draft.startMinutes
        while same.contains(where: { $0.startMinutes == start }) && start + duration * 2 <= TimeRules.dayMinutes {
            start += duration
        }
        draft.startMinutes = start
        draft.endMinutes = start + duration
        if appState.viewMode == .projects || appState.viewMode == .board { appState.showDay(draft.date) }
        if let occ = store.createBlock(draft, undoName: "Paste Block") {
            appState.selectedOccurrenceID = occ.id
        }
    }

    private func pasteDate(for draft: BlockDraft) -> LocalDate {
        guard appState.viewMode == .week else { return appState.selectedDate }
        let weekday = appState.calendar.weekday(of: draft.date)
        return appState.weekDays.first { appState.calendar.weekday(of: $0) == weekday } ?? appState.selectedDate
    }

    /// ⌘A: only meaningful while typing.
    func selectAll() {
        if textOwnsTheKeyboard { NSApp.sendAction(Selector(("selectAll:")), to: nil, from: nil) }
    }

    /// Whether a text control should get the Edit-menu command: any text view or field in the
    /// planner window, and everything in other windows (Settings, popovers, sheets), where
    /// the planner's blocks are not what the user is looking at.
    private var textOwnsTheKeyboard: Bool {
        guard let key = NSApp.keyWindow else { return true }
        if let window, key !== window { return true }
        return ShortcutMonitor.isEditingText(in: key)
    }

    // MARK: Undo

    /// ⌘Z: text controls undo their own typing; otherwise the planner's block history.
    func undo() {
        if textOwnsTheKeyboard {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        } else {
            store.undoManager.undo()
        }
    }

    func redo() {
        if textOwnsTheKeyboard {
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        } else {
            store.undoManager.redo()
        }
    }

    // MARK: Backup

    func exportBackup() {
        store.flush()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Desk Backup \(appState.today.isoString).json"
        panel.title = "Export Backup"
        panel.message = "Everything in Desk — notes, blocks, routines and projects — as one JSON file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try store.exportBackup()
            try data.write(to: url, options: .atomic)
        } catch {
            appState.alert = .init(title: "Couldn't export", message: error.localizedDescription)
        }
    }

    func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = "Import Backup"
        panel.message = "Choose a Desk backup. You'll be asked to confirm before anything is replaced."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let doc = try PlannerStore.decodeBackup(data)
            appState.pendingImport = doc
        } catch {
            appState.alert = .init(title: "Couldn't read backup", message: error.localizedDescription)
        }
    }

    func importConfirmed(_ doc: BackupDocument) {
        do {
            try store.importBackup(doc)
            appState.dismissOverlays()
        } catch {
            appState.alert = .init(title: "Import failed", message: error.localizedDescription)
        }
    }

    func loadDemoData() {
        let doc = SeedData.document(weekContaining: appState.today, calendar: store.calendar)
        store.insert(doc)
        store.afterBulkChange()
    }

    func removeDemoData() {
        let removed = store.removeDemoData(weekContaining: appState.today)
        appState.alert = .init(
            title: removed == 0 ? "No demo data found" : "Demo data removed",
            message: removed == 0
                ? "Nothing matching the sample week is in your planner."
                : "Removed \(removed) sample item\(removed == 1 ? "" : "s"). Your own notes and blocks were left as they were.")
    }

    func revealDataFolder() {
        if let url = try? DeskSchema.storeURL() {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
