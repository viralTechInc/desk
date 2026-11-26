import AppKit
import Foundation
import Observation

/// Unread mail from every connected Gmail account, in one list. Owns the accounts (addresses
/// in UserDefaults, tokens in the Keychain), the local cache, the sync (a full listing once,
/// then Gmail's history log every minute while Desk is active) and the message → project
/// filings. Views read `messages` and `statuses`; everything else is async.
@MainActor
@Observable
final class MailStore {
    typealias SignInFlow = @Sendable (OAuthClientCredentials, [String], String?) async throws -> GoogleOAuth.SignIn

    // MARK: Settings

    /// The owner's Google Cloud OAuth client ("Desktop app"). Pasted into Settings.
    var clientID: String {
        didSet { defaults.set(clientID, forKey: Keys.clientID) }
    }
    /// Its secret, kept in the Keychain (Google issues one even for desktop clients).
    var clientSecret: String {
        didSet { try? tokens.saveSecret(clientSecret.isEmpty ? nil : clientSecret, named: Keys.secretName) }
    }
    /// Ask for `gmail.modify` when connecting, so Desk can mark messages read and label them.
    /// Off = `gmail.readonly`: messages only leave the list once Gmail reports them read.
    var requestModifyScope: Bool {
        didSet { defaults.set(requestModifyScope, forKey: Keys.requestModify) }
    }

    var credentials: OAuthClientCredentials? {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return OAuthClientCredentials(clientID: id, clientSecret: secret.isEmpty ? nil : secret)
    }
    var isConfigured: Bool { credentials != nil }

    // MARK: State

    private(set) var accounts: [MailAccount]
    /// The inbox: unread messages in every account's inbox, newest first.
    private(set) var messages: [MailMessage] = []
    private(set) var statuses: [String: MailAccountStatus] = [:]
    private(set) var isConnecting = false
    private(set) var connectError: String?
    /// The sign-in failure behind `connectError`, when it came from Google (Settings offers the
    /// console page that fixes it).
    private(set) var connectFailure: OAuthError?
    /// Bumped when filings or bodies change (the list itself is observable).
    private(set) var revision = 0

    var isSyncing: Bool { statuses.values.contains { $0.isSyncing } }
    var lastSync: Date? { statuses.values.compactMap(\.lastSync).max() }
    var hasAccounts: Bool { !accounts.isEmpty }

    @ObservationIgnored let cache: MailCache
    @ObservationIgnored private let service: any GmailService
    @ObservationIgnored private let tokens: any TokenStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private let signIn: SignInFlow
    @ObservationIgnored private let revoke: @Sendable (OAuthTokens) async -> Void
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var syncTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// Supplies the projects that still exist, so filings into deleted ones are dropped.
    @ObservationIgnored var projectIDs: (@MainActor () -> Set<UUID>)?

    /// What the list shows. Unread and in the inbox: archived-unread newsletters stay out.
    static let unreadQuery = "is:unread in:inbox"
    static let pollInterval: Duration = .seconds(60)
    /// Read, unfiled messages are forgotten after this long.
    static let keepReadFor: TimeInterval = 30 * 86_400
    static let maxListed = 1000
    static let fetchConcurrency = 6

    enum Keys {
        static let accounts = "mail.accounts"
        static let clientID = "mail.clientID"
        static let requestModify = "mail.requestModifyScope"
        static let secretName = "google-client-secret"
    }

    init(cache: MailCache, service: any GmailService, tokens: any TokenStore, defaults: UserDefaults = .standard,
         now: @escaping @Sendable () -> Date = { Date() },
         openURL: @escaping @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) },
         signIn: @escaping SignInFlow = { credentials, scopes, hint in
             try await GoogleOAuth.signIn(credentials: credentials, scopes: scopes, loginHint: hint) { url in
                 Task { @MainActor in NSWorkspace.shared.open(url) }
             }
         },
         revoke: @escaping @Sendable (OAuthTokens) async -> Void = { await GoogleOAuth.revoke($0) }) {
        self.cache = cache
        self.service = service
        self.tokens = tokens
        self.defaults = defaults
        self.now = now
        self.openURL = openURL
        self.signIn = signIn
        self.revoke = revoke
        clientID = defaults.string(forKey: Keys.clientID) ?? ""
        clientSecret = (try? tokens.secret(named: Keys.secretName)) ?? ""
        requestModifyScope = defaults.object(forKey: Keys.requestModify) as? Bool ?? true
        accounts = Self.loadAccounts(defaults)
        for account in accounts {
            statuses[account.id] = MailAccountStatus(lastSync: try? cache.lastSync(account: account.id),
                                                     unreadCount: (try? cache.inboxCount(account: account.id)) ?? 0)
        }
        reloadMessages()
    }

    // MARK: - Accounts

    /// Google sign-in in the browser, then a first sync. Reconnecting an existing address
    /// replaces its tokens (and upgrades it to read & modify when that is now requested).
    func connectAccount(loginHint: String? = nil) async {
        guard !isConnecting else { return }
        guard let credentials else { connectError = GmailError.notConfigured.errorDescription; return }
        isConnecting = true
        connectError = nil
        connectFailure = nil
        defer { isConnecting = false }
        do {
            let scopes = [requestModifyScope ? GmailScope.modify : GmailScope.readOnly]
            let result = try await signIn(credentials, scopes, loginHint)
            try tokens.save(result.tokens, for: result.email)
            if let i = accounts.firstIndex(where: { $0.id == result.email }) {
                accounts[i].canModify = result.tokens.grantsModify
            } else {
                accounts.append(MailAccount(email: result.email, canModify: result.tokens.grantsModify, addedAt: now(),
                                            colorIndex: nextColorIndex()))
            }
            persistAccounts()
            statuses[result.email] = statuses[result.email] ?? MailAccountStatus()
            // Proves the Gmail API answers for this project and seeds the sync position.
            await sync(accountID: result.email, full: true)
            if let error = statuses[result.email]?.error { connectError = error }
        } catch {
            connectError = Self.describe(error)
            connectFailure = error as? OAuthError
        }
    }

    /// Forgets the account: Google is told to drop the grant, the Keychain item and every
    /// cached message and filing for it go away.
    func disconnect(_ account: MailAccount) async {
        syncTasks[account.id]?.cancel()
        syncTasks[account.id] = nil
        if let t = try? tokens.tokens(for: account.id) { await revoke(t) }
        try? tokens.deleteTokens(for: account.id)
        try? cache.deleteAccount(account.id)
        accounts.removeAll { $0.id == account.id }
        statuses[account.id] = nil
        persistAccounts()
        reloadMessages()
    }

    func account(id: String) -> MailAccount? { accounts.first { $0.id == id } }
    func account(for key: MessageKey) -> MailAccount? { account(id: key.account) }

    // MARK: - Lifecycle

    /// Starts the minute poll (only while Desk is the active app) and a sync on activation.
    func start() {
        guard pollTask == nil else { return }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncAllSoon() }
        })
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, NSApp?.isActive ?? true { await self.syncAll() }
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
    }

    func syncAllSoon() {
        Task { await syncAll() }
    }

    func syncAll() async {
        let ids = accounts.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { await self.sync(accountID: id) }
            }
        }
    }

    /// Syncs one account; a call while a sync runs waits for that one instead of starting another.
    func sync(accountID: String, full: Bool = false) async {
        if let running = syncTasks[accountID] {
            await running.value
            return
        }
        let task = Task { await performSync(accountID, full: full) }
        syncTasks[accountID] = task
        await task.value
        if syncTasks[accountID] == task { syncTasks[accountID] = nil }
    }

    // MARK: - Sync

    private func performSync(_ accountID: String, full: Bool) async {
        guard account(id: accountID) != nil else { return }
        var status = statuses[accountID] ?? MailAccountStatus()
        status.isSyncing = true
        statuses[accountID] = status
        do {
            if !full, let historyID = try cache.historyID(account: accountID) {
                do {
                    try await incrementalSync(accountID, since: historyID)
                } catch GmailError.historyExpired {
                    try await fullSync(accountID)
                }
            } else {
                try await fullSync(accountID)
            }
            try cache.setLastSync(now(), account: accountID)
            try cache.prune(fetchedBefore: now().addingTimeInterval(-Self.keepReadFor))
            if let projects = projectIDs?() { try cache.pruneFilings(keeping: projects) }
            status.error = nil
        } catch is CancellationError {
        } catch GmailError.cancelled {
        } catch {
            status.error = Self.describe(error)
        }
        guard account(id: accountID) != nil else { return } // disconnected meanwhile
        status.isSyncing = false
        status.lastSync = try? cache.lastSync(account: accountID)
        statuses[accountID] = status
        reloadMessages()
    }

    /// Lists every unread inbox message, fetches the ones the cache lacks, drops the ones Gmail
    /// no longer lists, and records the history position from before the listing (so changes
    /// during the listing are replayed, never missed).
    private func fullSync(_ account: String) async throws {
        let profile = try await service.profile(account: account)
        var ids: [String] = []
        var pageToken: String?
        repeat {
            let page = try await service.listMessageIDs(account: account, query: Self.unreadQuery, pageToken: pageToken)
            ids += (page.messages ?? []).map(\.id)
            pageToken = page.nextPageToken
        } while pageToken != nil && ids.count < Self.maxListed
        let known = try cache.inboxIDs(account: account)
        let fetched = try await fetchMetadata(account: account, ids: ids.filter { !known.contains($0) })
        try cache.upsert(fetched.messages, now: now())
        try cache.dropFromInbox(account: account, except: Set(ids))
        try cache.setHistoryID(profile.historyId, account: account)
    }

    /// Replays Gmail's history since the last position: touched messages are refetched (their
    /// labels decide whether they stay in the list), deleted ones removed.
    private func incrementalSync(_ account: String, since start: String) async throws {
        var added = Set<String>()
        var removedOnly = Set<String>()
        var deleted = Set<String>()
        var latest = start
        var pageToken: String?
        repeat {
            let page = try await service.history(account: account, since: start, pageToken: pageToken)
            for record in page.history ?? [] {
                deleted.formUnion(record.deletedIDs)
                added.formUnion((record.messagesAdded ?? []).map(\.message.id))
                added.formUnion((record.labelsAdded ?? []).map(\.message.id))
                removedOnly.formUnion((record.labelsRemoved ?? []).map(\.message.id))
            }
            if let id = page.historyId { latest = id }
            pageToken = page.nextPageToken
        } while pageToken != nil
        added.subtract(deleted)
        removedOnly.subtract(deleted)
        removedOnly.subtract(added)
        for id in deleted { try cache.delete(MessageKey(account: account, id: id)) }
        // A message we never had that only lost labels can't enter the list; skip the fetch.
        let toFetch = Array(added) + removedOnly.filter { (try? cache.message(MessageKey(account: account, id: $0))) != nil }
        let fetched = try await fetchMetadata(account: account, ids: toFetch)
        try cache.upsert(fetched.messages, now: now())
        for id in fetched.missing { try cache.delete(MessageKey(account: account, id: id)) }
        try cache.setHistoryID(latest, account: account)
    }

    /// Metadata for many messages, a few at a time. Vanished messages come back in `missing`.
    private func fetchMetadata(account: String, ids: [String]) async throws -> (messages: [MailMessage], missing: [String]) {
        var messages: [MailMessage] = []
        var missing: [String] = []
        let service = self.service
        var start = 0
        while start < ids.count {
            let chunk = Array(ids[start..<min(start + Self.fetchConcurrency, ids.count)])
            start += chunk.count
            try await withThrowingTaskGroup(of: (String, GmailMessageResource?).self) { group in
                for id in chunk {
                    group.addTask {
                        do { return (id, try await service.message(account: account, id: id, format: .metadata)) }
                        catch GmailError.notFound { return (id, nil) }
                    }
                }
                for try await (id, resource) in group {
                    if let resource, let message = MailMessage(resource: resource, account: account) {
                        messages.append(message)
                    } else {
                        missing.append(id)
                    }
                }
            }
        }
        return (messages, missing)
    }

    // MARK: - Reading

    /// The message's body, from the cache or fetched (and cached) now.
    func body(for key: MessageKey) async throws -> MailBody {
        if let cached = try cache.body(for: key) { return cached }
        let resource = try await service.message(account: key.account, id: key.id, format: .full)
        let payload = resource.payload
        let body = await Task.detached(priority: .userInitiated) { MIMEParser.body(from: payload) }.value
        try cache.setBody(body, for: key, now: now())
        revision &+= 1
        return body
    }

    /// The reader shows a message: with modify access it is marked read in Gmail (and leaves
    /// the list); read-only accounts wait for Gmail to report it read.
    func didOpen(_ key: MessageKey) async {
        guard let account = account(for: key), account.canModify,
              let message = try? cache.message(key), message.isUnread else { return }
        await setRead(true, key)
    }

    func setRead(_ read: Bool, _ key: MessageKey) async {
        guard let account = account(for: key), account.canModify, let message = try? cache.message(key) else { return }
        let before = message.labels
        var labels = before
        if read { labels.remove(GmailLabelID.unread) } else { labels.insert(GmailLabelID.unread) }
        guard labels != before else { return }
        try? cache.setLabels(labels, for: key)
        reloadMessages()
        do {
            let updated = try await service.modify(account: key.account, id: key.id,
                                                   add: read ? [] : [GmailLabelID.unread], remove: read ? [GmailLabelID.unread] : [])
            try? cache.setLabels(Set(updated.labelIds ?? []), for: key)
        } catch {
            try? cache.setLabels(before, for: key)
            setError(Self.describe(error), for: key.account)
        }
        reloadMessages()
    }

    /// The cached list form of a message, in the list or not.
    func message(_ key: MessageKey) -> MailMessage? { try? cache.message(key) }

    // MARK: - Filing into projects

    /// Links the message to a project. With modify access the Gmail label `Desk/<title>` is
    /// added too (created on first use); the link itself is local and survives either way.
    func file(_ key: MessageKey, into project: UUID, titled title: String) async {
        try? cache.file(key, into: project, now: now())
        revision &+= 1
        guard let account = account(for: key), account.canModify else { return }
        do {
            let labelID = try await labelID(for: account.id, projectTitle: title)
            _ = try await service.modify(account: key.account, id: key.id, add: [labelID], remove: [])
        } catch {
            setError(Self.describe(error), for: key.account)
        }
    }

    func unfile(_ key: MessageKey, from project: UUID, titled title: String) async {
        try? cache.unfile(key, from: project)
        revision &+= 1
        guard let account = account(for: key), account.canModify,
              let labelID = try? cache.labelID(account: account.id, name: Self.labelName(forProjectTitle: title)) else { return }
        _ = try? await service.modify(account: key.account, id: key.id, add: [], remove: [labelID])
    }

    func projects(for key: MessageKey) -> [UUID] { (try? cache.projects(for: key)) ?? [] }
    func filedMessages(in project: UUID) -> [MailMessage] { (try? cache.filedMessages(in: project)) ?? [] }

    /// `Desk/<project title>`; a slash in the title would nest another level in Gmail.
    static func labelName(forProjectTitle title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        if t.isEmpty { t = "Untitled project" }
        return "Desk/\(t.prefix(80))"
    }

    private func labelID(for account: String, projectTitle: String) async throws -> String {
        let name = Self.labelName(forProjectTitle: projectTitle)
        if let id = try cache.labelID(account: account, name: name) { return id }
        let labels = try await service.labels(account: account)
        if let existing = labels.first(where: { $0.name == name }) {
            try cache.setLabelID(existing.id, account: account, name: name)
            return existing.id
        }
        if !labels.contains(where: { $0.name == "Desk" }) {
            _ = try await service.createLabel(account: account, name: "Desk")
        }
        let created = try await service.createLabel(account: account, name: name)
        try cache.setLabelID(created.id, account: account, name: name)
        return created.id
    }

    // MARK: - Gmail on the web

    /// The thread in Gmail, in the right account. Replying happens there for now.
    func gmailURL(for message: MailMessage) -> URL {
        URL(string: "https://mail.google.com/mail/u/\(message.account)/#all/\(message.threadID)")!
    }

    func openInGmail(_ message: MailMessage) { openURL(gmailURL(for: message)) }

    // MARK: - Search

    func search(_ text: String) -> [MailMessage] { (try? cache.search(text)) ?? [] }

    // MARK: - Internals

    private func reloadMessages() {
        messages = (try? cache.inboxMessages()) ?? []
        for account in accounts {
            statuses[account.id, default: MailAccountStatus()].unreadCount = (try? cache.inboxCount(account: account.id)) ?? 0
        }
        revision &+= 1
    }

    private func setError(_ message: String, for account: String) {
        statuses[account, default: MailAccountStatus()].error = message
    }

    private func nextColorIndex() -> Int {
        let used = Set(accounts.map(\.colorIndex))
        return (0...).first { !used.contains($0) } ?? accounts.count
    }

    private func persistAccounts() { Self.writeAccounts(accounts, to: defaults) }

    static func writeAccounts(_ accounts: [MailAccount], to defaults: UserDefaults) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        defaults.set(try? encoder.encode(accounts), forKey: Keys.accounts)
    }

    private static func loadAccounts(_ defaults: UserDefaults) -> [MailAccount] {
        guard let data = defaults.data(forKey: Keys.accounts) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([MailAccount].self, from: data)) ?? []
    }

    static func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
