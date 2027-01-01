import SwiftUI

/// Native menu bar. Letter shortcuts (T, N, J/K…) live in `ShortcutMonitor`; the menus carry
/// command-key equivalents so every action is discoverable in the menu bar.
struct DeskCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Block") { model.actions.addBlock() }
                .keyboardShortcut("n", modifiers: .command)
            Button("New Project") { model.actions.newProject() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Folder") { model.actions.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { model.actions.undo() }
                .keyboardShortcut("z", modifiers: .command)
            Button("Redo") { model.actions.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        // Text controls keep the standard behaviour; with a block selected these act on it.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { model.actions.cut() }
                .keyboardShortcut("x", modifiers: .command)
            Button("Copy") { model.actions.copy() }
                .keyboardShortcut("c", modifiers: .command)
            Button("Paste") { model.actions.paste() }
                .keyboardShortcut("v", modifiers: .command)
            Divider()
            Button("Select All") { model.actions.selectAll() }
                .keyboardShortcut("a", modifiers: .command)
        }
        CommandGroup(replacing: .importExport) {
            Button("Export Backup…") { model.actions.exportBackup() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Import Backup…") { model.actions.importBackup() }
            Divider()
            Button("Load Demo Data…") { model.appState.confirmDemoData = true }
            Button("Remove Demo Data…") { model.appState.confirmRemoveDemoData = true }
        }
        CommandGroup(before: .toolbar) {
            Button(UserDefaults.standard.object(forKey: AppSidebar.visibleKey) as? Bool ?? true ? "Hide Sidebar" : "Show Sidebar") {
                AppSidebar.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
        }
        CommandGroup(after: .toolbar) {
            Button("Toggle Light / Dark") { model.settings.toggleAppearance() }
            Button(model.settings.shadeElapsed ? "Hide Pencil Over Past Hours" : "Pencil Over Past Hours") { model.settings.shadeElapsed.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Picker("Appearance", selection: Binding(get: { model.settings.appearance }, set: { model.settings.appearance = $0 })) {
                ForEach(Appearance.allCases) { Text($0.label).tag($0) }
            }
            Divider()
            Button(model.appState.viewingPartnerID == nil ? "Show Partner’s Desk" : "Show My Desk") { switchDesk() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Sharing Settings…") { model.appState.openSettings(tab: "sharing") }
        }
        CommandMenu("Go") {
            Button("Today") { model.appState.goToToday() }
                .keyboardShortcut("t", modifiers: .command)
            Button("Tomorrow") { model.appState.goToTomorrow() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("Previous") { model.appState.goPrevious() }
                .keyboardShortcut("[", modifiers: .command)
            Button("Next") { model.appState.goNext() }
                .keyboardShortcut("]", modifiers: .command)
            Divider()
            Button("Day") { model.appState.show(.day) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Week") { model.appState.show(.week) }
                .keyboardShortcut("2", modifiers: .command)
            Button("Month") { model.appState.show(.month) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Projects") { model.appState.show(.projects) }
                .keyboardShortcut("3", modifiers: .command)
            Button("Inbox") { model.appState.show(.inbox) }
                .keyboardShortcut("4", modifiers: .command)
            Button("Meetings") { model.appState.show(.meetings) }
                .keyboardShortcut("5", modifiers: .command)
            Button("Chat") { model.appState.show(.chat) }
                .keyboardShortcut("6", modifiers: .command)
            Button("To-dos") { model.appState.show(.board) }
                .keyboardShortcut("7", modifiers: .command)
            Button("Memory") { model.appState.show(.memory) }
                .keyboardShortcut("8", modifiers: .command)
            Button("Screen Recap") { model.appState.show(.recap) }
                .keyboardShortcut("9", modifiers: .command)
            Button("Suggestions") { model.appState.show(.nudges) }
                .keyboardShortcut("0", modifiers: .command)
        }
        CommandMenu("Mail") {
            Button("Check for New Mail") { model.mail.syncAllSoon() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!model.mail.hasAccounts)
            Button("Open in Gmail") {
                if let key = model.appState.selectedMessageKey, let message = model.mail.message(key) { model.mail.openInGmail(message) }
            }
            .disabled(model.appState.selectedMessageKey == nil)
            Divider()
            Button("Accounts…") { model.appState.openSettings(tab: "accounts") }
        }
        CommandMenu("Calendars") {
            Button("Choose Calendars…") { model.appState.openSettings(tab: "calendars") }
            Button("Refresh Calendars") { refreshCalendars() }
                .keyboardShortcut("r", modifiers: .command)
        }
        CommandMenu("Notebook") {
            Button("Weekly Review…") { model.appState.openWeeklyReview() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Focus Brain Dump") { model.appState.requestFocus(.brainDump) }
                .keyboardShortcut("b", modifiers: [.command, .option])
            Button("Focus First Priority") { model.appState.requestFocus(.firstPriority) }
                .keyboardShortcut("p", modifiers: [.command, .option])
            if TaskExtractor.isAvailable {
                Divider()
                Button("Find Tasks in Brain Dump") { model.appState.findTasksInBrainDump() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
            }
            if VoiceController.isSupported {
                Divider()
                // The dictation keys are system-wide, so they aren't attached here (they'd fire twice).
                Button(model.voice.isDictating ? "Send Dictation" : "Talk to Claude") { model.voice.toggleDictation() }
                    .disabled(model.voice.isRecordingMeeting)
                Button(model.voice.isRecordingMeeting ? "Stop Recording & Save" : "Record Meeting") {
                    model.voice.isRecordingMeeting ? model.voice.stopMeeting() : model.voice.planMeeting()
                }
                .keyboardShortcut("r", modifiers: [.command, .option, .shift])
                .disabled(model.voice.isDictating)
            }
            Button("Meeting Transcripts") { model.appState.showMeetings() }
        }
        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { model.appState.showShortcutHelp.toggle() }
                .keyboardShortcut("/", modifiers: .command)
        }
    }

    /// Cycles mine → each partner → mine; with nobody sharing yet it opens the Sharing settings.
    private func switchDesk() {
        let partners = model.sharing.partners
        guard !partners.isEmpty else { model.appState.openSettings(tab: "sharing"); return }
        let current = model.appState.viewingPartnerID
        if let current, let i = partners.firstIndex(where: { $0.id == current }), i + 1 < partners.count {
            model.appState.showPartner(partners[i + 1].id)
        } else if current == nil {
            model.appState.showPartner(partners[0].id)
        } else {
            model.appState.showPartner(nil)
        }
    }

    /// Refresh is only meaningful once Desk may read the calendar database. Before that,
    /// the menu item does the useful thing instead of silently doing nothing.
    private func refreshCalendars() {
        let service = model.calendarService
        switch service.access {
        case .authorized:
            service.refreshCalendars()
        case .notDetermined:
            Task { await service.requestAccess() }
        case .denied, .restricted, .writeOnly:
            model.appState.openSettings(tab: "calendars")
        }
    }
}
