import Foundation

/// Where a memory came from, so the person can check it.
public struct MemorySource: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Typed on the Memory page.
        case person
        /// Kept by a model during a conversation.
        case chat
        case project, meeting, file
        /// The `Memory/About me.md` note of earlier versions.
        case note
        /// The daily screen recap.
        case recap
        case other

        /// A kind written by a newer Desk reads as `other` instead of making the file unreadable.
        public init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    public var kind: Kind
    /// The project, meeting or file's name, or the model's for a chat.
    public var title: String?
    /// The project or meeting's id, or the file's library path, to open it.
    public var reference: String?
    /// The words it rests on.
    public var quote: String?

    public init(_ kind: Kind, title: String? = nil, reference: String? = nil, quote: String? = nil) {
        self.kind = kind
        self.title = title
        self.reference = reference
        self.quote = quote
    }
}

/// One lasting fact about the person, filed under a subject.
public struct MemoryFact: Codable, Hashable, Identifiable, Sendable {
    public struct Revision: Codable, Hashable, Sendable {
        public var text: String
        public var until: Date
    }

    public var id: UUID
    public var text: String
    public var subject: String
    public var source: MemorySource
    public var createdAt: Date
    public var updatedAt: Date?
    /// What it said before a model changed it, newest last. The person's own edits clear it.
    public var earlier: [Revision]?

    public init(id: UUID = UUID(), text: String, subject: String, source: MemorySource, createdAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.text = text
        self.subject = subject
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var lastChanged: Date { updatedAt ?? createdAt }
}

/// Everything Desk keeps about the person: facts by subject, in one JSON file inside the
/// library (`.memory/memories.json`). The library's file tools can't reach that folder; models
/// go through the memory tools. Every call reads the file afresh under one lock, so the chat,
/// the Assistant window and the Memory page always agree.
public struct MemoryStore: Sendable {
    public static let folder = ".memory"
    public static let defaultSubject = "General"
    /// Posted after every change, from whichever thread made it.
    public static let changed = Notification.Name("ca.viraltech.desk.memory-changed")
    static let maxFactLength = 600
    static let maxSubjectLength = 60

    struct Contents: Codable, Equatable {
        var version = 1
        var facts: [MemoryFact] = []
        /// What was already read for facts: source key → fingerprint of its text at the time.
        var read: [String: String] = [:]
    }

    public let url: URL
    private static let lock = NSLock()

    public init(root: URL) {
        url = root.standardizedFileURL.appendingPathComponent(Self.folder, isDirectory: true).appendingPathComponent("memories.json")
    }

    // MARK: Reading

    public func facts() throws -> [MemoryFact] { try contents().facts }

    public func subjects() throws -> [(name: String, count: Int)] { Self.subjects(of: try facts()) }

    public static func subjects(of facts: [MemoryFact]) -> [(name: String, count: Int)] {
        Dictionary(grouping: facts, by: \.subject).map { ($0.key, $0.value.count) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func facts(in subject: String) throws -> [MemoryFact] {
        let key = MemoryText.key(subject)
        return try facts().filter { MemoryText.key($0.subject) == key }
    }

    /// True when this source was read for facts and hasn't changed since.
    func wasRead(_ key: String, text: String) throws -> Bool { try contents().read[key] == MemoryText.fingerprint(text) }

    func readKeys() throws -> Set<String> { Set(try contents().read.keys) }

    // MARK: Changing

    /// Keeps a fact. One that says the same words already is returned instead of doubled.
    @discardableResult
    public func add(_ text: String, subject: String, source: MemorySource, now: Date = Date()) throws -> (fact: MemoryFact, isNew: Bool) {
        let text = try Self.cleanFact(text)
        return try mutate { contents in
            let key = MemoryText.key(text)
            if let known = contents.facts.first(where: { MemoryText.key($0.text) == key }) { return (known, false) }
            let fact = MemoryFact(text: text, subject: Self.cleanSubject(subject, among: contents.facts), source: source, createdAt: now)
            contents.facts.append(fact)
            return (fact, true)
        }
    }

    /// Changes a fact's words or subject. `byPerson`: their correction is final, so what it said
    /// before isn't kept; after a model's change it is, for the Memory page to show.
    @discardableResult
    public func update(_ id: UUID, text: String? = nil, subject: String? = nil, byPerson: Bool, now: Date = Date()) throws -> MemoryFact {
        let text = try text.map(Self.cleanFact)
        return try mutate { contents in
            guard let i = contents.facts.firstIndex(where: { $0.id == id }) else { throw ToolFailure("There is no memory with that id.") }
            var fact = contents.facts[i]
            if let text, text != fact.text {
                fact.earlier = byPerson ? nil : Array(((fact.earlier ?? []) + [.init(text: fact.text, until: now)]).suffix(5))
                fact.text = text
                fact.updatedAt = now
            }
            if let subject { fact.subject = Self.cleanSubject(subject, among: contents.facts) }
            contents.facts[i] = fact
            return fact
        }
    }

    /// Removes facts for good and returns them, so the page can offer Undo.
    @discardableResult
    public func forget(_ ids: Set<UUID>) throws -> [MemoryFact] {
        try mutate { contents in
            let gone = contents.facts.filter { ids.contains($0.id) }
            contents.facts.removeAll { ids.contains($0.id) }
            return gone
        }
    }

    public func restore(_ facts: [MemoryFact]) throws {
        try mutate { contents in
            let present = Set(contents.facts.map(\.id))
            contents.facts.append(contentsOf: facts.filter { !present.contains($0.id) })
            contents.facts.sort { $0.createdAt < $1.createdAt }
        }
    }

    /// Renames a subject; giving it another subject's name merges the two.
    public func renameSubject(_ old: String, to new: String) throws {
        try mutate { contents in
            let key = MemoryText.key(old)
            let others = contents.facts.filter { MemoryText.key($0.subject) != key }
            let name = Self.cleanSubject(new, among: others)
            for i in contents.facts.indices where MemoryText.key(contents.facts[i].subject) == key { contents.facts[i].subject = name }
        }
    }

    func markRead(_ sources: [String: String]) throws {
        try mutate { contents in
            for (key, text) in sources { contents.read[key] = MemoryText.fingerprint(text) }
        }
    }

    // MARK: The note of earlier versions

    /// Moves the facts of `Memory/About me.md` in here. The note as it was goes to the library's
    /// trash; lines that aren't facts stay in it.
    public func adoptNote(of library: LibraryWorkspace) throws {
        let note = try library.url(for: LibraryWorkspace.memoryNote)
        guard let text = try? String(contentsOf: note, encoding: .utf8) else { return }
        let (found, rest) = Self.parseNote(text)
        guard !found.isEmpty else { return }
        for item in found {
            try add(item.text, subject: item.subject, source: MemorySource(.note, title: "About me"), now: item.date ?? Date())
        }
        try library.moveToTrash(note, copyOnly: true)
        if rest.isEmpty {
            try FileManager.default.removeItem(at: note)
        } else {
            try ("# About me\n\n" + rest + "\n").write(to: note, atomically: true, encoding: .utf8)
        }
    }

    static func parseNote(_ text: String) -> (facts: [(text: String, subject: String, date: Date?)], rest: String) {
        var facts: [(text: String, subject: String, date: Date?)] = []
        var rest: [String] = []
        var subject = defaultSubject
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "# About me" { continue }
            if trimmed.hasPrefix("## ") {
                subject = String(trimmed.dropFirst(3))
            } else if line.hasPrefix("- "), trimmed.count - 2 <= maxFactLength, trimmed.count > 2 {
                var words = String(trimmed.dropFirst(2))
                var date: Date?
                if let range = words.range(of: #" \(\d{4}-\d{2}-\d{2}\)$"#, options: .regularExpression) {
                    date = day.date(from: String(words[range].dropFirst(2).dropLast()))
                    words.removeSubrange(range)
                }
                facts.append((words, subject, date))
            } else {
                rest.append(line)
            }
        }
        return (facts, rest.joined(separator: "\n"))
    }

    // MARK: The file

    private func contents() throws -> Contents { try Self.lock.withLock { try load() } }

    /// A file that can't be read throws, so it is never replaced by an empty one.
    private func load() throws -> Contents {
        guard FileManager.default.fileExists(atPath: url.path) else { return Contents() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Contents.self, from: Data(contentsOf: url))
    }

    private func mutate<T>(_ change: (inout Contents) throws -> T) throws -> T {
        let (result, didChange) = try Self.lock.withLock {
            let before = try load()
            var after = before
            let result = try change(&after)
            guard after != before else { return (result, false) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(after).write(to: url, options: .atomic)
            return (result, true)
        }
        if didChange { NotificationCenter.default.post(name: Self.changed, object: nil) }
        return result
    }

    private static func cleanFact(_ text: String) throws -> String {
        let clean = MemoryText.oneLine(text)
        guard !clean.isEmpty else { throw ToolFailure("The memory has no words.") }
        guard clean.count <= maxFactLength else { throw ToolFailure("Keep a memory to one or two sentences (at most \(maxFactLength) characters).") }
        return clean
    }

    /// The subject as it's already spelled, when there is one with the same name.
    private static func cleanSubject(_ subject: String, among facts: [MemoryFact]) -> String {
        let clean = String(MemoryText.oneLine(subject).prefix(maxSubjectLength))
        guard !clean.isEmpty else { return defaultSubject }
        let key = MemoryText.key(clean)
        return facts.first { MemoryText.key($0.subject) == key }?.subject ?? clean
    }
}

/// How memories' words are compared.
enum MemoryText {
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The words alone: no case, accents or punctuation.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Equal for two texts that differ only in case, accents or punctuation.
    static func key(_ text: String) -> String {
        let words = words(text)
        return words.isEmpty ? text : words.joined(separator: " ")
    }

    /// A short stamp of a text that is the same on every launch (FNV-1a), unlike `hashValue`.
    static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return String(hash, radix: 16)
    }
}
