import Foundation

// desk-mcp gives an AI the planner without ever opening Desk's own database. It joins the
// "Sync my devices" folder as one more device: it reads every device's file and merges
// them with the same `SyncEngine` the apps use, and an edit is written to a file of its
// own, which the Mac and the iPhone then merge like any other device's.
//
// Nothing is kept in memory between two tool calls. Each call reads the folder again, and
// each edit runs under a file lock, so several AI clients can run the tool at once and
// still be one device.

struct ToolError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// MARK: - Where things live

struct Paths {
    /// The tool's own folder: its side of the sync, the edit log and the settings.
    let home: URL
    /// The sync folder, once one is set.
    let folder: URL?

    static func resolve() -> Paths {
        let env = ProcessInfo.processInfo.environment
        let home: URL
        if let custom = env["DESK_MCP_HOME"], !custom.isEmpty {
            home = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("desk-mcp", isDirectory: true)
        }
        var folder: URL?
        if let custom = env["DESK_SYNC_FOLDER"], !custom.isEmpty {
            folder = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        } else if let data = try? Data(contentsOf: home.appendingPathComponent("config.json")),
                  let config = try? JSONDecoder().decode(Config.self, from: data) {
            folder = URL(fileURLWithPath: config.folder, isDirectory: true)
        }
        return Paths(home: home, folder: folder?.standardizedFileURL)
    }

    struct Config: Codable {
        var folder: String
    }

    var configURL: URL { home.appendingPathComponent("config.json") }
    var lockURL: URL { home.appendingPathComponent("lock") }

    /// One identity and one log per sync folder: pointing the tool at another folder must
    /// never carry one planner's records into the other.
    private func perFolder(_ name: String, _ ext: String) -> URL {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in (folder?.path ?? "").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return home.appendingPathComponent("\(name)-\(String(hash, radix: 16)).\(ext)")
    }

    var stateURL: URL { perFolder("state", "json") }
    var logURL: URL { perFolder("edits", "jsonl") }

    func saveConfig(folder: URL) throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try JSONEncoder().encode(Config(folder: folder.path)).write(to: configURL, options: .atomic)
    }
}

// MARK: - The edit log

/// A register's value in a form that can be written down (`SyncValue` itself is not Codable).
struct LoggedValue: Codable {
    struct Place: Codable {
        var folderID: UUID?
        var sortOrder: Int
    }

    var block: BlockRecord?
    var rule: RuleRecord?
    var override: OverrideRecord?
    var folder: FolderRecord?
    var project: Date?
    var place: Place?
    var text: String?
    var lines: [String]?
    var task: TaskItem?
    var order: [UUID]?
    var day: LocalDate?
    var review: WeekReview?
    var habit: HabitRecord?
    var check: HabitCheck?

    init(_ value: SyncValue) {
        switch value {
        case .block(let r): block = r
        case .rule(let r): rule = r
        case .override(let r): override = r
        case .folder(let r): folder = r
        case .project(let createdAt): project = createdAt
        case .place(let p): place = Place(folderID: p.folderID, sortOrder: p.sortOrder)
        case .text(let s): text = s
        case .lines(let l): lines = l
        case .task(let t): task = t
        case .order(let o): order = o
        case .day(let d): day = d
        case .review(let r): review = r
        case .habit(let h): habit = h
        case .check(let c): check = c
        }
    }

    var value: SyncValue? {
        if let block { return .block(block) }
        if let rule { return .rule(rule) }
        if let override { return .override(override) }
        if let folder { return .folder(folder) }
        if let project { return .project(createdAt: project) }
        if let place { return .place(ProjectPlace(folderID: place.folderID, sortOrder: place.sortOrder)) }
        if let text { return .text(text) }
        if let lines { return .lines(lines) }
        if let task { return .task(task) }
        if let order { return .order(order) }
        if let day { return .day(day) }
        if let review { return .review(review) }
        if let habit { return .habit(habit) }
        if let check { return .check(check) }
        return nil
    }
}

/// One edit the AI made: what it was asked to do and every register it changed, so the
/// edit can be read back and undone.
struct EditEntry: Codable {
    struct Change: Codable {
        var key: String
        var before: LoggedValue?
        var after: LoggedValue?
    }

    var id: String
    var at: Date
    var tool: String
    var summary: String
    var changes: [Change]
    /// Set on the entry an undo writes: the edit it took back.
    var undoes: String?
}

enum EditLog {
    static func read(_ url: URL) -> [EditEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = SyncDocument.decoder()
        return text.split(separator: "\n").compactMap { try? decoder.decode(EditEntry.self, from: Data($0.utf8)) }
    }

    static func append(_ entry: EditEntry, to url: URL) throws {
        var line = try SyncDocument.encoder().encode(entry)
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url, options: .atomic)
        }
    }
}

// MARK: - One tool call's view of the planner

/// The merged planner as one tool call sees it. Read tools look at `doc`; edit tools change
/// it, and `Planner.edit` turns the difference into this device's next write.
@MainActor
final class Session {
    var doc: BackupDocument
    let replica: SyncReplica
    let peers: [SyncDocument]
    /// Device files iCloud has not brought down yet.
    let waiting: Int
    let problem: String?
    let now: Date
    let calendar: DeskCalendar
    let paths: Paths
    /// What the edit did, in a few words, for the log.
    var summary = ""
    /// Set by an undo: the register values to go back to, and the edit being undone.
    var undoing: String?

    init(doc: BackupDocument, replica: SyncReplica, peers: [SyncDocument], waiting: Int, problem: String?,
         now: Date, calendar: DeskCalendar, paths: Paths) {
        self.doc = doc
        self.replica = replica
        self.peers = peers
        self.waiting = waiting
        self.problem = problem
        self.now = now
        self.calendar = calendar
        self.paths = paths
    }

    var today: LocalDate { calendar.today(now: now) }

    var warning: String? {
        if let problem { return problem }
        if waiting > 0 {
            return "\(waiting) device file\(waiting == 1 ? " is" : "s are") still downloading from iCloud, so this may not be the latest planner. Try again in a moment."
        }
        if peers.isEmpty { return "No Desk device has put a file in the sync folder yet. Turn on Sync my devices in Desk." }
        return nil
    }
}

@MainActor
enum Planner {
    static let deviceName: String = {
        let custom = ProcessInfo.processInfo.environment["DESK_MCP_NAME"] ?? ""
        return custom.isEmpty ? "Desk AI" : custom
    }()

    /// Whole seconds: Desk stores some times to the second, and a time that came back
    /// rounded would look like an edit.
    static func currentTime() -> Date {
        Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    }

    private static func folder(_ paths: Paths) throws -> URL {
        guard let folder = paths.folder else {
            throw ToolError("No sync folder is set. Run `desk-mcp setup <folder>` with the folder chosen in Desk under Settings → Sharing → Sync my devices.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ToolError("The sync folder \(folder.path) can’t be opened. Check that it exists and that this app may read it.")
        }
        return folder
    }

    /// Reads this device's remembered state and every other device's file, and merges them.
    private static func load(_ paths: Paths, now: Date) throws -> Session {
        let folder = try folder(paths)
        var replica = SyncReplica()
        if let data = try? Data(contentsOf: paths.stateURL) {
            // A state file that cannot be read must stop the edit: starting over as a new
            // device is safe, but only when nothing was remembered.
            replica = SyncReplica(try SyncDocument.decode(data))
        }
        let scan = SyncFolder.scan(folder, ownFileName: SyncDocument.fileName(deviceID: replica.deviceID), cache: [:])
        var newest: [String: SyncDocument] = [:]
        for file in scan.entries.values.map(\.file) where file.deviceID != replica.deviceID {
            if let existing = newest[file.deviceID], existing.updatedAt >= file.updatedAt { continue }
            newest[file.deviceID] = file
        }
        let peers = newest.values.sorted { $0.deviceID < $1.deviceID }
        for peer in peers { replica.merge(SyncReplica(peer)) }
        replica.prune(now: now)

        // The week starts on whatever day the planner's own week pages start on.
        var calendar = DeskCalendar()
        let zone = calendar.timeZone.identifier
        let doc = replica.settle(now: now, timeZone: zone)
        var starts: [Weekday: Int] = [:]
        for week in doc.weeks { starts[calendar.weekday(of: week.weekStart), default: 0] += 1 }
        if let usual = starts.max(by: { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) })?.key {
            calendar.firstWeekday = usual
        }
        return Session(doc: doc, replica: replica, peers: peers, waiting: scan.waiting, problem: scan.problem,
                       now: now, calendar: calendar, paths: paths)
    }

    /// Runs a read tool. Writes nothing, anywhere.
    static func read<T>(_ paths: Paths, _ body: (Session) throws -> T) throws -> T {
        try body(try load(paths, now: currentTime()))
    }

    /// Runs an edit tool: `body` changes `session.doc`, and whatever differs afterwards is
    /// stamped as this device's write, logged, remembered and published to the folder.
    /// Returns the tool's result and the log entry (nil when nothing changed).
    static func edit<T>(_ paths: Paths, tool: String, _ body: (Session) throws -> T) throws -> (result: T, entry: EditEntry?) {
        let folder = try folder(paths)
        try FileManager.default.createDirectory(at: paths.home, withIntermediateDirectories: true)
        let lock = open(paths.lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw ToolError("Couldn’t lock \(paths.home.path).") }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw ToolError("Couldn’t lock \(paths.home.path).") }
        defer { flock(lock, LOCK_UN) }

        let now = currentTime()
        let session = try load(paths, now: now)
        let result = try body(session)

        var replica = session.replica
        let before = replica.values
        guard replica.absorb(session.doc, now: now) else { return (result, nil) }
        let after = replica.values
        let changes = Set(before.keys).union(after.keys).sorted().compactMap { key -> EditEntry.Change? in
            guard before[key] != after[key] else { return nil }
            return EditEntry.Change(key: key, before: before[key].map(LoggedValue.init), after: after[key].map(LoggedValue.init))
        }
        let entry = EditEntry(id: "e" + String(UUID().uuidString.prefix(8)).lowercased(), at: now, tool: tool,
                              summary: session.summary, changes: changes, undoes: session.undoing)

        // Remembered first, then published: if the folder cannot be written, the edit is
        // not lost and goes out with the next one.
        let zone = session.calendar.timeZone.identifier
        let file = replica.file(name: deviceName, now: now, timeZone: zone)
        let data = try SyncDocument.encoder().encode(file)
        try data.write(to: paths.stateURL, options: .atomic)
        try EditLog.append(entry, to: paths.logURL)
        let name = SyncDocument.fileName(deviceID: replica.deviceID)
        if let failure = SyncFolder.apply(SyncFolder.Batch(files: [SyncFolder.Outgoing(path: name, data: data)]), in: folder) {
            throw ToolError("The edit was saved on this Mac but couldn’t be written to the sync folder (\(failure)). It will go out with the next edit.")
        }
        return (result, entry)
    }
}
