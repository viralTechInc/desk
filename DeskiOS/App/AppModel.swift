import SwiftUI
import SwiftData
import Observation
import UIKit

/// The pages of the floating tab bar, in bar order. A new page is one more case here, its
/// title and icon below, and its screen in `RootScreen`; the bar sizes itself to the count.
enum AppTab: Hashable, CaseIterable {
    case day, month, projects, assistant

    var title: String {
        switch self {
        case .day: "Day"
        case .month: "Month"
        case .projects: "Projects"
        case .assistant: "Assistant"
        }
    }

    /// The design's own icons where it has one; otherwise an SF Symbol.
    var icon: TabIcon {
        switch self {
        case .day: .asset("icon/sun")
        case .month: .asset("icon/cal")
        case .projects: .symbol("folder")
        case .assistant: .symbol("sparkles")
        }
    }
}

enum TabIcon: Hashable {
    case asset(String)
    case symbol(String)
}

/// The two halves of a day: the notebook and the timeline.
enum DayMode: Hashable, CaseIterable, Identifiable {
    case plan, schedule
    var id: Self { self }
    var label: String {
        switch self {
        case .plan: "Plan"
        case .schedule: "Schedule"
        }
    }
}

/// Whose desk is on screen.
enum DeskOwner: Hashable {
    case me, partner
}

/// What the block editor sheet is working on.
struct BlockEdit: Identifiable {
    let id = UUID()
    /// The occurrence being changed; nil while creating a new block.
    var occurrence: EventOccurrence?
    var draft: BlockDraft
}

/// Navigation, the clock, and the one place views ask for a day's content, whichever desk
/// is showing. Planner data itself lives in the shared `PlannerStore`.
@MainActor
@Observable
final class AppModel {
    let store: PlannerStore
    let partners: PartnerLink
    /// "Sync my devices": this planner and the Mac's, merged through a folder.
    let sync: DeviceSync
    /// The calendars set up on this iPhone (iCloud, Google, Exchange…), read-only.
    let calendars: CalendarService
    /// Set when the planner file couldn't be opened and the app fell back to memory.
    let storeProblem: String?
    /// The Assistant tab: Claude, ChatGPT or a model on your own computer, with Desk's tools.
    let assistant: AssistantModel

    var tab: AppTab = .day
    var dayMode: DayMode = .plan
    var owner: DeskOwner = .me
    /// The day the Day tab shows and the month's preview card describes.
    var selectedDate: LocalDate
    /// Any day of the month the Month tab shows.
    var month: LocalDate
    var blockEdit: BlockEdit?
    var showsSharing = false
    var showsCalendars = false
    /// The calendar event whose details are open.
    var shownEvent: ExternalEvent?
    /// The project open on the Projects tab; nil shows the list of projects and folders.
    var openProjectID: UUID?

    private(set) var now: Date
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var partnerEditors: [String: DayPageEditor] = [:]
    @ObservationIgnored private var backgroundSync = UIBackgroundTaskIdentifier.invalid
    /// The demo's stand-in for the calendar database; nil in the real app.
    @ObservationIgnored private let sampleEvents: (@MainActor (ClosedRange<LocalDate>) -> [ExternalEvent])?
    /// Events already read from the calendar database, until it next changes.
    @ObservationIgnored private var eventCache: (revision: Int, ranges: [ClosedRange<LocalDate>: [ExternalEvent]]) = (-1, [:])

    /// Without a `sync` (the demo, the in-memory fallback) the planner never leaves the phone.
    init(store: PlannerStore, partners: PartnerLink, sync: DeviceSync? = nil, storeProblem: String? = nil,
         sampleEvents: (@MainActor (ClosedRange<LocalDate>) -> [ExternalEvent])? = nil,
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.partners = partners
        self.calendars = CalendarService()
        self.sampleEvents = sampleEvents
        self.sync = sync ?? DeviceSync(store: store, stateURL: nil, backupsURL: nil, defaultName: "iPhone", isAvailable: false)
        self.storeProblem = storeProblem
        self.assistant = AssistantModel(store: store)
        self.clock = clock
        let start = clock()
        now = start
        let today = store.calendar.today(now: start)
        selectedDate = today
        month = today
        store.rollOverTasks(into: today)
        startTicking()
    }

    // MARK: Time

    var calendar: DeskCalendar { store.calendar }
    var today: LocalDate { calendar.today(now: now) }
    var nowMinutes: Int { calendar.minutesFromMidnight(now) }

    /// Re-reads the clock at each minute boundary so the now line, "in 25 min" and the
    /// hatching over elapsed time keep up.
    private func startTicking() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                let second = Calendar.current.component(.second, from: Date())
                try? await Task.sleep(for: .seconds(60 - second))
                guard let self, !Task.isCancelled else { return }
                self.refreshClock()
            }
        }
    }

    private func refreshClock() {
        let before = today
        now = clock()
        if today != before {
            // A new day began while the app was open: follow it if we were on "today".
            store.rollOverTasks(into: today)
            if selectedDate == before { selectedDate = today }
        }
    }

    /// The app came to the front: catch up on time, on what partners published and on
    /// what the owner's other devices changed.
    func becameActive() {
        refreshClock()
        partners.reload()
        sync.syncSoon(after: .zero)
    }

    /// The app is leaving the screen: save, and hand this phone's changes to the other
    /// devices before iOS suspends it (sync only runs while Desk is open).
    func leftForeground() {
        store.flush()
        guard sync.isOn, backgroundSync == .invalid else { return }
        backgroundSync = UIApplication.shared.beginBackgroundTask(withName: "Desk sync") { [weak self] in
            Task { @MainActor in self?.endBackgroundSync() }
        }
        Task {
            await sync.syncNow()
            endBackgroundSync()
        }
    }

    private func endBackgroundSync() {
        guard backgroundSync != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundSync)
        backgroundSync = .invalid
    }

    // MARK: Whose desk

    /// The partner on screen, when the switcher is on them and their desk can be read.
    var viewedPartner: PartnerSnapshot? {
        owner == .partner ? partners.partner : nil
    }

    var isReadOnly: Bool { owner == .partner }

    /// The owner's colour: coral for me, sage for a partner (their "Today" badge, "in 55 min").
    var ownerAccent: Color {
        owner == .partner ? DeskTheme.accentSage : DeskTheme.accentNow
    }

    func show(_ owner: DeskOwner) {
        if owner == .partner, partners.partner == nil {
            showsSharing = true
            return
        }
        store.flush()
        self.owner = owner
    }

    // MARK: Content

    /// Blocks and routines in a range, from whichever desk is showing.
    func occurrences(in range: ClosedRange<LocalDate>) -> [EventOccurrence] {
        if let partner = viewedPartner {
            return partner.occurrences(in: range, calendar: calendar)
        }
        _ = store.revision   // re-derive whenever a block changes
        return store.occurrences(in: range)
    }

    func occurrences(on date: LocalDate) -> [EventOccurrence] {
        occurrences(in: date...date)
    }

    /// The notebook page for a day. A partner's page is a detached editor: same shape, but
    /// with no store behind it, so nothing typed into it could ever be saved.
    func page(for date: LocalDate) -> DayPageEditor {
        guard let partner = viewedPartner else {
            _ = store.pageGeneration
            return store.editor(for: date)
        }
        let key = "\(partner.id)|\(date.key)|\(partner.updatedAt.timeIntervalSince1970)"
        if let cached = partnerEditors[key] { return cached }
        let record = partner.page(for: date)
        let editor = DayPageEditor(date: date, priorities: record?.priorities ?? [], brainDump: record?.brainDump ?? "",
                                   tasks: record?.tasks ?? [], store: nil)
        if partnerEditors.count > 64 { partnerEditors.removeAll() }
        partnerEditors[key] = editor
        return editor
    }

    // MARK: Calendar events

    /// Whether Desk may read this iPhone's calendars.
    var calendarAccess: CalendarService.Access {
        sampleEvents != nil ? .authorized : calendars.access
    }

    /// Events from this iPhone's calendars in a range, as per-day slices. A partner's desk
    /// shows none: the phone doesn't read the events their Mac relays yet.
    func events(in range: ClosedRange<LocalDate>) -> [ExternalEvent] {
        guard viewedPartner == nil else { return [] }
        if let sampleEvents { return sampleEvents(range) }
        // Reading `revision` also makes views ask again when a calendar or the selection changes.
        let revision = calendars.revision
        if eventCache.revision != revision { eventCache = (revision, [:]) }
        if let cached = eventCache.ranges[range] { return cached }
        let found = calendars.events(in: range, calendar: calendar)
        if eventCache.ranges.count > 16 { eventCache.ranges.removeAll() }
        eventCache.ranges[range] = found
        return found
    }

    func events(on date: LocalDate) -> [ExternalEvent] {
        events(in: date...date)
    }

    /// A day's blocks and timed calendar events, in order. All-day events are not here;
    /// they sit in the line above the hours.
    func entries(on date: LocalDate) -> [ScheduleEntry] {
        ScheduleMerger.timedEntries(blocks: occurrences(on: date), external: events(on: date))
    }

    /// The calendar line's one action: ask for access, choose calendars, or (when access was
    /// refused) go to where it can be turned back on.
    func connectCalendars() {
        switch calendarAccess {
        case .notDetermined: Task { await calendars.requestAccess() }
        case .authorized: showsCalendars = true
        case .denied, .restricted, .writeOnly: calendars.openSystemPrivacySettings()
        }
    }

    /// What is coming up on a day, seen from `now`: the block or event under way, then what follows.
    func upNext(on date: LocalDate) -> ScheduleMerger.Status {
        let entries = entries(on: date)
        // Earlier days have nothing ahead; later days have everything ahead.
        let cursor = date == today ? nowMinutes : (date < today ? TimeRules.dayMinutes : -1)
        return ScheduleMerger.status(entries: entries, nowMinutes: cursor, limit: 2)
    }

    // MARK: Navigation

    func goToToday() {
        selectedDate = today
        month = today
    }

    func stepDay(_ days: Int) {
        store.flush()
        selectedDate = calendar.adding(days: days, to: selectedDate)
        month = selectedDate
    }

    func stepMonth(_ months: Int) {
        month = calendar.adding(months: months, to: calendar.startOfMonth(containing: month))
    }

    func open(_ date: LocalDate) {
        store.flush()
        selectedDate = date
        month = date
        tab = .day
    }

    // MARK: Projects

    /// Projects are always the owner's own (a partner's shared file never carries them), so
    /// this tab ignores whose desk the switcher is on.
    func openProject(_ id: UUID) {
        store.flush()
        openProjectID = id
        tab = .projects
    }

    func closeProject() {
        store.flush()
        openProjectID = nil
    }

    /// Makes a project (inside `folderID`, or at the top level) and opens it.
    @discardableResult
    func newProject(in folderID: UUID? = nil) -> UUID? {
        guard let record = store.createProject(in: folderID) else { return nil }
        openProject(record.id)
        return record.id
    }

    // MARK: Blocks

    /// Opens the editor on a new block. With no time given it starts at the next half hour
    /// (today) or 9:00 (any other day) and lasts an hour.
    func newBlock(start: Int? = nil, end: Int? = nil) {
        guard !isReadOnly else { return }
        let fallback = selectedDate == today ? min(((nowMinutes + 29) / 30) * 30, 23 * 60) : 9 * 60
        let s = start ?? fallback
        let e = end ?? (s + 60)
        let range = TimeRules.normalized(start: s, end: e)
        blockEdit = BlockEdit(occurrence: nil, draft: BlockDraft(date: selectedDate, startMinutes: range.start, endMinutes: range.end))
    }

    func edit(_ occurrence: EventOccurrence) {
        guard !isReadOnly else { return }
        blockEdit = BlockEdit(occurrence: occurrence,
                              draft: BlockDraft(from: occurrence, weekdays: store.currentWeekdays(for: occurrence)))
    }
}

// MARK: - Launch

extension AppModel {
    /// Opens the planner and builds the model the app runs on.
    ///
    /// `DESK_DEMO=1` (Debug builds) starts on a throwaway in-memory planner filled with the
    /// design's sample day and a sample partner; `DESK_DEMO_TIME=18:35` also freezes the clock.
    static func launch() -> AppModel {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["DESK_DEMO"] == "1", let demo = try? DemoContent.model(time: environment["DESK_DEMO_TIME"]) {
            return demo
        }
        #endif
        do {
            let store = PlannerStore(container: try DeskSchema.container())
            let storeURL = try DeskSchema.storeURL()
            var folder: URL?
            var defaults = UserDefaults.standard
            #if DEBUG
            // Scripted Simulator runs sync through a plain folder on the Mac, under their own name.
            if let path = environment["DESK_SYNC_FOLDER"], !path.isEmpty {
                folder = URL(fileURLWithPath: path, isDirectory: true)
                let name = environment["DESK_SYNC_NAME"] ?? "simulator"
                defaults = UserDefaults(suiteName: "ca.viraltech.desk.scratch-sync-\(name)") ?? .standard
                defaults.set(name, forKey: DeviceSync.Keys.deviceName)
            }
            #endif
            let sync = DeviceSync(store: store, defaults: defaults,
                                  stateURL: DeviceSync.stateURL(besideStore: storeURL),
                                  backupsURL: DeviceSync.backupsURL(besideStore: storeURL),
                                  folderOverride: folder, defaultName: UIDevice.current.name,
                                  isAvailable: !DeskSchema.isScratchStore || folder != nil)
            return AppModel(store: store, partners: PartnerLink(), sync: sync)
        } catch {
            // Never leave the owner without an app: run on memory and say so.
            let container = try! DeskSchema.container(inMemory: true)
            return AppModel(store: PlannerStore(container: container), partners: PartnerLink(),
                            storeProblem: "Desk couldn’t open its planner file, so nothing typed now will be kept. \(error.localizedDescription)")
        }
    }
}
