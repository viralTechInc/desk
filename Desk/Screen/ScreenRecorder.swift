import AppKit
import Observation
import UserNotifications

/// The screen recap: looks at the window in front through the day, keeps the time and the
/// words on this Mac, and has a model write up the day in the evening. Off until turned on.
@MainActor
@Observable
final class ScreenRecorder {
    enum Status: Equatable { case off, paused, needsPermission, away, recording }

    enum ModelChoice: Hashable {
        /// Apple Intelligence when this Mac has it, otherwise the first local model set up.
        case automatic
        case apple
        case provider(UUID)
    }

    enum Keys {
        static let isOn = "screen.on"
        static let pausedUntil = "screen.pausedUntil"
        static let privateApps = "screen.privateApps"
        static let recapMinutes = "screen.recapMinutes"
        static let keepDays = "screen.keepDays"
        static let model = "screen.model"
        static let cloudModel = "screen.cloudModel"
    }

    static let glanceEvery: TimeInterval = 10
    static let readEvery: TimeInterval = 60
    static let awayAfter: TimeInterval = 5 * 60
    /// With a video or a call on; a display held on by mistake still ends up as away.
    static let awayAfterWatching: TimeInterval = 2 * 3600
    /// Less than this on screen isn't a day worth writing about.
    static let minimumForRecap: TimeInterval = 15 * 60

    private(set) var isOn: Bool { didSet { defaults.set(isOn, forKey: Keys.isOn) } }
    private(set) var pausedUntil: Date? { didSet { defaults.set(pausedUntil, forKey: Keys.pausedUntil) } }
    private(set) var privateApps: [PrivateApp] {
        didSet { if let data = try? JSONEncoder().encode(privateApps) { defaults.set(data, forKey: Keys.privateApps) } }
    }
    /// When the recap is written, in minutes from midnight.
    var recapMinutes: Int { didSet { defaults.set(recapMinutes, forKey: Keys.recapMinutes) } }
    /// How many days window titles and words are kept.
    var keepDays: Int {
        didSet {
            defaults.set(keepDays, forKey: Keys.keepDays)
            forgetOld()
        }
    }
    private(set) var modelChoice: ModelChoice

    private(set) var status: Status = .off
    /// The day being recorded, always today's.
    private(set) var today: ScreenDay
    /// Bumped when a day on disk changes.
    private(set) var revision = 0
    /// The day a recap is being written for.
    private(set) var writing: LocalDate?
    private(set) var problems: [LocalDate: String] = [:]

    /// The models set up in Chat, and how to reach one.
    @ObservationIgnored var providers: () -> [ProviderConfig] = { [] }
    @ObservationIgnored var makeProvider: (ProviderConfig) -> any ModelProvider = { ProviderFactory.make($0, apiKey: nil) }
    @ObservationIgnored var appleIsAvailable: () -> Bool = { AppleWeekAdvisor.isAvailable }
    /// Called when the evening's recap is ready.
    @ObservationIgnored var announce: (ScreenDay) -> Void = { _ in }
    /// False in tests and when there's no real planner: nothing is recorded by itself.
    let isAvailable: Bool

    @ObservationIgnored private let archive: ScreenArchive
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let eyes: ScreenEyes
    @ObservationIgnored private let calendar: () -> DeskCalendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var log: ScreenLog
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var lastRead: (span: UUID, at: Date)?
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var privateWindows: Set<UInt32> = []
    /// Browser windows that were read and showed no private badge. Only these have their titles kept.
    @ObservationIgnored private var openWindows: Set<UInt32> = []
    @ObservationIgnored private var savedAt = Date.distantPast
    @ObservationIgnored private var triedAt: [LocalDate: Date] = [:]

    init(root: URL, defaults: UserDefaults = .standard, eyes: ScreenEyes = .live, isAvailable: Bool = true,
         calendar: @escaping () -> DeskCalendar, now: @escaping () -> Date = { Date() }) {
        self.archive = ScreenArchive(root: root)
        self.defaults = defaults
        self.eyes = eyes
        self.isAvailable = isAvailable
        self.calendar = calendar
        self.now = now
        isOn = defaults.bool(forKey: Keys.isOn)
        pausedUntil = defaults.object(forKey: Keys.pausedUntil) as? Date
        privateApps = defaults.data(forKey: Keys.privateApps).flatMap { try? JSONDecoder().decode([PrivateApp].self, from: $0) } ?? PrivateApp.defaults
        recapMinutes = defaults.object(forKey: Keys.recapMinutes) as? Int ?? 18 * 60
        keepDays = defaults.object(forKey: Keys.keepDays) as? Int ?? 14
        switch defaults.string(forKey: Keys.model) {
        case "apple": modelChoice = .apple
        case let id?: modelChoice = UUID(uuidString: id).map(ModelChoice.provider) ?? .automatic
        case nil: modelChoice = .automatic
        }
        let date = calendar().today(now: now())
        let saved = archive.day(date) ?? ScreenDay(date: date)
        today = saved
        log = ScreenLog(spans: saved.spans)
    }

    // MARK: On, off, pause

    /// Picks up where it was when Desk last closed.
    func start() {
        forgetOld()
        if isOn { run() }
    }

    func turnOn() {
        guard isAvailable, !isOn else { return }
        isOn = true
        pausedUntil = nil
        // The first time, this is what puts Desk in the list in System Settings.
        if !eyes.isAllowed() { CGRequestScreenCaptureAccess() }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        run()
    }

    func turnOff() {
        isOn = false
        loop?.cancel()
        loop = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        log.pause()
        save()
        status = .off
    }

    /// Stops looking until then; nil means until resumed.
    func pause(until date: Date?) {
        pausedUntil = date ?? .distantFuture
        log.pause()
        save()
        if isOn { status = .paused }
    }

    func pauseForAnHour() { pause(until: now().addingTimeInterval(3600)) }

    func pauseUntilTomorrow() {
        let cal = calendar()
        pause(until: cal.startOfDay(cal.adding(days: 1, to: cal.today(now: now()))))
    }

    func resume() {
        pausedUntil = nil
        if isOn { tick() }
    }

    var isPaused: Bool { pausedUntil.map { $0 > now() } ?? false }

    private func run() {
        guard isAvailable, loop == nil else { return }
        // Without this macOS slows Desk's clock down whenever it's behind other windows.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Screen recap")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(Self.glanceEvery))
            }
        }
    }

    // MARK: Looking

    func tick() {
        guard isOn else { return }
        let now = now()
        turnDay(now)
        defer { writeIfDue(now) }
        if isPaused {
            log.pause()
            status = .paused
            return
        }
        if pausedUntil != nil { pausedUntil = nil }
        let idle = eyes.idle()
        guard let glance = eyes.glance(), !ScreenPrivacy.lockScreens.contains(glance.bundleID ?? "") else {
            stepAway(since: now.addingTimeInterval(-min(idle, Self.glanceEvery)))
            return
        }
        if idle >= (eyes.isWatching() ? Self.awayAfterWatching : Self.awayAfter) {
            stepAway(since: now.addingTimeInterval(-idle))
            return
        }
        let allowed = eyes.isAllowed()
        status = allowed ? .recording : .needsPermission
        if isPrivate(glance) {
            log.note(nil, at: now)
        } else {
            var clean = glance
            clean.title = mayKeepTitle(glance) ? ScreenPrivacy.cleanTitle(glance.title) : nil
            log.note(clean, at: now)
            if allowed { readIfDue(glance, now) }
        }
        today.spans = log.spans
        if now.timeIntervalSince(savedAt) >= 60 { save() }
    }

    private func stepAway(since: Date) {
        log.away(since: since)
        today.spans = log.spans
        if status != .away { save() }
        status = .away
    }

    private func isPrivate(_ glance: ScreenGlance) -> Bool {
        privateApps.contains { $0.bundleID == glance.bundleID }
            || glance.window.map(privateWindows.contains) ?? false
            || ScreenPrivacy.isPrivateWindow(title: glance.title, bundleID: glance.bundleID)
    }

    /// A browser window's title waits until the window has been read and seen not to be private,
    /// so one that's never read (too quick, Low Power Mode, a password field) leaves no title.
    private func mayKeepTitle(_ glance: ScreenGlance) -> Bool {
        !ScreenPrivacy.isBrowser(glance.bundleID) || glance.window.map(openWindows.contains) ?? false
    }

    /// Reads a window once it has stayed in front for a moment, then once a minute.
    private func readIfDue(_ glance: ScreenGlance, _ now: Date) {
        guard !isReading, let span = log.spans.last, span.seconds >= Self.glanceEvery / 2, glance.window != nil,
              glance.bundleID != Bundle.main.bundleIdentifier,
              !eyes.isTypingSecret(), !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        if let lastRead, lastRead.span == span.id, now.timeIntervalSince(lastRead.at) < Self.readEvery { return }
        lastRead = (span.id, now)
        isReading = true
        let read = eyes.read
        Task { [weak self] in
            let words = await read(glance)
            self?.finishReading(words, of: glance, span: span.id)
        }
    }

    private func finishReading(_ words: ScreenWords?, of glance: ScreenGlance, span: UUID) {
        isReading = false
        // Turned off, paused or made private while it was being read: nothing is kept.
        guard isOn, !isPaused, !isPrivate(glance), let words else { return }
        if ScreenPrivacy.isPrivateWindow(topLines: words.topLines, bundleID: glance.bundleID) {
            if let window = glance.window {
                privateWindows.insert(window)
                openWindows.remove(window)
            }
            log.makePrivate { $0.id == span || ($0.window != nil && $0.window == glance.window) }
        } else {
            log.add(words.text, to: span)
            if let window = glance.window { openWindows.insert(window) }
        }
        today.spans = log.spans
    }

    // MARK: Private apps

    /// Also clears what was already noted from that app, on every day kept.
    func addPrivateApp(_ app: PrivateApp) {
        guard !privateApps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        privateApps.append(app)
        log.makePrivate { $0.bundleID == app.bundleID }
        today.spans = log.spans
        save()
        for date in archive.dates() where date != today.date {
            guard var day = archive.day(date), day.spans.contains(where: { $0.bundleID == app.bundleID }) else { continue }
            for i in day.spans.indices where day.spans[i].bundleID == app.bundleID { day.spans[i].makePrivate() }
            try? archive.save(day)
        }
        revision += 1
    }

    func removePrivateApp(_ app: PrivateApp) { privateApps.removeAll { $0.bundleID == app.bundleID } }

    // MARK: Days

    func day(_ date: LocalDate) -> ScreenDay? {
        _ = revision
        if date == today.date { return today.spans.isEmpty && today.recap == nil ? nil : today }
        return archive.day(date)
    }

    func deleteDay(_ date: LocalDate) {
        archive.delete(date)
        problems[date] = nil
        if date == today.date { clearToday() }
        revision += 1
    }

    func deleteAll() {
        archive.deleteAll()
        problems = [:]
        clearToday()
        revision += 1
    }

    private func clearToday() {
        today = ScreenDay(date: today.date)
        log = ScreenLog()
        lastRead = nil
    }

    func save() {
        savedAt = now()
        guard !today.spans.isEmpty || today.recap != nil else { return }
        try? archive.save(today)
    }

    private func forgetOld() {
        let cal = calendar()
        archive.forgetDetails(before: cal.adding(days: -keepDays, to: cal.today(now: now())))
        revision += 1
    }

    private func turnDay(_ now: Date) {
        let date = calendar().today(now: now)
        guard date != today.date else { return }
        save()
        today = archive.day(date) ?? ScreenDay(date: date)
        log = ScreenLog(spans: today.spans)
        lastRead = nil
        privateWindows = []
        openWindows = []
        forgetOld()
    }

    // MARK: The recap

    /// Today's once its time has come, and yesterday's if it was missed or went on long after.
    private func writeIfDue(_ now: Date) {
        guard writing == nil else { return }
        let cal = calendar()
        let yesterday = cal.adding(days: -1, to: today.date)
        if shouldTry(yesterday, now), let day = archive.day(yesterday) {
            let total = ScreenStats(day.spans).total
            if total >= Self.minimumForRecap, day.hasDetails, total - (day.recap?.covered ?? 0) >= Self.minimumForRecap {
                writeRecap(for: yesterday)
                return
            }
            // Nothing to write: no need to open the file again today.
            triedAt[yesterday] = .distantFuture
        }
        if cal.minutesFromMidnight(now) >= recapMinutes, today.recap == nil, shouldTry(today.date, now),
           ScreenStats(today.spans).total >= Self.minimumForRecap {
            writeRecap(for: today.date, announcing: true)
        }
    }

    /// A model that couldn't be reached is asked again an hour later.
    private func shouldTry(_ date: LocalDate, _ now: Date) -> Bool {
        triedAt[date].map { now.timeIntervalSince($0) >= 3600 } ?? true
    }

    @discardableResult
    func writeRecap(for date: LocalDate, announcing: Bool = false) -> Task<Void, Never>? {
        guard writing == nil, let day = day(date) else { return nil }
        triedAt[date] = now()
        problems[date] = nil
        let model: any RecapModel
        switch resolveModel() {
        case .success(let found): model = found
        case .failure(let problem):
            problems[date] = problem.message
            return nil
        }
        writing = date
        let digest = ScreenRecapWriter.digest(day, calendar: calendar(), budget: model.budget)
        let covered = ScreenStats(day.spans).total
        return Task { [weak self] in
            let result: Result<RecapDraft, any Error>
            do { result = .success(try await model.write(digest)) } catch { result = .failure(error) }
            self?.finishRecap(result, for: date, by: model, covered: covered, announcing: announcing)
        }
    }

    private func finishRecap(_ result: Result<RecapDraft, any Error>, for date: LocalDate, by model: any RecapModel,
                             covered: TimeInterval, announcing: Bool) {
        writing = nil
        // Deleted while it was being written: it stays deleted.
        guard var day = day(date) else { return }
        switch result {
        case .failure(let error):
            problems[date] = error.localizedDescription
        case .success(let draft):
            // Ideas already made into to-dos are remembered by their words.
            let added = Set(day.recap?.ideas.filter(\.isAdded).map(\.title) ?? [])
            var ideas = draft.ideas
            for i in ideas.indices { ideas[i].isAdded = added.contains(ideas[i].title) }
            day.recap = DayRecap(summary: draft.summary, ideas: ideas, writtenAt: now(), model: model.name, isLocal: model.isLocal, covered: covered)
            keep(day)
            if announcing { announce(day) }
        }
    }

    func markAdded(_ idea: UUID, on date: LocalDate) {
        guard var day = day(date), let i = day.recap?.ideas.firstIndex(where: { $0.id == idea }) else { return }
        day.recap?.ideas[i].isAdded = true
        keep(day)
    }

    private func keep(_ day: ScreenDay) {
        if day.date == today.date {
            today.recap = day.recap
            save()
        } else {
            try? archive.save(day)
        }
        revision += 1
    }

    // MARK: Which model

    struct ModelProblem: Error { var message: String }

    /// Picking a cloud model is what allows it: the choice is remembered with that model only.
    func choose(_ choice: ModelChoice) {
        modelChoice = choice
        problems = [:]
        triedAt = [:]
        switch choice {
        case .automatic: defaults.removeObject(forKey: Keys.model)
        case .apple: defaults.set("apple", forKey: Keys.model)
        case .provider(let id): defaults.set(id.uuidString, forKey: Keys.model)
        }
        var cloud: String?
        if case .provider(let id) = choice, let config = providers().first(where: { $0.id == id }), !makeProvider(config).info.isLocal {
            cloud = id.uuidString
        }
        defaults.set(cloud, forKey: Keys.cloudModel)
    }

    func resolveModel() -> Result<any RecapModel, ModelProblem> {
        switch modelChoice {
        case .apple:
            return appleIsAvailable() ? .success(AppleRecapModel())
                : .failure(ModelProblem(message: "Apple Intelligence isn't on for this Mac. Turn it on in System Settings, or pick another model in Settings → Screen."))
        case .automatic:
            if appleIsAvailable() { return .success(AppleRecapModel()) }
            if let local = providers().map(makeProvider).first(where: { $0.info.isLocal }) { return .success(ProviderRecapModel(provider: local)) }
            return .failure(ModelProblem(message: "The written recap needs a model. Turn on Apple Intelligence, or pick one in Settings → Screen."))
        case .provider(let id):
            guard let config = providers().first(where: { $0.id == id }) else {
                return .failure(ModelProblem(message: "The model picked for the recap is gone. Pick another in Settings → Screen."))
            }
            let provider = makeProvider(config)
            guard provider.info.isLocal || defaults.string(forKey: Keys.cloudModel) == id.uuidString else {
                return .failure(ModelProblem(message: "\(config.name) isn't on this Mac. To send it your day, pick it again in Settings → Screen."))
            }
            return .success(ProviderRecapModel(provider: provider))
        }
    }

    #if DEBUG
    /// Puts a made-up day in place, for screenshots and scripted runs.
    func debugSeed(_ day: ScreenDay) {
        if day.date == today.date {
            today = day
            log = ScreenLog(spans: day.spans)
        }
        try? archive.save(day)
        revision += 1
    }
    #endif
}

/// The evening's notification. It says how long and how many, never what was on screen.
@MainActor
final class RecapNotifier: NSObject, UNUserNotificationCenterDelegate {
    private let onOpen: @MainActor () -> Void

    init(onOpen: @escaping @MainActor () -> Void) {
        self.onOpen = onOpen
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func post(_ day: ScreenDay) {
        let content = UNMutableNotificationContent()
        content.title = "Your day on screen"
        content.body = Self.body(day)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "screen-recap-\(day.date.isoString)", content: content, trigger: nil))
    }

    static func body(_ day: ScreenDay) -> String {
        let ideas = day.recap?.ideas.count ?? 0
        let time = ScreenStats.time(ScreenStats(day.spans).total)
        return ideas == 0 ? "\(time) at the Mac. The recap is ready." : "\(time) at the Mac, and \(ideas) thing\(ideas == 1 ? "" : "s") that could be automated."
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { onOpen() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
