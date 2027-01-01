import Foundation
import Observation

/// The assistant that checks by itself: every so often it has a model look over what the person
/// lets it read, and keeps what it suggests until they say Yes or No. Off until turned on, and
/// it never does anything without a Yes.
@MainActor
@Observable
final class NudgeCenter {
    typealias ModelChoice = ScreenRecorder.ModelChoice

    enum Keys {
        static let isOn = "nudges.on"
        static let sources = "nudges.sources"
        static let every = "nudges.every"
        static let from = "nudges.from"
        static let until = "nudges.until"
        static let notifies = "nudges.notifies"
        static let model = "nudges.model"
        static let cloudModel = "nudges.cloudModel"
    }

    /// With this many unanswered, checks wait: more questions wouldn't help.
    static let mostWaiting = 3
    /// New suggestions in one day, however often it checks.
    static let mostPerDay = 10
    static let lapseAfter: TimeInterval = 2 * 86_400
    static let keepAnswersFor: TimeInterval = 60 * 86_400

    private(set) var isOn: Bool { didSet { defaults.set(isOn, forKey: Keys.isOn) } }
    private(set) var sources: Set<NudgeSource> { didSet { defaults.set(sources.map(\.rawValue).sorted(), forKey: Keys.sources) } }
    /// Minutes between checks.
    var every: Int { didSet { defaults.set(every, forKey: Keys.every) } }
    /// The hours it checks in, in minutes from midnight.
    var from: Int { didSet { defaults.set(from, forKey: Keys.from) } }
    var until: Int { didSet { defaults.set(until, forKey: Keys.until) } }
    var notifies: Bool {
        didSet {
            defaults.set(notifies, forKey: Keys.notifies)
            if !notifies { withdraw(waiting.map(\.id)) }
        }
    }
    private(set) var modelChoice: ModelChoice

    private(set) var nudges: [Nudge]
    private(set) var lastCheck: NudgeCheck?
    private(set) var isChecking = false
    /// Why the last check didn't go through.
    private(set) var problem: String?
    /// What the model was last sent, word for word. Kept until Desk quits, never on disk.
    private(set) var lastSent: String?
    /// What the last answer did, with a way back, for a few seconds.
    private(set) var outcome: Outcome?

    struct Outcome: Identifiable {
        let id = UUID()
        var message: String
        var undo: (@MainActor () -> Void)?
    }

    /// The models set up in Chat, and how to reach one.
    @ObservationIgnored var providers: () -> [ProviderConfig] = { [] }
    @ObservationIgnored var makeProvider: (ProviderConfig) -> any ModelProvider = { ProviderFactory.make($0, apiKey: nil) }
    @ObservationIgnored var appleIsAvailable: () -> Bool = { AppleWeekAdvisor.isAvailable }
    @ObservationIgnored var makeApple: () -> any NudgeModel = { AppleNudgeModel() }
    /// Whether this cloud model was also picked for the screen recap. Any other never sees it.
    @ObservationIgnored var recapMayGoTo: (UUID) -> Bool = { _ in false }
    @ObservationIgnored var askToNotify: () -> Void = {}
    @ObservationIgnored var announce: (Nudge) -> Void = { _ in }
    @ObservationIgnored var withdraw: ([UUID]) -> Void = { _ in }

    /// False in scripted runs and tests' app host: nothing is checked by itself.
    let isAvailable: Bool
    @ObservationIgnored let desk: NudgeDesk
    @ObservationIgnored private let archive: NudgeArchive
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var triedAt: Date?
    @ObservationIgnored private var readMail: [String]
    @ObservationIgnored private var outcomeTimer: Task<Void, Never>?

    init(desk: NudgeDesk, root: URL, defaults: UserDefaults = .standard, isAvailable: Bool = true, now: @escaping () -> Date = { Date() }) {
        self.desk = desk
        self.archive = NudgeArchive(root: root)
        self.defaults = defaults
        self.isAvailable = isAvailable
        self.now = now
        isOn = defaults.bool(forKey: Keys.isOn)
        sources = (defaults.array(forKey: Keys.sources) as? [String]).map { Set($0.compactMap(NudgeSource.init(rawValue:))) } ?? Set(NudgeSource.allCases)
        every = defaults.object(forKey: Keys.every) as? Int ?? 30
        from = defaults.object(forKey: Keys.from) as? Int ?? 8 * 60
        until = defaults.object(forKey: Keys.until) as? Int ?? 21 * 60
        notifies = defaults.object(forKey: Keys.notifies) as? Bool ?? true
        switch defaults.string(forKey: Keys.model) {
        case "apple": modelChoice = .apple
        case let id?: modelChoice = UUID(uuidString: id).map(ModelChoice.provider) ?? .automatic
        case nil: modelChoice = .automatic
        }
        let saved = archive.load()
        nudges = saved.nudges
        lastCheck = saved.lastCheck
        readMail = saved.readMail ?? []
        triedAt = saved.lastCheck?.at
    }

    // MARK: On and off

    /// Picks up where it was when Desk last closed.
    func start() { if isOn { run() } }

    func turnOn() {
        guard isAvailable, !isOn else { return }
        isOn = true
        problem = nil
        if notifies { askToNotify() }
        run()
        check()
    }

    func turnOff() {
        isOn = false
        loop?.cancel()
        loop = nil
        outcome = nil
        lastSent = nil
        withdraw(waiting.map(\.id))
    }

    private func run() {
        guard isAvailable, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                // First, so a launch has time to fetch mail and calendars.
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    func setReads(_ source: NudgeSource, _ on: Bool) {
        if on { sources.insert(source) } else { sources.remove(source) }
        lastSent = nil
    }

    // MARK: The clock

    func tick() {
        guard isOn else { return }
        let now = now()
        lapse(now)
        let minute = desk.store.calendar.minutesFromMidnight(now)
        guard minute >= from, minute < until, waiting.count < Self.mostWaiting,
              triedAt.map({ now.timeIntervalSince($0) >= TimeInterval(every * 60) }) ?? true,
              madeToday(now) < Self.mostPerDay else { return }
        check()
    }

    private func madeToday(_ now: Date) -> Int {
        let cal = desk.store.calendar, today = cal.today(now: now)
        return nudges.filter { cal.localDate(from: $0.createdAt) == today }.count
    }

    /// Lets go of what was never answered, and of what no longer makes sense.
    private func lapse(_ now: Date) {
        var gone: [UUID] = []
        for i in nudges.indices where nudges[i].answer == nil {
            guard now.timeIntervalSince(nudges[i].createdAt) >= Self.lapseAfter || !desk.isNeeded(nudges[i].action, now: now) else { continue }
            nudges[i].answer = .lapsed
            nudges[i].answeredAt = now
            gone.append(nudges[i].id)
        }
        let before = nudges.count
        nudges.removeAll { $0.answer != nil && now.timeIntervalSince($0.createdAt) >= Self.keepAnswersFor }
        if !gone.isEmpty { withdraw(gone) }
        if !gone.isEmpty || nudges.count != before { save() }
    }

    // MARK: A check

    /// What is read when this model does the reading.
    func readable(by model: Resolved) -> Set<NudgeSource> {
        let read = sources.intersection(model.model.reads)
        guard !model.model.isLocal, !(model.provider.map(recapMayGoTo) ?? false) else { return read }
        return read.subtracting([.recap])
    }

    /// `asked`: the person pressed Check Now, so it goes ahead even when nothing changed.
    @discardableResult
    func check(asked: Bool = false) -> Task<Void, Never>? {
        guard isOn, !isChecking else { return nil }
        isChecking = true
        problem = nil
        triedAt = now()
        return Task { [weak self] in
            await self?.runCheck(asked: asked)
            self?.isChecking = false
        }
    }

    private func runCheck(asked: Bool) async {
        if sources.contains(.mail) { await desk.refreshMail() }
        guard isOn else { return }
        let choice = modelChoice, allowed = sources
        let resolved: Resolved
        if sources.contains(.todos), let found = desk.dueWithoutADay(asked: nudges, now: now()) { keep([found]) }
        switch resolveModel() {
        case .success(let found): resolved = found
        case .failure(let failure):
            problem = failure.message
            return
        }
        let model = resolved.model
        let reading = readable(by: resolved)
        // Ideas the model isn't shown are offered as the recap wrote them; they stay on this Mac.
        if sources.contains(.recap), !reading.contains(.recap), let found = desk.recapIdea(asked: nudges, now: now()) { keep([found]) }
        let oneByOne = model.reads == [.mail]
        let digest = desk.digest(reading, asked: nudges, skippingMail: oneByOne && !asked ? Set(readMail) : [],
                                 budget: model.budget, now: now())
        var record = NudgeCheck(at: now(), model: model.name, isLocal: model.isLocal, sources: reading, fingerprint: digest.fingerprint)
        // Nothing to read, or the same as last time: no need to ask the model.
        if digest.isEmpty || (!asked && lastCheck?.fingerprint == digest.fingerprint) {
            lastCheck = record
            save()
            return
        }
        lastSent = digest.text
        do {
            let raw = try await model.look(at: digest)
            // Turned off, or told to read less or use another model meanwhile: none of it is kept.
            guard isOn, modelChoice == choice, sources == allowed else { return }
            record.at = now()
            lastCheck = record
            if oneByOne {
                for case .mail(let link) in digest.refs.values { readMail.append("\(link.account)/\(link.id)") }
                readMail = Array(readMail.suffix(1_000))
            }
            keep(raw, from: digest, sources: reading)
        } catch {
            guard isOn else { return }
            problem = error.localizedDescription
        }
    }

    private func keep(_ raw: [RawNudge], from digest: NudgeDigest, sources: Set<NudgeSource>) {
        let now = now()
        keep(raw.compactMap { item in
            guard let action = NudgeRules.action(item, refs: digest.refs, lines: digest.lines, now: now, calendar: desk.store.calendar) else { return nil }
            let why = MemoryText.oneLine(item.why)
            return Nudge(action: action, why: why.count > 240 ? String(why.prefix(240)) + "…" : why, createdAt: now, sources: sources)
        })
    }

    /// Keeps what is new and still needed, as far as there is room.
    private func keep(_ found: [Nudge]) {
        let now = now()
        let wasWaiting = !waiting.isEmpty
        for nudge in found where waiting.count < Self.mostWaiting {
            guard !NudgeRules.wasAsked(nudge.action, in: nudges, now: now), desk.isNeeded(nudge.action, now: now) else { continue }
            nudges.append(nudge)
        }
        save()
        if !wasWaiting, !waiting.isEmpty { announceNext() }
    }

    // MARK: Yes or No

    /// Unanswered, oldest first: shown one at a time.
    var waiting: [Nudge] { nudges.filter { $0.answer == nil } }
    var current: Nudge? { isOn ? waiting.first : nil }
    var answered: [Nudge] { nudges.filter { $0.answer == .yes || $0.answer == .no }.sorted { ($0.answeredAt ?? .distantPast) > ($1.answeredAt ?? .distantPast) } }

    func answer(_ id: UUID, yes: Bool) {
        guard isOn, let i = nudges.firstIndex(where: { $0.id == id && $0.answer == nil }) else { return }
        withdraw([id])
        var answer: Nudge.Answer = yes ? .yes : .no
        var message = "OK, Desk won't ask that again."
        var undo: (@MainActor () -> Void)? = {}
        if yes {
            do {
                let done = try desk.perform(nudges[i].action, now: now())
                message = done.message
                undo = done.undo
            } catch {
                answer = .lapsed
                message = error.localizedDescription
                undo = nil
            }
        }
        nudges[i].answer = answer
        nudges[i].answeredAt = now()
        save()
        var back: (@MainActor () -> Void)?
        if let undo {
            back = { [weak self] in
                undo()
                self?.reopen(id)
            }
        }
        show(Outcome(message: message, undo: back))
        announceNext()
    }

    private func reopen(_ id: UUID) {
        guard let i = nudges.firstIndex(where: { $0.id == id }) else { return }
        nudges[i].answer = nil
        nudges[i].answeredAt = nil
        save()
    }

    func undoLast() {
        let undo = outcome?.undo
        outcome = nil
        undo?()
    }

    private func show(_ outcome: Outcome) {
        self.outcome = outcome
        outcomeTimer?.cancel()
        outcomeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.outcome = nil }
        }
    }

    private func announceNext() {
        if notifies, let next = waiting.first { announce(next) }
    }

    /// Forgets every answer, so a later check may ask the same again.
    func forgetAnswers() {
        nudges.removeAll { $0.answer != nil }
        save()
    }

    func question(_ nudge: Nudge) -> String {
        nudge.action.question(today: desk.store.calendar.today(now: now()), calendar: desk.store.calendar)
    }

    private func save() { try? archive.save(.init(nudges: nudges, lastCheck: lastCheck, readMail: readMail)) }

    // MARK: Which model

    struct Resolved {
        var model: any NudgeModel
        /// The saved model it came from; nil for Apple Intelligence.
        var provider: UUID?
    }

    /// Picking a cloud model is what allows it: the choice is remembered with that model only.
    func choose(_ choice: ModelChoice) {
        modelChoice = choice
        problem = nil
        lastSent = nil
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

    func resolveModel() -> Result<Resolved, ScreenRecorder.ModelProblem> {
        func problem(_ message: String) -> Result<Resolved, ScreenRecorder.ModelProblem> { .failure(.init(message: message)) }
        switch modelChoice {
        case .apple:
            return appleIsAvailable() ? .success(Resolved(model: makeApple()))
                : problem("Apple Intelligence isn't on for this Mac. Turn it on in System Settings, or pick another model.")
        case .automatic:
            if appleIsAvailable() { return .success(Resolved(model: makeApple())) }
            for config in providers() {
                let provider = makeProvider(config)
                if provider.info.isLocal { return .success(Resolved(model: ProviderNudgeModel(provider: provider), provider: config.id)) }
            }
            return problem("Checking needs a model. Turn on Apple Intelligence, or pick one below.")
        case .provider(let id):
            guard let config = providers().first(where: { $0.id == id }) else { return problem("The model picked for checking is gone. Pick another.") }
            let provider = makeProvider(config)
            guard provider.info.isLocal || defaults.string(forKey: Keys.cloudModel) == id.uuidString else {
                return problem("\(config.name) isn't on this Mac. To let it read what's ticked, pick it again.")
            }
            return .success(Resolved(model: ProviderNudgeModel(provider: provider), provider: id))
        }
    }

    #if DEBUG
    /// Puts made-up suggestions in place, for screenshots and scripted runs.
    func debugSeed(_ made: [Nudge], check: NudgeCheck) {
        isOn = true
        nudges = made
        lastCheck = check
    }
    #endif
}
