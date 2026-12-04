import Foundation
import Observation

/// "Sync my devices": keeps the same planner on every device of one person through a
/// folder they can all reach, typically one in iCloud Drive. No server and no account.
///
/// Each device keeps one file there, `sync-<device>.desksync.json`: its records plus what
/// `SyncEngine` needs to merge them. A device only ever writes its own file, so the folder's
/// own sync never has two writers on one file, and it merges every other device's file into
/// its planner. Reading and writing happen off the main thread, through `NSFileCoordinator`.
///
/// Partner sharing (`<name>.desk.json`, read-only) is a different thing with different
/// files: nothing here reads those, and no Desk shows a sync file as a partner.
@MainActor
@Observable
final class DeviceSync {
    /// Another device of the same person, as last read from the folder.
    struct Device: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let updatedAt: Date
        let summary: String
    }

    /// What the folder holds, shown before the first merge so a wrong folder is caught.
    struct JoinPreview: Sendable, Equatable {
        let folderName: String
        let devices: [Device]
        /// Files iCloud has not downloaded yet.
        let waiting: Int
    }

    /// False where sync must never run: scratch stores, the demo, and a planner that
    /// could not be opened (running on memory).
    let isAvailable: Bool

    private(set) var folderURL: URL?
    private(set) var isOn = false
    private(set) var pendingJoin: JoinPreview?
    private(set) var devices: [Device] = []
    private(set) var lastSynced: Date?
    private(set) var lastError: String?
    /// Files in the folder that iCloud is still downloading.
    private(set) var waiting = 0
    /// Where the most recent automatic backup went.
    private(set) var lastBackup: URL?

    /// How this device is named in the others' lists.
    var deviceName: String {
        didSet {
            guard deviceName != oldValue else { return }
            defaults.set(deviceName, forKey: Keys.deviceName)
            noteLocalChange()
        }
    }

    var deviceID: String { replica.deviceID }
    var ownFileName: String { SyncDocument.fileName(deviceID: replica.deviceID) }

    enum Keys {
        static let bookmark = "sync.folderBookmark"
        static let deviceName = "sync.deviceName"
        static let enabled = "sync.enabled"
    }

    /// A merge that would remove more records than this saves a backup first.
    static let largeRemoval = 20
    /// An empty planner where sync remembers at least this many registers means the planner
    /// file was lost, not that everything was deleted by hand: start over as a new device.
    static let lostStoreThreshold = 20
    static let backupsKept = 10

    @ObservationIgnored private unowned let store: PlannerStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let stateURL: URL?
    @ObservationIgnored private let backupsURL: URL?
    @ObservationIgnored private let usesBookmark: Bool
    @ObservationIgnored private let watches: Bool
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var replica: SyncReplica
    @ObservationIgnored private var cache: [String: SyncFolder.Entry] = [:]
    @ObservationIgnored private var scopedURL: URL?
    @ObservationIgnored private var localDirty = true
    @ObservationIgnored private var retry = false
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var published: Data?
    @ObservationIgnored private var publishing: Data?
    @ObservationIgnored private var statePersisted = false
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: (any DispatchSourceFileSystemObject)?

    #if os(macOS)
    private static let bookmarkCreation: URL.BookmarkCreationOptions = .withSecurityScope
    private static let bookmarkResolution: URL.BookmarkResolutionOptions = .withSecurityScope
    #else
    private static let bookmarkCreation: URL.BookmarkCreationOptions = []
    private static let bookmarkResolution: URL.BookmarkResolutionOptions = []
    #endif

    /// - Parameters:
    ///   - stateURL: where this device remembers its side of the sync between launches
    ///     (kept beside the planner file, so a different planner never inherits it).
    ///   - backupsURL: where the automatic backups go.
    ///   - folderOverride: tests and scripted runs sync through this plain folder at once,
    ///     with no bookmark and no confirmation.
    ///   - watches: false in unit tests, which run each pass themselves.
    init(store: PlannerStore, defaults: UserDefaults = .standard, stateURL: URL?, backupsURL: URL?,
         folderOverride: URL? = nil, defaultName: String, isAvailable: Bool = true, watches: Bool = true,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.defaults = defaults
        self.stateURL = stateURL
        self.backupsURL = backupsURL
        self.isAvailable = isAvailable
        self.now = now
        self.watches = watches
        usesBookmark = folderOverride == nil
        let saved = defaults.string(forKey: Keys.deviceName) ?? ""
        deviceName = saved.isEmpty ? defaultName : saved
        if isAvailable, let stateURL, let data = try? Data(contentsOf: stateURL), let file = try? SyncDocument.decode(data) {
            replica = SyncReplica(file)
            statePersisted = true
        } else {
            replica = SyncReplica()
        }
        guard isAvailable else { return }
        if let folderOverride {
            folderURL = folderOverride
            start()
        } else if defaults.bool(forKey: Keys.enabled), let data = defaults.data(forKey: Keys.bookmark) {
            resolveBookmark(data)
        }
    }

    /// The files the planner's own folder holds for sync, beside the planner file.
    static func stateURL(besideStore store: URL) -> URL {
        store.deletingLastPathComponent().appendingPathComponent("Desk.sync-state.json")
    }

    static func backupsURL(besideStore store: URL) -> URL {
        store.deletingLastPathComponent().appendingPathComponent("Sync Backups", isDirectory: true)
    }

    // MARK: Folder

    /// The folder picked in the open panel (Mac) or the Files sheet (iPhone). Sync does not
    /// start yet when the folder already holds other devices: `pendingJoin` says what is
    /// there and `confirmJoin()` starts the merge.
    func chooseFolder(_ url: URL) {
        guard isAvailable else { return }
        // Moving to another folder: this device's file does not stay behind in the old one.
        if isOn, let old = folderURL, old != url { _ = SyncFolder.apply(SyncFolder.Batch(removing: [ownFileName]), in: old) }
        pendingJoin = nil
        leaveFolder()
        let scoped = url.startAccessingSecurityScopedResource()
        if usesBookmark {
            do {
                let data = try url.bookmarkData(options: Self.bookmarkCreation, includingResourceValuesForKeys: nil, relativeTo: nil)
                defaults.set(data, forKey: Keys.bookmark)
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                lastError = "Couldn’t keep access to that folder: \(error.localizedDescription)"
                return
            }
        }
        scopedURL = scoped ? url : nil
        folderURL = url
        lastError = nil
        let own = ownFileName, known = replica.mergedWith, me = replica.deviceID
        Task { [weak self] in
            let scan = await Task.detached(priority: .userInitiated) { SyncFolder.scan(url, ownFileName: own, cache: [:]) }.value
            guard let self, self.folderURL == url, !self.isOn else { return }
            let others = Self.newestPerDevice(scan.entries.values.map(\.file), except: me)
            let strangers = others.filter { !known.contains($0.deviceID) }
            if strangers.isEmpty && scan.waiting == 0 {
                self.start()
            } else {
                self.pendingJoin = JoinPreview(folderName: url.lastPathComponent, devices: strangers.map(Self.device), waiting: scan.waiting)
            }
        }
    }

    /// Goes ahead with the merge `pendingJoin` described.
    func confirmJoin() {
        guard pendingJoin != nil, folderURL != nil else { return }
        pendingJoin = nil
        start()
    }

    func cancelJoin() {
        pendingJoin = nil
        leaveFolder()
        defaults.removeObject(forKey: Keys.bookmark)
    }

    /// Turns sync off on this device and takes its file out of the folder. The planner
    /// stays as it is, here and on the other devices. What this device knows about the sync
    /// is kept, so turning it on again later continues instead of starting over.
    func stop() {
        if isOn, let folderURL { _ = SyncFolder.apply(SyncFolder.Batch(removing: [ownFileName]), in: folderURL) }
        pendingJoin = nil
        leaveFolder()
        defaults.removeObject(forKey: Keys.bookmark)
        defaults.set(false, forKey: Keys.enabled)
        lastError = nil
        lastSynced = nil
    }

    private func leaveFolder() {
        watcher?.cancel()
        watcher = nil
        pollTask?.cancel()
        pollTask = nil
        syncTask?.cancel()
        syncTask = nil
        if let scopedURL { scopedURL.stopAccessingSecurityScopedResource() }
        scopedURL = nil
        folderURL = nil
        isOn = false
        devices = []
        cache = [:]
        waiting = 0
        published = nil
    }

    private func resolveBookmark(_ data: Data) {
        var stale = false
        do {
            let url = try URL(resolvingBookmarkData: data, options: Self.bookmarkResolution, relativeTo: nil, bookmarkDataIsStale: &stale)
            let scoped = url.startAccessingSecurityScopedResource()
            #if os(macOS)
            guard scoped else {
                lastError = "macOS didn’t allow access to the sync folder. Choose it again."
                return
            }
            #endif
            if stale, let fresh = try? url.bookmarkData(options: Self.bookmarkCreation, includingResourceValuesForKeys: nil, relativeTo: nil) {
                defaults.set(fresh, forKey: Keys.bookmark)
            }
            scopedURL = scoped ? url : nil
            folderURL = url
            start()
        } catch {
            lastError = "The sync folder can’t be opened any more (\(error.localizedDescription)). Choose it again."
        }
    }

    private func start() {
        guard folderURL != nil else { return }
        isOn = true
        if usesBookmark { defaults.set(true, forKey: Keys.enabled) }
        localDirty = true
        guard watches else { return }
        startWatching()
        syncSoon(after: .milliseconds(100))
    }

    // MARK: When to sync

    /// Call after the planner saved: publishes the change shortly, coalescing bursts of typing.
    func noteLocalChange() {
        guard isOn else { return }
        localDirty = true
        syncSoon(after: .seconds(1.5))
    }

    /// Call when the app comes forward or the folder changed.
    func syncSoon(after delay: Duration = .milliseconds(300)) {
        guard isOn else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.syncNow()
        }
    }

    /// One full pass: read the other devices' files, merge, write this device's file.
    func syncNow() async {
        guard isOn, let folder = folderURL else { return }
        if isSyncing {
            again = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            again = false
            let own = ownFileName, cached = cache
            let scan = await Task.detached(priority: .utility) { SyncFolder.scan(folder, ownFileName: own, cache: cached) }.value
            guard isOn, folderURL == folder else { return }
            guard scan.changed || localDirty || retry || !scan.ownFilePresent else {
                waiting = scan.waiting
                if let problem = scan.problem { lastError = problem }
                continue
            }
            guard let batch = process(scan) else { continue }
            let mine = generation
            let failure = await Task.detached(priority: .utility) { SyncFolder.apply(batch, in: folder) }.value
            finishPublishing(failure, current: mine == generation)
        } while again && isOn
    }

    /// The same pass on the calling thread, for tests, scripted runs and quitting. Without
    /// `readPeers` it only writes this device's file (nothing is read, so it cannot wait on iCloud).
    func syncBlocking(readPeers: Bool = true) {
        guard isOn, let folder = folderURL else { return }
        let scan = readPeers ? SyncFolder.scan(folder, ownFileName: ownFileName, cache: cache) : nil
        guard let batch = process(scan) else { return }
        finishPublishing(SyncFolder.apply(batch, in: folder), current: true)
    }

    private func finishPublishing(_ failure: String?, current: Bool) {
        if let failure {
            lastError = "Couldn’t write to the sync folder: \(failure)"
            retry = true
        } else if current {
            if let publishing { published = publishing }
        } else {
            // A newer pass wrote meanwhile and this older write may have landed after it.
            published = nil
            again = true
        }
        publishing = nil
    }

    // MARK: One pass

    /// Records local changes, merges what `scan` found and applies the result to the planner.
    /// Returns what to write into the folder, if anything.
    private func process(_ scan: SyncFolder.Scan?) -> SyncFolder.Batch? {
        generation &+= 1
        localDirty = false
        retry = false
        let time = now()
        let zone = store.calendar.timeZone.identifier
        var batch = SyncFolder.Batch()
        var problem = scan?.problem

        store.flush()
        let local = store.syncDocument()
        var next = replica
        var stateChanged = false
        if local.syncValues().values.isEmpty, next.values.count >= Self.lostStoreThreshold {
            // The planner is empty but sync remembers a full one: the planner file was lost
            // or replaced. Passing that on as "everything was deleted" would empty the other
            // devices, so this device starts over under a new identity and merges back in.
            batch.removing.append(ownFileName)
            next = SyncReplica()
            published = nil
            stateChanged = true
        }
        if next.absorb(local, now: time) { stateChanged = true }

        if let scan {
            cache = scan.entries
            waiting = scan.waiting
            let peers = Self.newestPerDevice(scan.entries.values.map(\.file), except: next.deviceID)
            devices = peers.map(Self.device).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            let strangers = peers.filter { !next.mergedWith.contains($0.deviceID) }

            var merged = next
            var mergedChanged = false
            for peer in peers {
                if merged.merge(SyncReplica(peer)) { mergedChanged = true }
            }
            if merged.prune(now: time) { mergedChanged = true }
            if mergedChanged {
                let target = merged.settle(now: time, timeZone: zone)
                let touchesPlanner = !local.hasSameContent(as: target)
                var safe = true
                if touchesPlanner, !strangers.isEmpty || merged.removals(from: local) > Self.largeRemoval {
                    // First merge with a device, or a merge that removes a lot: keep a way back.
                    do {
                        let (name, data) = try saveBackup(at: time)
                        batch.files.append(SyncFolder.Outgoing(path: "Backups/\(name)", data: data))
                    } catch {
                        safe = false
                        retry = true
                        problem = "Couldn’t save a backup before merging, so nothing was merged: \(error.localizedDescription)"
                    }
                }
                if safe {
                    if touchesPlanner {
                        store.applySync(target)
                        // Whatever the planner made of it is what this device now holds.
                        merged.absorb(store.syncDocument(), now: time)
                    }
                    next = merged
                    stateChanged = true
                }
            }
        }

        replica = next
        if stateChanged || !statePersisted { persistState(at: time, zone: zone) }

        // Publish when the content changed since the last write (the timestamps alone never count).
        var file = next.file(name: deviceName, now: time, timeZone: zone)
        var probe = file
        probe.updatedAt = Date(timeIntervalSince1970: 0)
        probe.document.exportedAt = probe.updatedAt
        if let fingerprint = try? SyncDocument.encoder().encode(probe), fingerprint != published || scan?.ownFilePresent == false {
            file.updatedAt = time
            if let data = try? SyncDocument.encoder().encode(file) {
                batch.files.append(SyncFolder.Outgoing(path: ownFileName, data: data))
                publishing = fingerprint
            }
        }
        lastError = problem
        if problem == nil, scan != nil { lastSynced = time }
        return batch.isEmpty ? nil : batch
    }

    private func persistState(at time: Date, zone: String) {
        guard var url = stateURL else { return }
        do {
            let data = try SyncDocument.encoder().encode(replica.file(name: deviceName, now: time, timeZone: zone))
            try data.write(to: url, options: .atomic)
            // A phone or Mac restored from a backup must not come back as the same device:
            // two devices sharing one identity would each ignore the other's changes.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            statePersisted = true
        } catch {
            lastError = "Couldn’t save the sync state: \(error.localizedDescription)"
        }
    }

    /// Writes a full backup (the same file Export Backup makes) beside the planner, and
    /// returns it so a copy can go into the sync folder.
    private func saveBackup(at time: Date) throws -> (name: String, data: Data) {
        let data = try store.exportBackup()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let name = "Desk before sync \(formatter.string(from: time)) \(deviceID).json"
        if let backupsURL {
            let fm = FileManager.default
            try fm.createDirectory(at: backupsURL, withIntermediateDirectories: true)
            let url = backupsURL.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            lastBackup = url
            let old = ((try? fm.contentsOfDirectory(at: backupsURL, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .dropFirst(Self.backupsKept)
            for url in old { try? fm.removeItem(at: url) }
        }
        return (name, data)
    }

    private static func newestPerDevice(_ files: [SyncDocument], except own: String) -> [SyncDocument] {
        var newest: [String: SyncDocument] = [:]
        for file in files where file.deviceID != own {
            if let existing = newest[file.deviceID], existing.updatedAt >= file.updatedAt { continue }
            newest[file.deviceID] = file
        }
        return newest.values.sorted { $0.deviceID < $1.deviceID }
    }

    private static func device(_ file: SyncDocument) -> Device {
        let name = file.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return Device(id: file.deviceID, name: name.isEmpty ? "Another device" : name, updatedAt: file.updatedAt,
                      summary: file.document.summary)
    }

    // MARK: Watching

    private func startWatching() {
        guard let folderURL, watcher == nil else { return }
        let fd = open(folderURL.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .attrib], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.syncSoon(after: .milliseconds(500)) }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watcher = source
        }
        // The folder's own sync does not always announce what it brings in.
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                await self?.syncNow()
            }
        }
    }
}

// MARK: - The folder

/// Reading and writing the sync folder. Nothing here touches the planner, so it runs off
/// the main thread; every read and write goes through a file coordinator, as iCloud Drive
/// and the Files app expect.
enum SyncFolder {
    /// Another device's file as last read, with the modification date it had then.
    struct Entry: Sendable {
        var modified: Date
        var file: SyncDocument
    }

    struct Scan: Sendable {
        /// The other devices' files, by file name.
        var entries: [String: Entry] = [:]
        var ownFilePresent = false
        /// Whether anything differs from the cache passed in.
        var changed = false
        /// Files iCloud has not downloaded yet (a download was requested).
        var waiting = 0
        var problem: String?
    }

    struct Outgoing: Sendable {
        /// Relative to the folder; may name one subfolder.
        var path: String
        var data: Data
    }

    struct Batch: Sendable {
        var files: [Outgoing] = []
        var removing: [String] = []
        var isEmpty: Bool { files.isEmpty && removing.isEmpty }
    }

    /// Reads every sync file except this device's own. Files whose modification date matches
    /// `cache` are not read again; files iCloud has not brought down yet are requested and
    /// counted in `waiting`, to be picked up on a later pass.
    static func scan(_ folder: URL, ownFileName: String, cache: [String: Entry]) -> Scan {
        var scan = Scan()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: []) else {
            scan.problem = "Couldn’t read the sync folder."
            scan.entries = cache
            return scan
        }
        for url in items {
            var name = url.lastPathComponent
            // An iCloud placeholder for a file that is not on this device: ".<name>.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                guard SyncDocument.isSyncFile(name), name != ownFileName else { continue }
                try? fm.startDownloadingUbiquitousItem(at: url)
                scan.waiting += 1
                if let known = cache[name] { scan.entries[name] = known }
                continue
            }
            guard SyncDocument.isSyncFile(name) else { continue }
            if name == ownFileName {
                scan.ownFilePresent = true
                continue
            }
            let values = try? url.resourceValues(forKeys: keys)
            if let status = values?.ubiquitousItemDownloadingStatus, status != .current {
                try? fm.startDownloadingUbiquitousItem(at: url)
                if status == .notDownloaded {
                    // Reading it now would block until the download ends.
                    scan.waiting += 1
                    if let known = cache[name] { scan.entries[name] = known }
                    continue
                }
            }
            let modified = values?.contentModificationDate ?? .distantPast
            if let known = cache[name], known.modified == modified {
                scan.entries[name] = known
                continue
            }
            do {
                scan.entries[name] = Entry(modified: modified, file: try SyncDocument.decode(try read(url)))
                scan.changed = true
            } catch let error as SyncFileError {
                scan.problem = error.localizedDescription
                if let known = cache[name] { scan.entries[name] = known }
            } catch {
                // Half-arrived: keep the last good copy and look again on the next pass.
                scan.waiting += 1
                if let known = cache[name] { scan.entries[name] = known }
            }
        }
        if Set(scan.entries.keys) != Set(cache.keys) { scan.changed = true }
        return scan
    }

    /// Writes and removes files in the folder. Returns what went wrong, if anything.
    static func apply(_ batch: Batch, in folder: URL) -> String? {
        let fm = FileManager.default
        var failure: String?
        for name in batch.removing {
            let url = folder.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            var coordinationError: NSError?
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { target in
                try? fm.removeItem(at: target)
            }
        }
        for file in batch.files {
            let url = folder.appendingPathComponent(file.path)
            do {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try write(file.data, to: url)
            } catch {
                // The device's own file is what matters; a failed backup copy is not fatal
                // (the backup beside the planner was already written).
                if !file.path.contains("/") { failure = error.localizedDescription }
            }
        }
        return failure
    }

    static func read(_ url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            result = Result { try Data(contentsOf: source) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    static func write(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var failure: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) } catch { failure = error }
        }
        if let coordinationError { throw coordinationError }
        if let failure { throw failure }
    }
}
