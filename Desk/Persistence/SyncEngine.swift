import Foundation

// The merge engine behind "Sync my devices". Pure values, no files and no store, so it is
// compiled into both apps and tested on its own.
//
// The planner is seen as a flat map of small registers, each holding one value:
//
//   block:<id>, rule:<id>, override:<rule>:<day>, folder:<id>,
//   habit:<id>                                                   one whole record each
//   page:<day>/priorities, /brainDump, /order, /task:<id>,
//              /habit:<id>                                       a daily page, field by field
//   week:<day>/intentions, /brainDump, /carried, /review, /order, /task:<id>
//   project:<id> (it exists), /title, /notes, /place, /order, /task:<id>
//
// Every register carries a stamp: when it was last written, by which device, and that
// device's write counter. Each device also remembers the highest counter it has seen from
// every other device (`seen`). Together they tell an edit made *after* seeing the other
// side's value (it simply wins, whatever the clocks say) from two edits made without
// knowing of each other (the later clock wins; for free text both are kept).
//
// A register that has a stamp but no value is a tombstone: the record, field or task was
// deleted or emptied. Tombstones travel like any other write and are dropped after
// `SyncReplica.tombstoneLifetime`.

// MARK: - Stamps

/// When a register was last written, by which device, in which of that device's batches.
struct SyncStamp: Hashable, Comparable, Codable, Sendable {
    /// Milliseconds since 1970, by the writing device's clock (never earlier than the
    /// stamp it replaced).
    var ms: Int64
    var device: String
    var seq: Int

    init(ms: Int64, device: String, seq: Int) {
        self.ms = ms
        self.device = device
        self.seq = seq
    }

    var time: Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    static func < (a: SyncStamp, b: SyncStamp) -> Bool {
        (a.ms, a.device, a.seq) < (b.ms, b.device, b.seq)
    }

    // One short string per stamp keeps the files small: "1764842400123.3fa9c2d41b07.57".
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let parts = try container.decode(String.self).split(separator: ".")
        guard parts.count == 3, let ms = Int64(parts[0]), let seq = Int(parts[2]) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a sync stamp")
        }
        self.init(ms: ms, device: String(parts[1]), seq: seq)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode("\(ms).\(device).\(seq)")
    }
}

// MARK: - Values

/// Where a project sits in the sidebar.
struct ProjectPlace: Hashable, Sendable {
    var folderID: UUID?
    var sortOrder: Int
}

/// What one register holds.
enum SyncValue: Hashable, Sendable {
    case block(BlockRecord)
    case rule(RuleRecord)
    case override(OverrideRecord)
    case folder(FolderRecord)
    /// A project exists (its text and place are separate registers).
    case project(createdAt: Date)
    case place(ProjectPlace)
    case text(String)
    case lines([String])
    case task(TaskItem)
    /// The order of a task list, by task id.
    case order([UUID])
    case day(LocalDate)
    case review(WeekReview)
    /// One thing on the "Every day" list.
    case habit(HabitRecord)
    /// A habit ticked off on a day (its register is gone while it isn't).
    case check(HabitCheck)
}

enum SyncKey {
    static func block(_ id: UUID) -> String { "block:\(id.uuidString)" }
    static func rule(_ id: UUID) -> String { "rule:\(id.uuidString)" }
    static func folder(_ id: UUID) -> String { "folder:\(id.uuidString)" }
    static func habit(_ id: UUID) -> String { "habit:\(id.uuidString)" }
    static func project(_ id: UUID) -> String { "project:\(id.uuidString)" }
    static func page(_ date: LocalDate) -> String { "page:\(date.key)" }
    static func week(_ weekStart: LocalDate) -> String { "week:\(weekStart.key)" }
    /// Two devices that each change the same occurrence make two overrides with different
    /// ids; keyed by what they override, they meet in one register.
    static func override(rule: UUID, original: LocalDate) -> String { "override:\(rule.uuidString):\(original.key)" }
    static func task(_ id: UUID, in record: String) -> String { "\(record)/task:\(id.uuidString)" }

    /// "page:20261204/brainDump" → ("page:20261204", "brainDump"); a whole-record key has no field.
    static func split(_ key: String) -> (record: String, field: String) {
        guard let slash = key.firstIndex(of: "/") else { return (key, "") }
        return (String(key[..<slash]), String(key[key.index(after: slash)...]))
    }

    static func kind(of record: String) -> Substring {
        record.prefix { $0 != ":" }
    }

    /// The part after "kind:".
    static func name(of record: String) -> Substring {
        record.drop { $0 != ":" }.dropFirst()
    }
}

// MARK: - Document ↔ registers

extension BackupDocument {
    /// The planner as registers, plus when each record says it was last edited (the best
    /// clock reading there is for a change the engine has not stamped yet). Meeting
    /// transcripts are left out: they never sync.
    func syncValues() -> (values: [String: SyncValue], edited: [String: Date]) {
        var values: [String: SyncValue] = [:]
        var edited: [String: Date] = [:]

        func addTasks(_ tasks: [TaskItem], under record: String) {
            guard !tasks.isEmpty else { return }
            for task in tasks { values[SyncKey.task(task.id, in: record)] = .task(task) }
            values["\(record)/order"] = .order(tasks.map(\.id))
        }
        func addLines(_ lines: [String], as key: String) {
            if lines.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { values[key] = .lines(lines) }
        }
        func addText(_ text: String, as key: String) {
            if !text.isEmpty { values[key] = .text(text) }
        }

        for page in pages {
            let record = SyncKey.page(page.date)
            edited[record] = page.updatedAt
            addLines(page.priorities, as: "\(record)/priorities")
            addText(page.brainDump, as: "\(record)/brainDump")
            addTasks(page.tasks, under: record)
            for check in page.habits { values["\(record)/habit:\(check.id.uuidString)"] = .check(check) }
        }
        for habit in habits {
            values[SyncKey.habit(habit.id)] = .habit(habit)
            edited[SyncKey.habit(habit.id)] = habit.updatedAt
        }
        for week in weeks {
            let record = SyncKey.week(week.weekStart)
            edited[record] = week.updatedAt
            addLines(week.intentions, as: "\(record)/intentions")
            addText(week.brainDump, as: "\(record)/brainDump")
            if let carried = week.carriedFrom { values["\(record)/carried"] = .day(carried) }
            if let review = week.review, !review.isEmpty { values["\(record)/review"] = .review(review) }
            addTasks(week.tasks, under: record)
        }
        for block in blocks {
            values[SyncKey.block(block.id)] = .block(block)
            edited[SyncKey.block(block.id)] = block.updatedAt
        }
        for rule in rules {
            values[SyncKey.rule(rule.id)] = .rule(rule)
            edited[SyncKey.rule(rule.id)] = rule.updatedAt
        }
        // What cannot stand on its own is not part of the planner: an override whose routine
        // is gone, a project's place in a folder that no longer exists.
        let ruleIDs = Set(rules.map(\.id)), folderIDs = Set(folders.map(\.id))
        for override in overrides where ruleIDs.contains(override.ruleID) {
            let key = SyncKey.override(rule: override.ruleID, original: override.originalDate)
            values[key] = .override(override)
            edited[key] = override.updatedAt
        }
        for folder in folders {
            values[SyncKey.folder(folder.id)] = .folder(folder)
            edited[SyncKey.folder(folder.id)] = folder.updatedAt
        }
        for project in projects {
            let record = SyncKey.project(project.id)
            edited[record] = project.updatedAt
            values[record] = .project(createdAt: project.createdAt)
            let folder = project.folderID.flatMap { folderIDs.contains($0) ? $0 : nil }
            values["\(record)/place"] = .place(ProjectPlace(folderID: folder, sortOrder: project.sortOrder))
            addText(project.title, as: "\(record)/title")
            addText(project.notes, as: "\(record)/notes")
            addTasks(project.tasks, under: record)
        }
        return (values, edited)
    }

    /// The planner a set of registers describes. Always the same document for the same
    /// registers, whichever device builds it. Leaves out what cannot stand on its own: an
    /// override whose routine is gone, the text of a deleted project, a folder that no
    /// longer exists as a project's place.
    static func assembling(values: [String: SyncValue], stamps: [String: SyncStamp],
                           exportedAt: Date, timeZone: String) -> BackupDocument {
        var fields: [String: [String: SyncValue]] = [:]
        for (key, value) in values {
            let (record, field) = SyncKey.split(key)
            fields[record, default: [:]][field] = value
        }
        // A page has no times of its own in the registers: it was made when its oldest
        // register was written and changed when its newest was.
        var span: [String: (lo: Int64, hi: Int64)] = [:]
        for (key, stamp) in stamps {
            let record = SyncKey.split(key).record
            let s = span[record] ?? (stamp.ms, stamp.ms)
            span[record] = (min(s.lo, stamp.ms), max(s.hi, stamp.ms))
        }
        func created(_ record: String) -> Date { Date(timeIntervalSince1970: Double(span[record]?.lo ?? 0) / 1000) }
        func updated(_ record: String) -> Date { Date(timeIntervalSince1970: Double(span[record]?.hi ?? 0) / 1000) }

        func text(_ value: SyncValue?) -> String {
            if case .text(let s)? = value { return s }
            return ""
        }
        func lines(_ value: SyncValue?) -> [String] {
            if case .lines(let l)? = value { return l }
            return []
        }
        /// The list in its stored order; tasks the order does not know (added on another
        /// device meanwhile) follow, oldest first.
        func tasks(_ f: [String: SyncValue], record: String) -> [TaskItem] {
            var alive: [UUID: TaskItem] = [:]
            for (field, value) in f {
                if case .task(let task) = value, field.hasPrefix("task:") { alive[task.id] = task }
            }
            guard !alive.isEmpty else { return [] }
            var result: [TaskItem] = []
            if case .order(let ids)? = f["order"] {
                for id in ids { if let task = alive.removeValue(forKey: id) { result.append(task) } }
            }
            let rest = alive.values.sorted { a, b in
                let sa = stamps[SyncKey.task(a.id, in: record)], sb = stamps[SyncKey.task(b.id, in: record)]
                if let sa, let sb, sa != sb { return sa < sb }
                return a.id.uuidString < b.id.uuidString
            }
            return result + rest
        }

        let ruleIDs = Set(values.values.compactMap { value -> UUID? in
            if case .rule(let r) = value { return r.id }
            return nil
        })
        let folderIDs = Set(values.values.compactMap { value -> UUID? in
            if case .folder(let f) = value { return f.id }
            return nil
        })

        var doc = BackupDocument(exportedAt: exportedAt, timeZone: timeZone, pages: [], weeks: [], blocks: [], rules: [], overrides: [])
        for (record, f) in fields {
            switch SyncKey.kind(of: record) {
            case "block":
                if case .block(let r)? = f[""] { doc.blocks.append(r) }
            case "rule":
                if case .rule(let r)? = f[""] { doc.rules.append(r) }
            case "override":
                if case .override(let r)? = f[""], ruleIDs.contains(r.ruleID) { doc.overrides.append(r) }
            case "folder":
                if case .folder(let r)? = f[""] { doc.folders.append(r) }
            case "habit":
                if case .habit(let r)? = f[""] { doc.habits.append(r) }
            case "page":
                guard let date = Int(SyncKey.name(of: record)).flatMap(LocalDate.init(key:)) else { continue }
                let checks = f.compactMap { field, value -> HabitCheck? in
                    guard field.hasPrefix("habit:"), case .check(let c) = value else { return nil }
                    return c
                }.sorted { ($0.doneAt, $0.id.uuidString) < ($1.doneAt, $1.id.uuidString) }
                doc.pages.append(PageRecord(date: date, priorities: lines(f["priorities"]), brainDump: text(f["brainDump"]),
                                            tasks: tasks(f, record: record), habits: checks,
                                            createdAt: created(record), updatedAt: updated(record)))
            case "week":
                guard let start = Int(SyncKey.name(of: record)).flatMap(LocalDate.init(key:)) else { continue }
                var carried: LocalDate?
                if case .day(let d)? = f["carried"] { carried = d }
                var review: WeekReview?
                if case .review(let r)? = f["review"] { review = r }
                doc.weeks.append(WeekRecord(weekStart: start, intentions: lines(f["intentions"]), brainDump: text(f["brainDump"]),
                                            tasks: tasks(f, record: record), carriedFrom: carried, review: review,
                                            updatedAt: updated(record)))
            case "project":
                guard case .project(let createdAt)? = f[""], let id = UUID(uuidString: String(SyncKey.name(of: record))) else { continue }
                var place = ProjectPlace(folderID: nil, sortOrder: 0)
                if case .place(let p)? = f["place"] { place = p }
                if let folder = place.folderID, !folderIDs.contains(folder) { place.folderID = nil }
                doc.projects.append(ProjectRecord(id: id, folderID: place.folderID, title: text(f["title"]), notes: text(f["notes"]),
                                                  tasks: tasks(f, record: record), sortOrder: place.sortOrder,
                                                  createdAt: createdAt, updatedAt: updated(record)))
            default:
                continue
            }
        }
        doc.pages.sort { $0.date < $1.date }
        doc.weeks.sort { $0.weekStart < $1.weekStart }
        doc.blocks.sort { ($0.date.key, $0.startMinutes, $0.id.uuidString) < ($1.date.key, $1.startMinutes, $1.id.uuidString) }
        doc.rules.sort { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        doc.overrides.sort { ($0.originalDate.key, $0.id.uuidString) < ($1.originalDate.key, $1.id.uuidString) }
        doc.folders.sort { ($0.sortOrder, $0.createdAt, $0.id.uuidString) < ($1.sortOrder, $1.createdAt, $1.id.uuidString) }
        doc.projects.sort { ($0.sortOrder, $0.createdAt, $0.id.uuidString) < ($1.sortOrder, $1.createdAt, $1.id.uuidString) }
        doc.habits = DailyChecklist.sorted(doc.habits)
        return doc
    }

    /// The same planner, whatever its records' bookkeeping times say: what sync compares
    /// before touching the store. (A page's times are derived, never synced.)
    func hasSameContent(as other: BackupDocument) -> Bool {
        syncValues().values == other.syncValues().values
    }
}

// MARK: - The file a device publishes

/// One device's planner as it sits in the sync folder: its records, a stamp for every
/// register (stamps without a record are tombstones) and what it has seen of the others.
struct SyncDocument: Codable, Sendable {
    var app = "Desk"
    var kind = "sync"
    var format = SyncDocument.currentFormat
    var deviceID: String
    var deviceName: String
    var updatedAt: Date
    /// Highest write counter seen from each device, this one included.
    var seen: [String: Int]
    var stamps: [String: SyncStamp]
    /// The other devices this one has merged at least once.
    var mergedWith: [String] = []
    var document: BackupDocument

    static let currentFormat = 1
    static let fileSuffix = ".desksync.json"

    static func fileName(deviceID: String) -> String { "sync-\(deviceID)\(fileSuffix)" }

    static func isSyncFile(_ name: String) -> Bool { name.hasSuffix(fileSuffix) && !name.hasPrefix(".") }

    // Dates are written as plain numbers, not ISO text: a record must come back exactly as
    // it left, or it would look edited every time a file is read.
    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .deferredToDate
        return e
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .deferredToDate
        return d
    }

    /// Reads a file, refusing anything that is not a sync file this version understands.
    static func decode(_ data: Data) throws -> SyncDocument {
        let file = try decoder().decode(SyncDocument.self, from: data)
        guard file.app == "Desk", file.kind == "sync" else { throw SyncFileError.notASyncFile }
        guard file.format <= currentFormat, file.document.version <= DeskSchema.backupVersion else {
            throw SyncFileError.newerVersion(file.deviceName)
        }
        return file
    }
}

enum SyncFileError: LocalizedError {
    case notASyncFile
    case newerVersion(String)

    var errorDescription: String? {
        switch self {
        case .notASyncFile: "That file is not a Desk sync file."
        case .newerVersion(let name): "“\(name)” runs a newer version of Desk. Update Desk on this device to sync with it."
        }
    }
}

// MARK: - A device's view of the planner

/// One device's registers. `absorb` records what changed on this device; `merge` joins in
/// another device's registers. Merging is the same in any order and any number of times,
/// which is what lets every device read every other device's file whenever it likes.
struct SyncReplica: Sendable {
    var deviceID: String
    var seen: [String: Int] = [:]
    var values: [String: SyncValue] = [:]
    var stamps: [String: SyncStamp] = [:]
    var mergedWith: Set<String> = []

    /// How long a deletion is remembered. A device that stays away longer may keep showing
    /// what was deleted elsewhere.
    static let tombstoneLifetime: TimeInterval = 180 * 86_400
    /// A week has exactly this many intentions (`WeekPageEditor.rows`).
    static let intentionRows = 3

    /// Twelve hex digits: short enough for a file name, never containing the "." stamps use.
    static func newDeviceID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }

    init(deviceID: String = SyncReplica.newDeviceID()) {
        self.deviceID = deviceID
    }

    init(_ file: SyncDocument) {
        deviceID = file.deviceID
        seen = file.seen
        stamps = file.stamps
        mergedWith = Set(file.mergedWith)
        let exploded = file.document.syncValues()
        values = exploded.values
        // A record without a stamp should not happen; treat it as that device's latest write.
        for key in values.keys where stamps[key] == nil {
            let edited = exploded.edited[SyncKey.split(key).record] ?? file.updatedAt
            stamps[key] = SyncStamp(ms: SyncStamp.milliseconds(edited), device: deviceID, seq: seen[deviceID] ?? 1)
        }
    }

    var isEmpty: Bool { values.isEmpty }

    func document(now: Date, timeZone: String) -> BackupDocument {
        BackupDocument.assembling(values: values, stamps: stamps, exportedAt: now, timeZone: timeZone)
    }

    func file(name: String, now: Date, timeZone: String) -> SyncDocument {
        SyncDocument(deviceID: deviceID, deviceName: name, updatedAt: now, seen: seen, stamps: stamps,
                     mergedWith: mergedWith.sorted(), document: document(now: now, timeZone: timeZone))
    }

    // MARK: Local changes

    /// Records what changed on this device since the last call: every register whose value
    /// differs from `document` gets a new stamp, and what is gone becomes a tombstone.
    /// Returns whether anything changed.
    @discardableResult
    mutating func absorb(_ document: BackupDocument, now: Date) -> Bool {
        let (current, edited) = document.syncValues()
        var changed: [String] = []
        for (key, value) in current where values[key] != value { changed.append(key) }
        for key in values.keys where current[key] == nil { changed.append(key) }
        guard !changed.isEmpty else { return false }

        let seq = (seen[deviceID] ?? 0) + 1
        seen[deviceID] = seq
        let nowMS = SyncStamp.milliseconds(now)
        for key in changed {
            // The record's own "last edited" is closer to the truth than the moment sync
            // noticed; a deletion leaves nothing to read, so it is stamped now.
            var ms = nowMS
            if current[key] != nil, let at = edited[SyncKey.split(key).record] { ms = SyncStamp.milliseconds(at) }
            // Never earlier than what it replaces: a slow clock must not send an edit into the past.
            if let previous = stamps[key] { ms = max(ms, previous.ms + 1) }
            stamps[key] = SyncStamp(ms: ms, device: deviceID, seq: seq)
            values[key] = current[key]
        }
        return true
    }

    // MARK: Merging

    /// Joins another device's registers into this one. Returns whether anything changed here.
    @discardableResult
    mutating func merge(_ other: SyncReplica) -> Bool {
        var changed = false
        var mergedSeq: Int?
        for (key, theirs) in other.stamps {
            let theirValue = other.values[key]
            guard let mine = stamps[key] else {
                // Nothing here. If that write was already seen, it was a deletion whose
                // tombstone has since been dropped: it stays deleted.
                if (seen[theirs.device] ?? 0) >= theirs.seq { continue }
                stamps[key] = theirs
                values[key] = theirValue
                changed = true
                continue
            }
            if mine == theirs { continue }
            let myValue = values[key]
            if myValue == theirValue {
                // The same outcome reached twice: agree on one stamp.
                if theirs > mine { stamps[key] = theirs; changed = true }
                continue
            }
            let iSawTheirs = (seen[theirs.device] ?? 0) >= theirs.seq
            let theySawMine = (other.seen[mine.device] ?? 0) >= mine.seq
            if iSawTheirs && !theySawMine { continue }   // mine was written knowing theirs
            if theySawMine && !iSawTheirs {              // theirs was written knowing mine
                stamps[key] = theirs
                values[key] = theirValue
                changed = true
                continue
            }
            // Two writes that did not know of each other.
            let theirsWins = theirs > mine
            let winner = theirsWins ? theirValue : myValue
            let loser = theirsWins ? myValue : theirValue
            if let combined = Self.combine(key: key, winner: winner, loser: loser), combined != winner {
                // Both kept: a new value that follows both.
                let seq = mergedSeq ?? (seen[deviceID] ?? 0) + 1
                mergedSeq = seq
                stamps[key] = SyncStamp(ms: max(mine.ms, theirs.ms) + 1, device: deviceID, seq: seq)
                values[key] = combined
                changed = true
            } else if theirsWins {
                stamps[key] = theirs
                values[key] = theirValue
                changed = true
            }
        }
        for (device, seq) in other.seen where seq > (seen[device] ?? 0) {
            seen[device] = seq
            changed = true
        }
        if let mergedSeq { seen[deviceID] = mergedSeq }
        if mergedWith.insert(other.deviceID).inserted { changed = true }
        return changed
    }

    /// The planner these registers describe after merging, with this replica brought in line
    /// with it: what the merge left unable to stand on its own (see `assembling`) is recorded
    /// as deleted, so a replica always holds exactly what it publishes.
    @discardableResult
    mutating func settle(now: Date, timeZone: String) -> BackupDocument {
        let merged = document(now: now, timeZone: timeZone)
        absorb(merged, now: now)
        return merged
    }

    /// For free text and lists of lines edited on two devices at once: the winner's value
    /// followed by whatever only the loser had, so nothing typed is lost. Nil where the
    /// later write simply wins (whole records, tasks, titles, a deletion on either side).
    static func combine(key: String, winner: SyncValue?, loser: SyncValue?) -> SyncValue? {
        let field = SyncKey.split(key).field
        switch (winner, loser) {
        case (.text(let w)?, .text(let l)?) where field == "brainDump" || field == "notes":
            let have = Set(w.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
            let extra = l.components(separatedBy: "\n").filter {
                let line = $0.trimmingCharacters(in: .whitespaces)
                return !line.isEmpty && !have.contains(line)
            }
            guard !extra.isEmpty else { return winner }
            return .text(w + (w.hasSuffix("\n") ? "" : "\n") + extra.joined(separator: "\n"))
        case (.lines(let w)?, .lines(let l)?):
            // Priorities grow as needed; the week has exactly three intentions.
            let limit = field == "intentions" ? SyncReplica.intentionRows : Int.max
            var result = w
            let have = Set(w.map { $0.trimmingCharacters(in: .whitespaces) })
            for line in l {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !have.contains(trimmed) else { continue }
                if let blank = result.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    result[blank] = line
                } else if result.count < limit {
                    result.append(line)
                }
            }
            return .lines(result)
        default:
            return nil
        }
    }

    /// Forgets deletions older than `tombstoneLifetime`. Returns whether any were dropped.
    @discardableResult
    mutating func prune(now: Date) -> Bool {
        let cutoff = SyncStamp.milliseconds(now.addingTimeInterval(-Self.tombstoneLifetime))
        let expired = stamps.filter { values[$0.key] == nil && $0.value.ms < cutoff }.map(\.key)
        for key in expired { stamps[key] = nil }
        return !expired.isEmpty
    }

    /// Records (pages, blocks, routines, projects, folders, weeks) present in `document`
    /// that this replica no longer has: what applying it would remove from that planner.
    func removals(from document: BackupDocument) -> Int {
        let mine = Set(values.keys.map { SyncKey.split($0).record })
        let theirs = Set(document.syncValues().values.keys.map { SyncKey.split($0).record })
        return theirs.subtracting(mine).filter { SyncKey.kind(of: $0) != "override" }.count
    }
}
