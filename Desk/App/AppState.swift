import SwiftUI
import Observation

enum ViewMode: String, CaseIterable, Identifiable {
    case day, week, month, board, projects, inbox, meetings, memory, chat, recap, nudges
    var id: String { rawValue }
    var label: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .board: "To-dos"
        case .projects: "Projects"
        case .inbox: "Inbox"
        case .meetings: "Meetings"
        case .memory: "Memory"
        case .chat: "Chat"
        case .recap: "Screen recap"
        case .nudges: "Suggestions"
        }
    }
    var symbol: String {
        switch self {
        case .day: "sun.max"
        case .week: "calendar"
        case .month: "square.grid.3x3"
        case .board: "checklist"
        case .projects: "folder"
        case .inbox: "tray"
        case .meetings: "waveform"
        case .memory: "brain"
        case .chat: "bubble.left.and.bubble.right"
        case .recap: "chart.bar.xaxis"
        case .nudges: "lightbulb"
        }
    }
    /// Planner pages tied to a date, which a partner's desk has too.
    var isDated: Bool { stepName != nil && self != .recap }
    /// What previous / next moves by, on a page that moves through time.
    var stepName: String? {
        switch self {
        case .day, .recap: "day"
        case .week: "week"
        case .month: "month"
        case .board, .projects, .inbox, .meetings, .memory, .chat, .nudges: nil
        }
    }
}

enum FocusTarget: Equatable {
    case brainDump
    case firstPriority
}

/// A deferred edit on a recurring occurrence that first needs the user to choose a scope.
struct ScopePrompt: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let apply: @MainActor (EditScope) -> Void
}

/// Navigation, selection and transient UI state. Not persisted (except the last view mode
/// for the session, which the spec asks to remember only while running).
@MainActor
@Observable
final class AppState {
    var viewMode: ViewMode = .day
    var selectedDate: LocalDate
    private(set) var today: LocalDate
    var calendar: DeskCalendar

    /// Occurrence whose editor popover is open, and whether it was just created.
    var editingOccurrenceID: String?
    var editingIsNew = false
    var selectedOccurrenceID: String?

    /// A partner's shared desk being viewed instead of mine (`nil` = mine).
    var viewingPartnerID: String?

    /// The last block copied with ⌘C, pasted with ⌘V onto the day being looked at.
    var copiedBlock: BlockDraft?

    /// The project open in the Projects view (the first one when nil).
    var selectedProjectID: UUID?
    /// A just-created project whose title should take the keyboard once its page shows.
    var pendingTitleFocusProjectID: UUID?
    /// The folder whose name is being edited inline in the sidebar.
    var renamingFolderID: UUID?

    func showProjects(selecting id: UUID? = nil) {
        if let id { selectedProjectID = id }
        show(.projects)
    }

    /// The message open in the Inbox reader (nothing is opened automatically: opening marks read).
    var selectedMessageKey: MessageKey?
    /// J / K in the Inbox: the list moves its selection by `delta` whenever `token` changes.
    private(set) var inboxStep: (delta: Int, token: Int) = (0, 0)

    func showInbox(selecting key: MessageKey? = nil) {
        if let key { selectedMessageKey = key }
        show(.inbox)
    }

    /// The to-do open in the pop-up, and the list it lives on. Following a link out of it, or
    /// going to another page, closes it.
    var openTask: OpenTask?

    struct OpenTask: Identifiable, Equatable {
        let id: UUID
        var source: TaskSource
    }

    /// Opens a to-do over whatever page is showing.
    func showTask(_ id: UUID, in source: TaskSource) { openTask = OpenTask(id: id, source: source) }

    func showPartner(_ id: String?) {
        guard id != viewingPartnerID else { return }
        viewingPartnerID = id
        dismissOverlays()
    }

    /// The transcript open on the Meetings page (the newest when nil).
    var selectedMeetingID: UUID?

    func showMeetings(selecting id: UUID? = nil) {
        if let id { selectedMeetingID = id }
        show(.meetings)
    }

    var scopePrompt: ScopePrompt?
    var seriesDeletion: EventOccurrence?
    var showShortcutHelp = false
    /// The weekly review sheet. `reviewStartStep` / `reviewAutoCheck` let scripted runs open it
    /// on a later step and start the check at once.
    var showWeeklyReview = false
    var reviewStartStep = 0
    var reviewAutoCheck = false

    func openWeeklyReview(step: Int = 0, autoCheck: Bool = false) {
        reviewStartStep = step
        reviewAutoCheck = autoCheck
        showWeeklyReview = true
    }
    /// Which Settings tab to show when the window opens ("general" or "calendars").
    var settingsTab = "general"
    /// Bumped to ask the root view to open the Settings window (SwiftUI's `openSettings`
    /// action is only reachable from a view's environment).
    private(set) var settingsRequest = 0

    func openSettings(tab: String? = nil) {
        if let tab { settingsTab = tab }
        settingsRequest &+= 1
    }
    var alert: AlertContent?
    var pendingImport: BackupDocument?
    var confirmDemoData = false
    var confirmRemoveDemoData = false

    /// Set by Notebook ▸ Find Tasks in Brain Dump; the day brain dump's sparkle button opens
    /// its popover and clears it (also when it only appears after a switch to the day view).
    var pendingTaskSuggestions = false

    func findTasksInBrainDump() {
        showPartner(nil)
        show(.day)
        pendingTaskSuggestions = true
    }

    /// Incremented to request focus; the target says where.
    private(set) var focusRequest: (target: FocusTarget, token: Int) = (.brainDump, 0)

    struct AlertContent: Identifiable {
        let id = UUID()
        var title: String
        var message: String
    }

    init(calendar: DeskCalendar = DeskCalendar(), now: Date = Date()) {
        self.calendar = calendar
        self.today = calendar.today(now: now)
        self.selectedDate = calendar.today(now: now)
    }

    // MARK: Navigation

    var isViewingToday: Bool { selectedDate == today }

    var weekDays: [LocalDate] { calendar.weekDays(containing: selectedDate) }

    /// Whole weeks covering the month of the selected date.
    var monthWeeks: [[LocalDate]] { calendar.monthGrid(containing: selectedDate) }

    /// The days whose blocks the page on screen can show and select.
    var visibleRange: ClosedRange<LocalDate> {
        if viewMode == .month {
            let weeks = monthWeeks
            return weeks[0][0]...weeks[weeks.count - 1][6]
        }
        let days = weekDays
        return days[0]...days[6]
    }

    func goToToday() { select(today) }
    func goToTomorrow() { select(calendar.adding(days: 1, to: today)) }

    func goPrevious() {
        if viewMode == .inbox { inboxStep = (-1, inboxStep.token + 1); return }
        step(-1)
    }

    func goNext() {
        if viewMode == .inbox { inboxStep = (1, inboxStep.token + 1); return }
        step(1)
    }

    private func step(_ n: Int) {
        switch viewMode {
        case .day, .recap: select(calendar.adding(days: n, to: selectedDate))
        case .week: select(calendar.adding(weeks: n, to: selectedDate))
        case .month: select(calendar.adding(months: n, to: selectedDate))
        case .board, .projects, .inbox, .meetings, .memory, .chat, .nudges: break
        }
    }

    func select(_ date: LocalDate) {
        guard date != selectedDate else { return }
        selectedDate = date
        dismissOverlays()
    }

    func show(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        viewMode = mode
        dismissOverlays()
    }

    func showDay(_ date: LocalDate) {
        selectedDate = date
        viewMode = .day
        dismissOverlays()
    }

    func refreshToday(now: Date = Date()) {
        let t = calendar.today(now: now)
        if t != today { today = t }
    }

    func updateCalendar(_ cal: DeskCalendar) {
        calendar = cal
        refreshToday()
    }

    // MARK: Overlays & focus

    func dismissOverlays() {
        editingOccurrenceID = nil
        editingIsNew = false
        selectedOccurrenceID = nil
        showShortcutHelp = false
        renamingFolderID = nil
        openTask = nil
    }

    /// Esc: close whatever is open, else deselect.
    func escape() {
        if showShortcutHelp { showShortcutHelp = false; return }
        if renamingFolderID != nil { renamingFolderID = nil; return }
        if openTask != nil { openTask = nil; return }
        if editingOccurrenceID != nil { editingOccurrenceID = nil; editingIsNew = false; return }
        selectedOccurrenceID = nil
    }

    func requestFocus(_ target: FocusTarget) {
        if viewMode != .day { viewMode = .day }
        focusRequest = (target, focusRequest.token + 1)
    }

    func edit(_ occurrence: EventOccurrence, isNew: Bool = false) {
        selectedOccurrenceID = occurrence.id
        editingOccurrenceID = occurrence.id
        editingIsNew = isNew
    }

    /// Where a new block created via the Add Block command should land.
    func defaultNewBlockSlot(now: Date = Date()) -> (date: LocalDate, start: Int) {
        // Day shows the selected date and Month highlights it; Week has no single day.
        let date = viewMode == .day || viewMode == .month ? selectedDate : (weekDays.contains(today) ? today : weekDays[0])
        return newBlockSlot(on: date, now: now)
    }

    func newBlockSlot(on date: LocalDate, now: Date = Date()) -> (date: LocalDate, start: Int) {
        if date == today {
            let m = TimeRules.snap(calendar.minutesFromMidnight(now) + 30)
            return (date, min(m, TimeRules.dayMinutes - 60))
        }
        return (date, 9 * 60)
    }
}
