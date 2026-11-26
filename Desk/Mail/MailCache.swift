import Foundation
import SQLite3

/// Local copy of the mail Desk has seen: headers for the unread list, bodies once opened, the
/// per-account sync position, the message → project filings and a full-text index. A plain
/// SQLite file (`Mail.sqlite`) next to the planner store, deliberately outside SwiftData: the
/// planner's undo snapshots and backups never see it, and FTS5 needs raw SQLite anyway.
@MainActor
final class MailCache {
    let path: String
    private let connection: Connection
    private var db: OpaquePointer { connection.handle }

    /// Owns the sqlite3 handle and closes it when the cache goes away. Kept apart from the
    /// main-actor class so the close can run from a nonisolated deinit.
    private final class Connection: @unchecked Sendable {
        let handle: OpaquePointer
        init(handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_close_v2(handle) }
    }

    enum Failure: Error, LocalizedError {
        case sqlite(String)
        var errorDescription: String? {
            switch self { case .sqlite(let m): "Mail cache: \(m)" }
        }
    }

    /// `Mail.sqlite` beside the planner's `Desk.store` (so a scratch store gets a scratch cache).
    static func url(besidePlannerStore storeURL: URL) -> URL {
        storeURL.deletingLastPathComponent().appendingPathComponent("Mail.sqlite")
    }

    init(path: String) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close_v2(handle)
            throw Failure.sqlite("couldn't open \(path): \(message)")
        }
        connection = Connection(handle: handle)
        if path != ":memory:" { try? exec("PRAGMA journal_mode = WAL") }
        try exec("PRAGMA busy_timeout = 2000")
        try migrate()
    }

    static func inMemory() throws -> MailCache { try MailCache(path: ":memory:") }

    private func migrate() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS messages (
            account TEXT NOT NULL,
            id TEXT NOT NULL,
            thread_id TEXT NOT NULL,
            from_name TEXT,
            from_address TEXT NOT NULL DEFAULT '',
            to_text TEXT NOT NULL DEFAULT '',
            subject TEXT NOT NULL DEFAULT '',
            snippet TEXT NOT NULL DEFAULT '',
            internal_date INTEGER NOT NULL,
            labels TEXT NOT NULL DEFAULT '',
            is_unread INTEGER NOT NULL DEFAULT 0,
            in_inbox INTEGER NOT NULL DEFAULT 0,
            body_text TEXT,
            body_html TEXT,
            attachments TEXT,
            body_fetched_at REAL,
            fetched_at REAL NOT NULL,
            PRIMARY KEY (account, id));
        CREATE INDEX IF NOT EXISTS messages_list ON messages (is_unread, in_inbox, internal_date DESC);
        CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5 (
            account UNINDEXED, id UNINDEXED, subject, sender, snippet, body,
            tokenize = 'unicode61 remove_diacritics 2');
        CREATE TABLE IF NOT EXISTS sync_state (account TEXT PRIMARY KEY, history_id TEXT, last_sync REAL);
        CREATE TABLE IF NOT EXISTS filings (
            account TEXT NOT NULL, message_id TEXT NOT NULL, project_id TEXT NOT NULL, filed_at REAL NOT NULL,
            PRIMARY KEY (account, message_id, project_id));
        CREATE INDEX IF NOT EXISTS filings_project ON filings (project_id);
        CREATE TABLE IF NOT EXISTS labels (account TEXT NOT NULL, name TEXT NOT NULL, label_id TEXT NOT NULL, PRIMARY KEY (account, name));
        INSERT OR IGNORE INTO meta (key, value) VALUES ('schema', '1');
        """)
    }

    // MARK: - Messages

    private static let messageColumns = "account, id, thread_id, from_name, from_address, to_text, subject, snippet, internal_date, labels"

    /// Inserts or refreshes list data. Bodies already fetched are kept.
    func upsert(_ messages: [MailMessage], now: Date) throws {
        guard !messages.isEmpty else { return }
        try transaction {
            for m in messages {
                try run("""
                INSERT INTO messages (account, id, thread_id, from_name, from_address, to_text, subject, snippet, internal_date, labels, is_unread, in_inbox, fetched_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (account, id) DO UPDATE SET
                    thread_id = excluded.thread_id, from_name = excluded.from_name, from_address = excluded.from_address,
                    to_text = excluded.to_text, subject = excluded.subject, snippet = excluded.snippet,
                    internal_date = excluded.internal_date, labels = excluded.labels, is_unread = excluded.is_unread,
                    in_inbox = excluded.in_inbox, fetched_at = excluded.fetched_at
                """, [.text(m.key.account), .text(m.key.id), .text(m.threadID), m.from.name.map(SQLValue.text) ?? .null,
                      .text(m.from.address), .text(m.to), .text(m.subject), .text(m.snippet), .int(Int64(m.date.timeIntervalSince1970 * 1000)),
                      .text(m.labels.sorted().joined(separator: " ")), .int(m.isUnread ? 1 : 0), .int(m.inInbox ? 1 : 0),
                      .real(now.timeIntervalSince1970)])
                try reindex(m.key)
            }
        }
    }

    func setBody(_ body: MailBody, for key: MessageKey, now: Date) throws {
        let attachments = String(decoding: (try? JSONEncoder().encode(body.attachments)) ?? Data("[]".utf8), as: UTF8.self)
        try run("UPDATE messages SET body_text = ?, body_html = ?, attachments = ?, body_fetched_at = ? WHERE account = ? AND id = ?",
                [body.text.map(SQLValue.text) ?? .null, body.html.map(SQLValue.text) ?? .null, .text(attachments),
                 .real(now.timeIntervalSince1970), .text(key.account), .text(key.id)])
        try reindex(key)
    }

    /// The body if it was fetched before, else nil.
    func body(for key: MessageKey) throws -> MailBody? {
        guard let row = try rows("SELECT body_text, body_html, attachments, body_fetched_at FROM messages WHERE account = ? AND id = ?",
                                 [.text(key.account), .text(key.id)]).first, row.double(3) != nil else { return nil }
        let attachments = row.text(2).flatMap { try? JSONDecoder().decode([MailAttachment].self, from: Data($0.utf8)) } ?? []
        return MailBody(text: row.text(0), html: row.text(1), attachments: attachments)
    }

    func message(_ key: MessageKey) throws -> MailMessage? {
        try rows("SELECT \(Self.messageColumns) FROM messages WHERE account = ? AND id = ?", [.text(key.account), .text(key.id)])
            .first.map(Self.message(from:))
    }

    /// The inbox list: unread, in the inbox, newest first, across all accounts.
    func inboxMessages(limit: Int = 500) throws -> [MailMessage] {
        try rows("SELECT \(Self.messageColumns) FROM messages WHERE is_unread = 1 AND in_inbox = 1 ORDER BY internal_date DESC LIMIT ?",
                 [.int(Int64(limit))]).map(Self.message(from:))
    }

    func inboxIDs(account: String) throws -> Set<String> {
        Set(try rows("SELECT id FROM messages WHERE account = ? AND is_unread = 1 AND in_inbox = 1", [.text(account)]).compactMap { $0.text(0) })
    }

    func inboxCount(account: String) throws -> Int {
        Int(try rows("SELECT COUNT(*) FROM messages WHERE account = ? AND is_unread = 1 AND in_inbox = 1", [.text(account)]).first?.int(0) ?? 0)
    }

    func setLabels(_ labels: Set<String>, for key: MessageKey) throws {
        try run("UPDATE messages SET labels = ?, is_unread = ?, in_inbox = ? WHERE account = ? AND id = ?",
                [.text(labels.sorted().joined(separator: " ")), .int(labels.contains(GmailLabelID.unread) ? 1 : 0),
                 .int(labels.contains(GmailLabelID.inbox) ? 1 : 0), .text(key.account), .text(key.id)])
    }

    /// After a full listing: anything still marked unread-in-inbox that Gmail no longer lists
    /// has been read, archived or removed meanwhile.
    func dropFromInbox(account: String, except keep: Set<String>) throws {
        for id in try inboxIDs(account: account).subtracting(keep) {
            guard let m = try message(MessageKey(account: account, id: id)) else { continue }
            try setLabels(m.labels.subtracting([GmailLabelID.unread]), for: m.key)
        }
    }

    func delete(_ key: MessageKey) throws {
        try run("DELETE FROM messages WHERE account = ? AND id = ?", [.text(key.account), .text(key.id)])
        try run("DELETE FROM messages_fts WHERE account = ? AND id = ?", [.text(key.account), .text(key.id)])
        try run("DELETE FROM filings WHERE account = ? AND message_id = ?", [.text(key.account), .text(key.id)])
    }

    /// Everything about an account (on disconnect).
    func deleteAccount(_ account: String) throws {
        try transaction {
            for table in ["messages", "messages_fts", "sync_state", "filings", "labels"] {
                try run("DELETE FROM \(table) WHERE account = ?", [.text(account)])
            }
        }
    }

    /// Read, unfiled messages fetched before `date` are forgotten (bodies included).
    func prune(fetchedBefore date: Date) throws {
        try run("""
        DELETE FROM messages WHERE is_unread = 0 AND fetched_at < ?
            AND NOT EXISTS (SELECT 1 FROM filings f WHERE f.account = messages.account AND f.message_id = messages.id)
        """, [.real(date.timeIntervalSince1970)])
        try run("DELETE FROM messages_fts WHERE NOT EXISTS (SELECT 1 FROM messages m WHERE m.account = messages_fts.account AND m.id = messages_fts.id)")
    }

    var messageCount: Int { (try? rows("SELECT COUNT(*) FROM messages").first?.int(0)).map(Int.init) ?? 0 }

    // MARK: - Search

    /// Full-text search over subject, sender, snippet and fetched bodies. Each word is a prefix.
    func search(_ text: String, limit: Int = 200) throws -> [MailMessage] {
        let terms = text.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "'" }).map { term in
            "\"\(term.replacingOccurrences(of: "\"", with: "\"\""))\"*"
        }
        guard !terms.isEmpty else { return [] }
        return try rows("""
        SELECT \(Self.messageColumns.split(separator: ",").map { "m.\($0.trimmingCharacters(in: .whitespaces))" }.joined(separator: ", "))
        FROM messages_fts f JOIN messages m ON m.account = f.account AND m.id = f.id
        WHERE messages_fts MATCH ? ORDER BY m.internal_date DESC LIMIT ?
        """, [.text(terms.joined(separator: " ")), .int(Int64(limit))]).map(Self.message(from:))
    }

    private func reindex(_ key: MessageKey) throws {
        guard let row = try rows("SELECT subject, from_name, from_address, snippet, body_text, body_html FROM messages WHERE account = ? AND id = ?",
                                 [.text(key.account), .text(key.id)]).first else { return }
        let body = row.text(4) ?? row.text(5).map(MIMEParser.plainText(fromHTML:)) ?? ""
        try run("DELETE FROM messages_fts WHERE account = ? AND id = ?", [.text(key.account), .text(key.id)])
        try run("INSERT INTO messages_fts (account, id, subject, sender, snippet, body) VALUES (?, ?, ?, ?, ?, ?)",
                [.text(key.account), .text(key.id), .text(row.text(0) ?? ""), .text("\(row.text(1) ?? "") \(row.text(2) ?? "")"),
                 .text(row.text(3) ?? ""), .text(body)])
    }

    // MARK: - Sync state

    func historyID(account: String) throws -> String? {
        try rows("SELECT history_id FROM sync_state WHERE account = ?", [.text(account)]).first?.text(0)
    }

    func setHistoryID(_ id: String?, account: String) throws {
        try run("INSERT INTO sync_state (account, history_id) VALUES (?, ?) ON CONFLICT (account) DO UPDATE SET history_id = excluded.history_id",
                [.text(account), id.map(SQLValue.text) ?? .null])
    }

    func lastSync(account: String) throws -> Date? {
        try rows("SELECT last_sync FROM sync_state WHERE account = ?", [.text(account)]).first?.double(0).map { Date(timeIntervalSince1970: $0) }
    }

    func setLastSync(_ date: Date, account: String) throws {
        try run("INSERT INTO sync_state (account, last_sync) VALUES (?, ?) ON CONFLICT (account) DO UPDATE SET last_sync = excluded.last_sync",
                [.text(account), .real(date.timeIntervalSince1970)])
    }

    // MARK: - Filings (message → project)

    func file(_ key: MessageKey, into project: UUID, now: Date) throws {
        try run("INSERT OR IGNORE INTO filings (account, message_id, project_id, filed_at) VALUES (?, ?, ?, ?)",
                [.text(key.account), .text(key.id), .text(project.uuidString), .real(now.timeIntervalSince1970)])
    }

    func unfile(_ key: MessageKey, from project: UUID) throws {
        try run("DELETE FROM filings WHERE account = ? AND message_id = ? AND project_id = ?",
                [.text(key.account), .text(key.id), .text(project.uuidString)])
    }

    /// The projects a message is filed into.
    func projects(for key: MessageKey) throws -> [UUID] {
        try rows("SELECT project_id FROM filings WHERE account = ? AND message_id = ? ORDER BY filed_at", [.text(key.account), .text(key.id)])
            .compactMap { $0.text(0).flatMap(UUID.init(uuidString:)) }
    }

    /// Messages filed into a project, most recently filed first.
    func filedMessages(in project: UUID) throws -> [MailMessage] {
        try rows("""
        SELECT \(Self.messageColumns.split(separator: ",").map { "m.\($0.trimmingCharacters(in: .whitespaces))" }.joined(separator: ", "))
        FROM filings f JOIN messages m ON m.account = f.account AND m.id = f.message_id
        WHERE f.project_id = ? ORDER BY f.filed_at DESC
        """, [.text(project.uuidString)]).map(Self.message(from:))
    }

    /// Message keys that are filed into at least one project.
    func filedKeys() throws -> Set<MessageKey> {
        Set(try rows("SELECT DISTINCT account, message_id FROM filings").compactMap { row in
            guard let a = row.text(0), let id = row.text(1) else { return nil }
            return MessageKey(account: a, id: id)
        })
    }

    /// Forgets filings into projects that no longer exist.
    func pruneFilings(keeping projects: Set<UUID>) throws {
        let present = Set(try rows("SELECT DISTINCT project_id FROM filings").compactMap { $0.text(0) })
        for id in present where !projects.contains(where: { $0.uuidString == id }) {
            try run("DELETE FROM filings WHERE project_id = ?", [.text(id)])
        }
    }

    // MARK: - Gmail label IDs

    func labelID(account: String, name: String) throws -> String? {
        try rows("SELECT label_id FROM labels WHERE account = ? AND name = ?", [.text(account), .text(name)]).first?.text(0)
    }

    func setLabelID(_ id: String, account: String, name: String) throws {
        try run("INSERT INTO labels (account, name, label_id) VALUES (?, ?, ?) ON CONFLICT (account, name) DO UPDATE SET label_id = excluded.label_id",
                [.text(account), .text(name), .text(id)])
    }

    // MARK: - SQLite plumbing

    enum SQLValue {
        case text(String), int(Int64), real(Double), null
    }

    struct Row {
        fileprivate var values: [SQLValue]
        func text(_ i: Int) -> String? { if case .text(let s) = values[i] { return s }; return nil }
        func int(_ i: Int) -> Int64? { if case .int(let v) = values[i] { return v }; if case .real(let d) = values[i] { return Int64(d) }; return nil }
        func double(_ i: Int) -> Double? { if case .real(let d) = values[i] { return d }; if case .int(let v) = values[i] { return Double(v) }; return nil }
    }

    private static func message(from row: Row) -> MailMessage {
        let labels = Set((row.text(9) ?? "").split(separator: " ").map(String.init))
        return MailMessage(key: MessageKey(account: row.text(0) ?? "", id: row.text(1) ?? ""),
                           threadID: row.text(2) ?? "",
                           from: MailAddress(name: row.text(3), address: row.text(4) ?? ""),
                           to: row.text(5) ?? "", subject: row.text(6) ?? "", snippet: row.text(7) ?? "",
                           date: Date(timeIntervalSince1970: TimeInterval(row.int(8) ?? 0) / 1000),
                           labels: labels)
    }

    private func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN")
        do { try body(); try exec("COMMIT") } catch { try? exec("ROLLBACK"); throw error }
    }

    private func exec(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(message)
            throw Failure.sqlite(text)
        }
    }

    @discardableResult
    private func run(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        let rc = sqlite3_step(statement)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw Failure.sqlite(String(cString: sqlite3_errmsg(db))) }
        return Int(sqlite3_changes(db))
    }

    private func rows(_ sql: String, _ values: [SQLValue] = []) throws -> [Row] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var result: [Row] = []
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw Failure.sqlite(String(cString: sqlite3_errmsg(db))) }
            let count = Int(sqlite3_column_count(statement))
            var values: [SQLValue] = []
            values.reserveCapacity(count)
            for i in 0..<count {
                switch sqlite3_column_type(statement, Int32(i)) {
                case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(statement, Int32(i))))
                case SQLITE_FLOAT: values.append(.real(sqlite3_column_double(statement, Int32(i))))
                case SQLITE_TEXT: values.append(.text(String(cString: sqlite3_column_text(statement, Int32(i)))))
                default: values.append(.null)
                }
            }
            result.append(Row(values: values))
        }
        return result
    }

    private func prepare(_ sql: String, _ values: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure.sqlite("\(String(cString: sqlite3_errmsg(db))) in: \(sql.prefix(80))")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case .text(let s): sqlite3_bind_text(statement, index, s, -1, transient)
            case .int(let v): sqlite3_bind_int64(statement, index, v)
            case .real(let d): sqlite3_bind_double(statement, index, d)
            case .null: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }
}
