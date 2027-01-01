import AppKit
import SwiftUI

#if DEBUG
/// Development-only remote control used by `scripts/desk-debug` for screenshots and
/// scripted smoke tests. Compiled out of release builds.
@MainActor
enum DebugHooks {
    static let name = Notification.Name("com.desk.planner.debug")

    /// Only instances started for scripting listen, so an app run from Xcode against the
    /// real store never reacts to a stray command.
    static var isEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["DESK_SCRATCH_STORE"] != nil || env["DESK_DEBUG_HOOKS"] == "1"
    }

    static func install(model: AppModel) {
        guard isEnabled else { return }
        DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { note in
            let info = note.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated { handle(info, model: model) }
        }
    }

    private static func handle(_ info: [String: String], model: AppModel) {
        let state = model.appState
        switch info["cmd"] {
        case "screenshot":
            if let path = info["path"] { capture(to: path) }
        case "action":
            switch info["name"] {
            case "today": state.goToToday()
            case "tomorrow": state.goToTomorrow()
            case "prev": state.goPrevious()
            case "next": state.goNext()
            case "day": state.show(.day)
            case "week": state.show(.week)
            case "month": state.show(.month)
            case "board": state.show(.board)
            case "projects": state.show(.projects)
            case "inbox": state.show(.inbox)
            case "syncMail": model.mail.syncAllSoon()
            case "openMessage":
                // Opens the n-th listed message (1-based; the first by default).
                let index = max(0, (info["value"].flatMap(Int.init) ?? 1) - 1)
                if model.mail.messages.indices.contains(index) { state.showInbox(selecting: model.mail.messages[index].key) }
            case "fileMessage":
                // Files the open message into the project named by the value (created when missing).
                if let key = state.selectedMessageKey {
                    let title = info["value"] ?? "Inbox filing"
                    let existing = model.store.projectRecords(in: nil).first { $0.title == title }
                    if let project = existing ?? model.store.createProject(title: title) {
                        Task { await model.mail.file(key, into: project.id, titled: project.displayTitle) }
                    }
                }
            case "previewAccounts":
                // Hosts the Accounts settings pane in a plain window for screenshots.
                let host = NSHostingController(rootView: AccountsSettingsView()
                    .environment(model.mail).environment(state).frame(width: 520, height: 600))
                let w = NSWindow(contentViewController: host)
                w.title = "Accounts preview"
                w.makeKeyAndOrderFront(nil)
            case "newProject": model.actions.newProject()
            case "newFolder": model.actions.newFolder()
            case "deleteProject": if let id = state.selectedProjectID { model.actions.deleteProject(id) }
            case "addBlock": model.actions.addBlock()
            case "demo": model.actions.loadDemoData()
            case "removeDemo": model.actions.removeDemoData()
            case "toggleAppearance": model.settings.toggleAppearance()
            case "toggleShade": model.settings.shadeElapsed.toggle()
            case "partner":
                model.sharing.reload()
                state.showPartner(state.viewingPartnerID == nil ? model.sharing.partners.first?.id : nil)
            case "publish": model.sharing.publishNow()
            case "reloadShare": model.sharing.reload()
            case "syncDevices": model.sync.syncBlocking()
            case "help": state.showShortcutHelp = true
            case "closeReview": state.showWeeklyReview = false
            case "review":
                // review [1|2|3|check]: opens the weekly review on that step; "check" runs the AI check.
                let value = info["value"] ?? ""
                state.openWeeklyReview(step: value == "check" ? 2 : max(0, (Int(value) ?? 1) - 1), autoCheck: value == "check")
            case "escape": state.escape()
            case "focusBrain": state.requestFocus(.brainDump)
            case "findTasks": state.findTasksInBrainDump()
            case "focusPriority": state.requestFocus(.firstPriority)
            case "undo": model.actions.undo()
            case "redo": model.actions.redo()
            // Straight to the block paths: the scripted instance is rarely the key window, so the
            // menu versions would hand the command to a text control instead.
            case "copy":
                DebugTrace.log("copy: selectedID=\(state.selectedOccurrenceID ?? "nil") found=\(model.actions.selectedOccurrence?.title ?? "nil")")
                if let occ = model.actions.selectedOccurrence { model.actions.copy(occ) }
            case "paste":
                DebugTrace.log("paste: copied=\(state.copiedBlock?.title ?? "nil") onto \(state.selectedDate.isoString)")
                model.actions.pasteCopiedBlock()
            case "select":
                // Selects the first block on the selected date (for copy / paste scripting).
                state.selectedOccurrenceID = model.store.occurrences(on: state.selectedDate).first?.id
            case "flush": model.store.flush()
            case "carryWeek": model.store.carryOverWeek(into: state.calendar.startOfWeek(containing: state.selectedDate))
            case "settings":
                state.openSettings(tab: info["value"])
                DebugTrace.log("settings requested windows=\(NSApp.windows.map { "\($0.title):\($0.isVisible):\(Int($0.frame.width))" })")
            case "previewCalendars":
                // Hosts the Calendars settings pane in a plain window for screenshots.
                let host = NSHostingController(rootView: CalendarSettingsView()
                    .environment(model.calendarService).environment(state).frame(width: 520, height: 480))
                let w = NSWindow(contentViewController: host)
                w.title = "Calendars preview"
                w.makeKeyAndOrderFront(nil)
            case "meetings": state.showMeetings()
            case "memory":
                if let subject = info["value"] { model.memory.subject = subject }
                state.show(.memory)
            case "chat": state.show(.chat)
            case "seedMemory": model.memory.addSamples()
            case "draft": model.chat.usesMemory = true; model.chat.draft = info["value"] ?? "What should I cook for dinner tonight?"
            case "recap": state.show(.recap)
            case "seedRecap": model.screen.debugSeed(.sample(on: state.today, calendar: state.calendar))
            case "nudges": state.show(.nudges)
            case "seedNudges": model.nudges.debugSeedSamples()
            case "previewScreenSettings":
                let host = NSHostingController(rootView: ScreenSettingsView()
                    .environment(model.screen).environment(model.chat).frame(width: 520, height: 1100))
                let w = NSWindow(contentViewController: host)
                w.title = "Screen preview"
                w.makeKeyAndOrderFront(nil)
            case "toggleSidebar": AppSidebar.toggle()
            case "seedMeeting":
                let start = Date().addingTimeInterval(-3600)
                model.store.addMeeting(title: "Weekly sync with Émilie", eventIdentifier: nil, startedAt: start, endedAt: start.addingTimeInterval(1860),
                                       transcript: TranscriptFormatter.text([
                                           TranscriptSegment(speaker: .me, start: 2, end: 6, text: "Okay, let's go through the launch checklist."),
                                           TranscriptSegment(speaker: .them, start: 7, end: 14, text: "The landing page is ready, but the pricing table still needs your sign-off."),
                                           TranscriptSegment(speaker: .me, start: 15, end: 19, text: "I'll review it this afternoon and send notes by four."),
                                           TranscriptSegment(speaker: .them, start: 95, end: 101, text: "Perfect. Then we can schedule the announcement for Thursday."),
                                       ]))
            case "findActions":
                // The newest meeting's action items, read from a written answer (no model).
                if let m = model.store.meetingRecords().first {
                    let due = model.store.calendar.adding(days: 1, to: m.date).isoString
                    state.showMeetings(selecting: m.id)
                    model.voice.findActionItems(in: m, provider: ScriptedProvider(replies: [ScriptedProvider.say(info["value"] ?? """
                        {"action_items": [{"text": "Review the pricing table and send notes", "owner": "me", "due": "\(due)"},
                        {"text": "Approve the launch checklist", "owner": "me"},
                        {"text": "Schedule the announcement for Thursday", "owner": "Émilie"}]}
                        """)]))
                }
            case "openTask":
                // Opens the to-do with these words, over the current page.
                let lists = model.store.boardLists(today: state.today)
                if let text = info["value"], let list = lists.first(where: { $0.tasks.contains { $0.text == text } }),
                   let task = list.tasks.first(where: { $0.text == text }) { state.showTask(task.id, in: list.source) }
            case "previewDictation": model.voice.debugPreviewDictation(info["value"] ?? "Can you draft a reply to Marc saying the proposal works for us")
            case "previewVoiceSettings":
                let host = NSHostingController(rootView: VoiceSettingsView()
                    .environment(model.settings).environment(model.voice).frame(width: 520, height: 520))
                let w = NSWindow(contentViewController: host)
                w.title = "Voice preview"
                w.makeKeyAndOrderFront(nil)
            case "quit": NSApp.terminate(nil)
            default: break
            }
        case "date":
            if let s = info["value"], let d = LocalDate(isoString: s) { state.select(d) }
        case "resize":
            if let w = info["w"].flatMap(Double.init), let h = info["h"].flatMap(Double.init),
               let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) ?? NSApp.mainWindow {
                var f = window.frame
                f.origin.y += f.height - h
                f.size = NSSize(width: w, height: h)
                window.setFrame(f, display: true, animate: false)
            }
        case "block":
            // Creates a single block on the selected date: block <title> <startMinutes> <endMinutes>.
            if let title = info["value"], let s = info["start"].flatMap(Int.init), let e = info["end"].flatMap(Int.init) {
                _ = model.store.createBlock(BlockDraft(title: title, date: state.selectedDate, startMinutes: s, endMinutes: e, category: .personal))
            }
        case "task":
            // Adds a task to the selected day's (or, with scope=week, the week's) brain dump:
            // task <text> [done] [week].
            if let text = info["value"] {
                let done = info["done"] == "1"
                if info["scope"] == "week" {
                    let editor = model.store.weekEditor(for: state.calendar.startOfWeek(containing: state.selectedDate))
                    let t = editor.tasks.addTask(text)
                    if done { editor.tasks.toggle(id: t.id, on: state.selectedDate) }
                } else {
                    let editor = model.store.editor(for: state.selectedDate)
                    let t = editor.tasks.addTask(text)
                    if done { editor.tasks.toggle(id: t.id, on: state.selectedDate) }
                }
            }
        case "habit":
            // Adds to the "Every day" list and, with done, ticks it off on the selected day:
            // habit <text> [done].
            if let text = info["value"], let h = model.store.addHabit(text), info["done"] == "1" {
                model.store.toggleHabit(h.id, on: state.selectedDate)
            }
        case "folder":
            // Creates a folder: folder <name>.
            if let name = info["value"] { model.store.createFolder(named: name) }
        case "project":
            // Creates and selects a project, optionally inside the folder with that name
            // (created when missing): project <title> [folder] [notes=<text>] [task=<text>].
            if let title = info["value"] {
                var folderID: UUID?
                if let folderName = info["folder"] {
                    folderID = model.store.folderRecords().first { $0.name == folderName }?.id
                        ?? model.store.createFolder(named: folderName)?.id
                }
                if let p = model.store.createProject(title: title, in: folderID), let editor = model.store.projectEditor(for: p.id) {
                    if let notes = info["notes"] { editor.notes = notes }
                    if let task = info["task"] { editor.tasks.addTask(task) }
                    state.showProjects(selecting: p.id)
                }
            }
        case "edit":
            // Open the editor for the first occurrence on the selected date.
            if let occ = model.store.occurrences(on: state.selectedDate).first { state.edit(occ) }
        case "type":
            // The scripted instance is rarely the active app, so its window may not be key.
            if let text = info["value"], let window = NSApp.keyWindow ?? mainWindow, let tv = window.firstResponder as? NSTextView {
                tv.insertText(text, replacementRange: tv.selectedRange())
            }
        case "click":
            // Note: posted events reach AppKit controls and SwiftUI buttons, but not SwiftUI
            // gestures (drag/tap on the grid). Those are covered by DeskUITests instead.
            if let x = info["x"].flatMap(Double.init), let y = info["y"].flatMap(Double.init) {
                synthesizeClick(at: CGPoint(x: x, y: y))
            }
        case "key":
            // Key window first, so popovers (e.g. task suggestions) get Return / Esc.
            if let chars = info["value"], let window = NSApp.keyWindow ?? mainWindow {
                let flags: NSEvent.ModifierFlags = info["cmd"] == "1" ? [.command] : []
                let code: UInt16 = chars == "esc" ? 53 : (chars == "return" ? 36 : (chars == "delete" ? 51 : 0))
                let text = chars == "esc" ? "\u{1B}" : (chars == "return" ? "\r" : (chars == "delete" ? "\u{7F}" : chars))
                if let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: text,
                                               charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(down, atStart: false)
                }
            }
        case "dump":
            // Writes the selected week's occurrences as text for assertions.
            if let path = info["path"] {
                let days = state.weekDays
                let lines = model.store.occurrences(in: days[0]...days[6]).map {
                    "\($0.date.isoString) \(TimeFormat.clock($0.startMinutes))-\(TimeFormat.clock($0.endMinutes)) \($0.displayTitle)\($0.isRecurring ? " [R]" : "")\($0.isException ? " [X]" : "")"
                }
                let page = model.store.pageRecord(for: state.selectedDate)
                let tasks = (page?.tasks ?? []).map { "\($0.isDone ? "[x]" : "[ ]") \($0.text)" }
                let text = (lines + ["---", "priorities: \(page?.priorities ?? [])", "brainDump: \(page?.brainDump.debugDescription ?? "nil")",
                                     "tasks: \(tasks)"]).joined(separator: "\n")
                try? text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        case "responder":
            // Writes the key window's first responder (and its superview chain) for focus debugging.
            if let path = info["path"] {
                let window = NSApp.keyWindow ?? mainWindow
                var lines: [String] = ["window: \(window.map { "\($0.title) key=\($0.isKeyWindow) \($0.frame)" } ?? "nil")"]
                var responder: NSResponder? = window?.firstResponder
                while let r = responder {
                    lines.append("\(type(of: r))\((r as? NSView).map { " frame=\($0.frame)" } ?? "")")
                    responder = r.nextResponder
                }
                try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            }
        case "appearance":
            if let v = info["value"], let a = Appearance(rawValue: v) { model.settings.appearance = a }
        default:
            break
        }
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 400 && !($0 is NSPanel) }
    }

    private static func synthesizeClick(at p: CGPoint) {
        guard let window = mainWindow, let content = window.contentView else { return }
        let loc = CGPoint(x: p.x, y: content.bounds.height - p.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    /// Renders every visible window of the app (main window, popovers, sheets) to PNG files.
    /// Adds a sheet where it sits on its window. The dimming is macOS's, so it's only close here.
    private static func draw(_ sheet: NSWindow, over window: NSWindow, into rep: NSBitmapImageRep) {
        guard let view = sheet.contentView, let shot = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        view.cacheDisplay(in: view.bounds, to: shot)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.black.withAlphaComponent(0.3).setFill()
        NSRect(origin: .zero, size: rep.size).fill(using: .sourceOver)
        let frame = sheet.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        NSBezierPath(roundedRect: frame, xRadius: 14, yRadius: 14).addClip()
        shot.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private static func capture(to path: String) {
        let base = (path as NSString).deletingPathExtension
        var index = 0
        for window in NSApp.windows where window.isVisible && window.contentView != nil {
            guard let view = window.contentView, view.bounds.width > 10 else { continue }
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let sheet = window.attachedSheet { draw(sheet, over: window, into: rep) }
            guard let data = rep.representation(using: .png, properties: [:]) else { continue }
            let file = index == 0 ? "\(base).png" : "\(base)-\(index).png"
            do { try data.write(to: URL(fileURLWithPath: file)) } catch { DebugTrace.log("capture failed \(error)") }
            index += 1
        }
    }
}
#endif

#if DEBUG
/// File-backed trace for development runs (unified logging from a sandboxed app is hard to read
/// from the terminal). Appends to <container>/tmp/desk-trace.log.
enum DebugTrace {
    nonisolated(unsafe) private static let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("desk-trace.log")
    static func log(_ message: @autoclosure () -> String) {
        let line = "\(Date().formatted(date: .omitted, time: .standard)) \(message())\n"
        if let data = line.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile(); handle.write(data); try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
#endif
