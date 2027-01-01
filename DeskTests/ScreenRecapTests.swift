import Testing
import Foundation
@testable import Desk

@Suite("Screen recap", .serialized)
@MainActor
struct ScreenRecapTests {
    let cal = TestSupport.calendar()
    let date = TestSupport.d(2026, 11, 3)

    func at(_ minutes: Int, _ seconds: Int = 0) -> Date {
        cal.date(date, minutesFromMidnight: minutes).addingTimeInterval(TimeInterval(seconds))
    }

    func span(_ app: String?, _ title: String? = nil, from: Int, to: Int, text: String? = nil) -> ScreenSpan {
        ScreenSpan(start: at(from), end: at(to), app: app, bundleID: app.map { "test.\($0)" }, title: title, text: text)
    }

    func glance(_ app: String, _ title: String? = nil, window: UInt32 = 1, bundleID: String? = nil) -> ScreenGlance {
        ScreenGlance(app: app, bundleID: bundleID ?? "test.\(app)", window: window, title: title)
    }

    // MARK: Turning glances into time

    @Test func glancesBecomeStretches() {
        var log = ScreenLog()
        for s in stride(from: 0, through: 60, by: 10) { log.note(glance("Xcode", "A"), at: at(540, s)) }
        for s in stride(from: 70, through: 90, by: 10) { log.note(glance("Mail", "Inbox"), at: at(540, s)) }
        #expect(log.spans.map(\.app) == ["Xcode", "Mail"])
        #expect(log.spans.map(\.seconds) == [70, 20])
    }

    @Test func sleepAndPausesAreNobodysTime() {
        var log = ScreenLog()
        log.note(glance("Xcode"), at: at(540))
        log.note(glance("Xcode"), at: at(540, 10))
        log.note(glance("Xcode"), at: at(600))      // the Mac slept for an hour
        log.note(glance("Xcode"), at: at(600, 10))
        log.pause()
        log.note(glance("Xcode"), at: at(600, 30))
        log.note(glance("Xcode"), at: at(600, 40))
        #expect(log.spans.map(\.seconds) == [10, 10, 10])
    }

    @Test func sittingStillIsTakenBack() {
        var log = ScreenLog()
        for s in stride(from: 0, through: 120, by: 10) { log.note(glance("Safari", s < 90 ? "A" : "B"), at: at(540, s)) }
        log.away(since: at(540, 60))
        #expect(log.spans.map(\.title) == ["A"])
        #expect(log.spans.map(\.seconds) == [60])
    }

    @Test func wordsAreKeptOnceAndNotForPrivateTime() {
        var log = ScreenLog()
        log.note(glance("Mail"), at: at(540))
        let id = log.spans[0].id
        log.add("Hello there\nInvoice", to: id)
        log.add("Invoice\nThanks", to: id)
        #expect(log.spans[0].text == "Hello there\nInvoice\nThanks")
        log.makePrivate { _ in true }
        log.add("Secret", to: id)
        #expect(log.spans[0].text == nil && log.spans[0].app == nil && log.spans[0].title == nil)
    }

    // MARK: Privacy

    @Test func cleansTitlesAndHidesKeys() {
        #expect(ScreenPrivacy.cleanTitle("(12) Inbox") == "Inbox")
        #expect(ScreenPrivacy.cleanTitle("✳ Fix the build") == "Fix the build")
        #expect(ScreenPrivacy.cleanTitle("  ") == nil)
        #expect(ScreenPrivacy.redact("Card 4111 1111 1111 1111 ok") == "Card [number] ok")
        #expect(ScreenPrivacy.redact("Password: hunter2 next") == "Password: [hidden] next")
        #expect(!ScreenPrivacy.redact("key sk-abcdefghijklmnop1234").contains("abcdefgh"))
        #expect(ScreenPrivacy.redact("Meet at 10:30 on 2026-11-03") == "Meet at 10:30 on 2026-11-03")
    }

    @Test func privateWindowsAreOnlyABrowserThing() {
        #expect(ScreenPrivacy.isPrivateWindow(title: "News (Incognito)", bundleID: "com.google.Chrome"))
        #expect(!ScreenPrivacy.isPrivateWindow(title: "News (Incognito)", bundleID: "com.apple.TextEdit"))
        #expect(ScreenPrivacy.isPrivateWindow(topLines: ["example.com", "Private"], bundleID: "com.apple.Safari"))
        #expect(!ScreenPrivacy.isPrivateWindow(topLines: ["Private"], bundleID: "com.apple.mail"))
    }

    // MARK: Stats and the digest

    @Test func countsTimeSwitchesAndBackAndForth() {
        var spans: [ScreenSpan] = []
        for i in 0..<4 {
            spans.append(span("Safari", "Orders", from: 540 + i * 10, to: 546 + i * 10))
            spans.append(span("Numbers", "Sheet", from: 546 + i * 10, to: 550 + i * 10))
        }
        spans.append(span(nil, from: 580, to: 585))
        spans.append(span("Xcode", "App", from: 700, to: 760))
        let stats = ScreenStats(spans)
        #expect(stats.total == 105 * 60)
        #expect(stats.privateTime == 5 * 60)
        #expect(stats.apps.map(\.name) == ["Xcode", "Safari", "Numbers"])
        #expect(stats.apps[1].windows == [.init(title: "Orders", seconds: 24 * 60, visits: 4)])
        #expect(stats.switches == 8)
        #expect(stats.bounces == [.init(first: "Numbers", second: "Safari", times: 7)])
        #expect(stats.longest?.app == "Xcode")
    }

    @Test func digestFitsItsBudgetAndLeavesPrivateTimeOut() {
        let day = ScreenDay(date: date, spans: [
            span("Safari", "Orders", from: 540, to: 600, text: String(repeating: "order line\n", count: 400)),
            span(nil, from: 600, to: 660),
        ])
        let digest = ScreenRecapWriter.digest(day, calendar: cal, budget: 2_000)
        #expect(digest.count <= 2_000)
        #expect(digest.contains("Tuesday 2026-11-03"))
        #expect(digest.contains("- Safari, Orders: 1 hr"))
        #expect(digest.contains("WORDS ON SCREEN"))
    }

    @Test func readsTheModelsAnswer() throws {
        let draft = try ScreenRecapWriter.parse("""
            Here it is:
            ```json
            {"summary": "You shipped.", "automations": [{"title": "Export orders", "why": "13 trips", "how": "A script"}, {"title": " "}]}
            ```
            """)
        #expect(draft.summary == "You shipped.")
        #expect(draft.ideas.map(\.title) == ["Export orders"])
        #expect(throws: ScreenRecapWriter.Unreadable.self) { try ScreenRecapWriter.parse("I can't do that") }
    }

    // MARK: The recorder

    /// A made-up Mac: what's in front and the time are set by the test.
    @MainActor final class FakeMac {
        var now: Date
        var front: ScreenGlance?
        var idle: TimeInterval = 0
        var watching = false
        var words: ScreenWords? = ScreenWords(text: "Words on the page", topLines: [])
        init(now: Date) { self.now = now }
    }

    func recorder(_ mac: FakeMac, root: URL? = nil, defaults: UserDefaults? = nil) -> ScreenRecorder {
        let defaults = defaults ?? UserDefaults(suiteName: "screen-tests-\(UUID().uuidString)")!
        defaults.set(true, forKey: ScreenRecorder.Keys.isOn)
        let root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("screen-tests-\(UUID().uuidString)")
        let eyes = ScreenEyes(glance: { mac.front }, idle: { mac.idle }, isWatching: { mac.watching }, isTypingSecret: { false },
                              isAllowed: { true }, read: { _ in await mac.words })
        let made = ScreenRecorder(root: root, defaults: defaults, eyes: eyes, isAvailable: false, calendar: { cal }, now: { mac.now })
        made.appleIsAvailable = { false }
        return made
    }

    func run(_ recorder: ScreenRecorder, _ mac: FakeMac, seconds: Int) async {
        for _ in 0..<(seconds / 10) {
            recorder.tick()
            // Lets a reading that was started finish.
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(2))
            mac.now.addTimeInterval(10)
        }
    }

    @Test func recordsReadsAndSurvivesARelaunch() async {
        let mac = FakeMac(now: at(540))
        mac.front = glance("Mail", "(3) Inbox")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("screen-tests-\(UUID().uuidString)")
        let first = recorder(mac, root: root)
        await run(first, mac, seconds: 120)
        first.save()
        #expect(first.status == .recording)
        #expect(first.today.spans.map(\.title) == ["Inbox"])
        #expect(first.today.spans.first?.text == "Words on the page")
        #expect(recorder(mac, root: root).day(date)?.spans == first.today.spans)
    }

    @Test func neverLooksAtPrivateAppsAndForgetsOnesAddedLater() async {
        let mac = FakeMac(now: at(540))
        mac.front = glance("Passwords", "My bank", bundleID: "com.apple.Passwords")
        let recorder = recorder(mac)
        await run(recorder, mac, seconds: 60)
        #expect(recorder.today.spans.allSatisfy { $0.isPrivate && $0.title == nil && $0.text == nil })

        mac.front = glance("Messages", "Priya")
        await run(recorder, mac, seconds: 60)
        #expect(recorder.today.spans.last?.title == "Priya")
        recorder.addPrivateApp(PrivateApp(bundleID: "test.Messages", name: "Messages"))
        #expect(recorder.today.spans.allSatisfy { $0.isPrivate && $0.title == nil && $0.text == nil })
        #expect(recorder.day(date)?.spans.contains { $0.app == "Messages" } == false)
    }

    @Test func aPrivateBrowserWindowIsClearedOnceItShows() async {
        let mac = FakeMac(now: at(540))
        mac.front = glance("Safari", "A private page", window: 7, bundleID: "com.apple.Safari")
        mac.words = ScreenWords(text: "Anything", topLines: ["Private"])
        let recorder = recorder(mac)
        await run(recorder, mac, seconds: 60)
        mac.front?.title = "Another private page"
        await run(recorder, mac, seconds: 60)
        #expect(recorder.today.spans.allSatisfy { $0.isPrivate })
    }

    @Test func aBrowserTitleWaitsUntilTheWindowIsSeenNotToBePrivate() async {
        let mac = FakeMac(now: at(540))
        mac.front = glance("Safari", "Maybe private", window: 7, bundleID: "com.apple.Safari")
        mac.words = nil     // nothing could be read: too quick, Low Power Mode, a password field
        let recorder = recorder(mac)
        await run(recorder, mac, seconds: 120)
        #expect(recorder.today.spans.map(\.app) == ["Safari"])
        #expect(recorder.today.spans.allSatisfy { $0.title == nil })

        mac.words = ScreenWords(text: "An ordinary page", topLines: ["example.com"])
        await run(recorder, mac, seconds: 120)
        #expect(recorder.today.spans.last?.title == "Maybe private")
        // Another window of the same browser starts unproven again.
        mac.words = nil
        mac.front = glance("Safari", "Other window", window: 8, bundleID: "com.apple.Safari")
        await run(recorder, mac, seconds: 60)
        #expect(!recorder.today.spans.contains { $0.title == "Other window" })
    }

    @Test func pausingAndWalkingAwayStopTheClock() async {
        let mac = FakeMac(now: at(540))
        mac.front = glance("Xcode")
        let recorder = recorder(mac)
        await run(recorder, mac, seconds: 60)
        recorder.pauseForAnHour()
        await run(recorder, mac, seconds: 600)
        #expect(recorder.status == .paused)
        #expect(ScreenStats(recorder.today.spans).total == 50)

        recorder.resume()
        #expect(recorder.status == .recording)
        mac.idle = 3600
        recorder.tick()
        #expect(recorder.status == .away)
        mac.watching = true
        recorder.tick()
        #expect(recorder.status == .recording)
    }

    /// A day long enough to write about, recorded and saved.
    func fullDay(_ recorder: ScreenRecorder) {
        recorder.debugSeed(ScreenDay(date: date, spans: [span("Xcode", "App", from: 540, to: 600, text: "code")]))
    }

    @Test func writesTheRecapInTheEveningOnce() async throws {
        let mac = FakeMac(now: at(17 * 60 + 59))
        let recorder = recorder(mac)
        let local = ProviderConfig(kind: .ollama)
        let model = ScriptedProvider(replies: [ScriptedProvider.say(#"{"summary": "You coded.", "automations": []}"#)])
        recorder.providers = { [local] }
        recorder.makeProvider = { _ in model }
        var announced = 0
        recorder.announce = { _ in announced += 1 }
        fullDay(recorder)
        recorder.tick()
        #expect(recorder.writing == nil)
        mac.now = at(18 * 60)
        await run(recorder, mac, seconds: 100)
        #expect(recorder.day(date)?.recap?.summary == "You coded.")
        #expect(announced == 1)
        #expect(model.requests.count == 1)
    }

    @Test func aCloudModelIsOnlyUsedWhenPicked() async {
        let mac = FakeMac(now: at(12 * 60))
        let recorder = recorder(mac)
        let claude = ProviderConfig(kind: .anthropic)
        let info = ProviderInfo(name: "Claude", model: "x", isLocal: false, contextCharacters: 100_000, supportsImages: true, supportsTools: true)
        let model = ScriptedProvider(info: info, replies: [ScriptedProvider.say(#"{"summary": "You coded.", "automations": [{"title": "Automate it"}]}"#)])
        recorder.providers = { [claude] }
        recorder.makeProvider = { _ in model }
        fullDay(recorder)

        await recorder.writeRecap(for: date)?.value
        #expect(model.requests.isEmpty)
        #expect(recorder.problems[date] != nil)

        recorder.choose(.provider(claude.id))
        await recorder.writeRecap(for: date)?.value
        #expect(model.requests.count == 1)
        #expect(recorder.day(date)?.recap?.isLocal == false)

        let idea = recorder.day(date)?.recap?.ideas.first
        recorder.markAdded(idea!.id, on: date)
        #expect(recorder.day(date)?.recap?.ideas.first?.isAdded == true)
    }

    @Test func aLocalModelThatBecomesRemoteNeedsPickingAgain() {
        let mac = FakeMac(now: at(12 * 60))
        let recorder = recorder(mac)
        let config = ProviderConfig(kind: .ollama)
        recorder.providers = { [config] }
        recorder.choose(.provider(config.id))
        guard case .success = recorder.resolveModel() else { Issue.record("a local model needs no extra yes"); return }
        var moved = config
        moved.isLocal = false
        recorder.providers = { [moved] }
        guard case .failure = recorder.resolveModel() else { Issue.record("a remote model must be picked first"); return }
    }

    @Test func deletingWhileItsWrittenStaysDeleted() async {
        let mac = FakeMac(now: at(12 * 60))
        let recorder = recorder(mac)
        recorder.providers = { [ProviderConfig(kind: .ollama)] }
        recorder.makeProvider = { _ in ScriptedProvider(replies: [ScriptedProvider.say(#"{"summary": "You coded."}"#)]) }
        fullDay(recorder)
        let writing = recorder.writeRecap(for: date)
        recorder.deleteDay(date)
        await writing?.value
        #expect(recorder.day(date) == nil)
    }

    @Test func oldDaysKeepTheirTimeAndLoseTheirWords() {
        let mac = FakeMac(now: at(12 * 60))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("screen-tests-\(UUID().uuidString)")
        let recorder = recorder(mac, root: root)
        fullDay(recorder)
        mac.now = cal.date(cal.adding(days: 20, to: date), minutesFromMidnight: 600)
        recorder.tick()
        let old = recorder.day(date)
        #expect(old?.hasDetails == false)
        #expect(old?.spans.first?.app == "Xcode")
        #expect(old?.spans.first?.seconds == 3600)
    }

    @Test func theNotificationSaysNothingAboutWhatWasOnScreen() {
        var day = ScreenDay(date: date, spans: [span("Xcode", "Secret plan", from: 540, to: 600)])
        day.recap = DayRecap(summary: "Secret", ideas: [AutomationIdea(title: "Secret", why: "", how: "")], writtenAt: at(1080), model: "m", isLocal: true, covered: 3600)
        let body = DeskNotifier.recapBody(day)
        #expect(body == "1 hr at the Mac, and 1 thing that could be automated.")
    }

    @Test func theRecapPageMovesByDayButIsNoPartnersPage() {
        let state = AppState(calendar: cal, now: at(600))
        state.show(.recap)
        state.goPrevious()
        #expect(state.selectedDate == cal.adding(days: -1, to: date))
        #expect(state.viewMode == .recap && !state.viewMode.isDated)
    }
}
