import SwiftUI
import SwiftData

/// Wires the store, settings, navigation state and actions together once per launch.
@MainActor
final class AppModel {
    let store: PlannerStore
    let settings: AppSettings
    let appState: AppState
    let actions: AppActions
    let shortcuts: ShortcutMonitor
    let calendarService: CalendarService
    let sharing: SharingService
    let sync: DeviceSync
    let feed: ScheduleFeed
    let mail: MailStore
    let voice: VoiceController
    let assistant: AssistantModel
    let screen: ScreenRecorder
    /// The assistant that checks by itself and asks Yes or No.
    let nudges: NudgeCenter
    private let notifier: DeskNotifier?
    /// The Chat page's conversation: its own access and picked items, the same models.
    let chat: AssistantModel
    /// What Desk knows about its owner, for the Memory page.
    let memory: MemoryModel
    let startupError: String?

    init() {
        let settings = AppSettings()
        let calendar = DeskCalendar(firstWeekday: settings.firstWeekday)
        var startupError: String?
        let container: ModelContainer
        do {
            container = try DeskSchema.container()
        } catch {
            startupError = "Desk couldn't open its data file (\(error.localizedDescription)). Running without saving — export a backup of anything you type."
            container = try! DeskSchema.container(inMemory: true)
        }
        let store = PlannerStore(container: container, calendar: calendar)
        let appState = AppState(calendar: calendar)
        let actions = AppActions(store: store, appState: appState, settings: settings)
        self.store = store
        self.settings = settings
        self.appState = appState
        self.actions = actions
        self.shortcuts = ShortcutMonitor(appState: appState, actions: actions)
        self.calendarService = CalendarService()
        // Sharing and "Sync my devices" work on the real planner only: never on a scratch store
        // or while hosting unit tests (both share this app's preferences, chosen folders
        // included), and never on the in-memory fallback, whose emptiness would otherwise
        // replace what the partner and the other devices see.
        let storeURL = try? DeskSchema.storeURL()
        let isRealPlanner = startupError == nil && storeURL != nil && !DeskSchema.isScratchStore && !DeskSchema.isHostingTests
        var shareFolder: URL?
        var shareDefaults = UserDefaults.standard
        #if DEBUG
        // Scripted runs point at a plain folder instead of a remembered bookmark, with their
        // own preferences so two scratch instances get distinct identities and the real
        // app's sharing settings are never touched.
        let env = ProcessInfo.processInfo.environment
        if let path = env["DESK_SHARE_FOLDER"], !path.isEmpty {
            shareFolder = URL(fileURLWithPath: path, isDirectory: true)
            let name = env["DESK_SHARE_NAME"] ?? "scratch"
            shareDefaults = UserDefaults(suiteName: "com.desk.planner.scratch-share-\(name)") ?? .standard
            shareDefaults.set(name, forKey: SharingService.Keys.displayName)
        }
        #endif
        self.sharing = SharingService(store: store, defaults: shareDefaults, folderOverride: shareFolder, isAvailable: isRealPlanner)
        var syncFolder: URL?
        var syncDefaults = UserDefaults.standard
        #if DEBUG
        // Scripted runs name a plain folder and get their own identity, like sharing above.
        if let path = env["DESK_SYNC_FOLDER"], !path.isEmpty {
            syncFolder = URL(fileURLWithPath: path, isDirectory: true)
            let name = env["DESK_SYNC_NAME"] ?? "scratch"
            syncDefaults = UserDefaults(suiteName: "com.desk.planner.scratch-sync-\(name)") ?? .standard
            syncDefaults.set(name, forKey: DeviceSync.Keys.deviceName)
        }
        #endif
        self.sync = DeviceSync(
            store: store, defaults: syncDefaults,
            stateURL: storeURL.map(DeviceSync.stateURL(besideStore:)),
            backupsURL: storeURL.map(DeviceSync.backupsURL(besideStore:)),
            folderOverride: syncFolder, defaultName: Host.current().localizedName ?? "Mac",
            isAvailable: isRealPlanner || (startupError == nil && storeURL != nil && syncFolder != nil))
        self.feed = ScheduleFeed(store: store, calendarService: calendarService, appState: appState)
        #if DEBUG
        // DESK_FAKE_MAIL=1: two sample accounts from an in-memory Gmail, no network.
        self.mail = env["DESK_FAKE_MAIL"] == "1" ? Self.fakeMailStore() : Self.liveMailStore()
        #else
        self.mail = Self.liveMailStore()
        #endif
        self.voice = VoiceController(store: store, settings: settings, appState: appState, calendarService: calendarService)
        self.assistant = AssistantModel(store: store)
        self.chat = AssistantModel(store: store, chatKey: "chat")
        let library = LibraryWorkspace(root: DeskAssistant.defaultLibraryURL())
        // Facts from the “About me” note of earlier versions; the note stays if this fails.
        try? MemoryStore(root: library.root).adoptNote(of: library)
        self.memory = MemoryModel(store: MemoryStore(root: library.root))
        chat.mail = mail
        // The screen recap only records beside the real planner. Scripted runs and tests get
        // their own folder and preferences, and never look at the screen.
        let recapDefaults = isRealPlanner ? UserDefaults.standard : UserDefaults(suiteName: "ca.viraltech.desk.scratch-screen") ?? .standard
        let recapHome = (isRealPlanner ? storeURL?.deletingLastPathComponent() : nil)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("screen-\(UUID().uuidString)", isDirectory: true)
        self.screen = ScreenRecorder(root: recapHome.appendingPathComponent("Screen Recap", isDirectory: true), defaults: recapDefaults,
                                     isAvailable: isRealPlanner, calendar: { [appState] in appState.calendar })
        self.nudges = NudgeCenter(desk: NudgeDesk(store: store), root: recapHome.appendingPathComponent("Suggestions", isDirectory: true),
                                  defaults: recapDefaults, isAvailable: isRealPlanner)
        self.notifier = isRealPlanner ? DeskNotifier() : nil
        self.startupError = startupError
        // The meeting copilot talks to the model chosen on the Chat page.
        voice.copilotProvider = { [chat] in
            chat.reloadProviders()
            return chat.selected.map(chat.makeProvider)
        }
        screen.providers = { [chat] in
            chat.reloadProviders()
            return chat.providers
        }
        screen.makeProvider = { [chat] in chat.makeProvider($0) }
        screen.announce = { [notifier] in notifier?.post($0) }
        connectNudges(library: library)
        if isRealPlanner {
            screen.start()
            nudges.start()
        }
        // Every meeting has a page in Projects › Meetings, older recordings included.
        if startupError == nil { store.fileUnfiledMeetings() }
        // Filings into projects that were deleted are dropped on the next mail sync.
        mail.projectIDs = { [store] in
            var ids = Set(store.projectRecords(in: nil).map(\.id))
            for folder in store.folderRecords() { ids.formUnion(store.projectRecords(in: folder.id).map(\.id)) }
            return ids
        }
        // Calendar events ride along in the shared file and follow calendar changes.
        sharing.eventProvider = { [calendarService, appState] range in
            calendarService.events(in: range, calendar: appState.calendar)
        }
        calendarService.onChange = { [sharing] in sharing.schedulePublish() }
        shortcuts.install()
        mail.start()
        // Dictation keys from any app. Not while hosting unit tests (the owner's own Desk listens too).
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            voice.applyShortcutSetting()
        }
        #if DEBUG
        DebugHooks.install(model: self)
        #endif
    }

    /// What the background check reads and can do, and how its questions reach the person.
    private func connectNudges(library: LibraryWorkspace) {
        let desk = nudges.desk
        desk.events = { [calendarService, appState] in calendarService.events(in: $0, calendar: appState.calendar) }
        desk.mail = mail
        desk.refreshMail = { [mail] in await mail.syncAll() }
        desk.facts = { (try? MemoryStore(root: library.root).facts()) ?? [] }
        desk.screenDay = { [screen] in screen.day($0) }
        desk.markIdea = { [screen] in screen.markAdded($0.id, on: $0.date) }
        nudges.providers = screen.providers
        nudges.makeProvider = screen.makeProvider
        nudges.recapMayGoTo = { [screen] in screen.mayGoTo($0) }
        nudges.askToNotify = { [notifier] in notifier?.askPermission() }
        nudges.announce = { [notifier, weak nudges] nudge in
            guard let nudges else { return }
            notifier?.post(nudge, question: nudges.question(nudge))
        }
        nudges.withdraw = { [notifier] in notifier?.withdraw($0) }
        func bring(_ mode: ViewMode) -> () -> Void {
            { [appState] in
                appState.goToToday()
                appState.show(mode)
            }
        }
        notifier?.openRecap = bring(.recap)
        notifier?.openNudges = bring(.nudges)
        notifier?.answer = { [weak nudges] in nudges?.answer($0, yes: $1) }
    }

    /// Gmail through the owner's OAuth client, tokens in the Keychain, cache beside the planner.
    private static func liveMailStore() -> MailStore {
        let tokens = KeychainTokenStore()
        let defaults = UserDefaults.standard
        let path = (try? DeskSchema.storeURL()).map { MailCache.url(besidePlannerStore: $0).path(percentEncoded: false) }
        let cache = (try? MailCache(path: path ?? ":memory:")) ?? (try! MailCache.inMemory())
        let client = GmailAPIClient(tokenStore: tokens, credentials: {
            // Read live, so a client ID pasted after launch is used without a restart.
            guard let id = UserDefaults.standard.string(forKey: MailStore.Keys.clientID)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            return OAuthClientCredentials(clientID: id, clientSecret: try? tokens.secret(named: MailStore.Keys.secretName))
        })
        return MailStore(cache: cache, service: client, tokens: tokens, defaults: defaults)
    }

    #if DEBUG
    private static func fakeMailStore() -> MailStore {
        let demo = FakeGmailService.demo()
        let service = FakeGmailService(mailboxes: demo.mailboxes)
        let tokens = MemoryTokenStore()
        let suite = "ca.viraltech.desk.fake-mail"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set("fake-client.apps.googleusercontent.com", forKey: MailStore.Keys.clientID)
        let fakeTokens = OAuthTokens(accessToken: "fake", refreshToken: "fake", expiresAt: .distantFuture, scopes: [GmailScope.modify])
        var accounts: [MailAccount] = []
        for (i, email) in demo.accounts.enumerated() {
            try? tokens.save(fakeTokens, for: email)
            accounts.append(MailAccount(email: email, canModify: true, addedAt: Date(), colorIndex: i))
        }
        MailStore.writeAccounts(accounts, to: defaults)
        let path = (try? DeskSchema.storeURL()).map { MailCache.url(besidePlannerStore: $0).path(percentEncoded: false) }
        if let path { try? FileManager.default.removeItem(atPath: path) }
        let cache = (try? MailCache(path: path ?? ":memory:")) ?? (try! MailCache.inMemory())
        return MailStore(cache: cache, service: service, tokens: tokens, defaults: defaults,
                         signIn: { _, scopes, hint in
                             let email = hint ?? "another@example.com"
                             await service.addAccount(email)
                             return GoogleOAuth.SignIn(email: email, tokens: OAuthTokens(accessToken: "fake", refreshToken: "fake",
                                                                                          expiresAt: .distantFuture, scopes: Set(scopes)))
                         },
                         revoke: { _ in })
    }
    #endif

    func attach(window: NSWindow) {
        shortcuts.window = window
        actions.window = window
        #if DEBUG
        // UI tests pin the window size so layout-dependent coordinates are deterministic.
        if let spec = ProcessInfo.processInfo.environment["DESK_WINDOW_SIZE"], !didApplyWindowSize,
           let x = spec.firstIndex(of: "x"), let w = Double(spec[..<x]), let h = Double(spec[spec.index(after: x)...]) {
            didApplyWindowSize = true
            window.setContentSize(NSSize(width: w, height: h))
            window.center()
        }
        #endif
    }

    private var didApplyWindowSize = false
}

@main
struct DeskApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Desk", id: "main") {
            RootView()
                .environment(model.appState)
                .environment(model.store)
                .environment(model.settings)
                .environment(model.actions)
                .environment(model.calendarService)
                .environment(model.sharing)
                .environment(model.sync)
                .environment(model.mail)
                .environment(model.voice)
                .environment(model.chat)
                .environment(model.memory)
                .environment(model.screen)
                .environment(model.nudges)
                .frame(minWidth: 760, minHeight: 540)
                .onAppear {
                    if let err = model.startupError {
                        model.appState.alert = .init(title: "Data unavailable", message: err)
                    }
                }
                .background(WindowReader { window in model.attach(window: window) })
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { DeskCommands(model: model) }

        // The assistant: Claude, ChatGPT or a local model, working on the library and Projects.
        Window("Assistant", id: "assistant") {
            AssistantView(model: model.assistant)
                .frame(minWidth: 420, minHeight: 480)
        }
        .defaultSize(width: 560, height: 720)
        .keyboardShortcut("a", modifiers: [.command, .shift])

        Settings {
            SettingsView()
                .environment(model.settings)
                .environment(model.actions)
                .environment(model.store)
                .environment(model.appState)
                .environment(model.calendarService)
                .environment(model.sharing)
                .environment(model.sync)
                .environment(model.mail)
                .environment(model.voice)
                .environment(model.chat)
                .environment(model.screen)
                .environment(model.nudges)
        }

        MenuBarExtra {
            MenuBarContent()
                .environment(model.feed)
                .environment(model.appState)
                .environment(model.store)
                .environment(model.calendarService)
                .environment(model.screen)
                .environment(model.nudges)
        } label: {
            MenuBarLabel()
                .environment(model.feed)
                .environment(model.store)
                .environment(model.calendarService)
        }
        .menuBarExtraStyle(.window)
    }
}

extension AppActions: Observable {}
