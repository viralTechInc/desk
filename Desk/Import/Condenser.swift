import Foundation

/// One imported item, boiled down to what is worth keeping.
struct CondensedItem: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var source: ImportSource
    var kind: ImportKind
    var title: String
    var date: Date?
    var summary: String
    var keyPoints: [String] = []
    /// Lowercase topic labels, best first.
    var topics: [String] = []
    /// Things the item says about the person themself (goals, projects, people, preferences).
    var aboutMe: [String] = []
    /// Other items that said the same thing and were folded into this one.
    var duplicateIDs: [String] = []
    var assetPath: String?
    var attachments: [String] = []
    var messageCount: Int = 0
    /// Whether a model wrote the summary (false: picked out of the text on the device).
    var byModel: Bool = false
}

// MARK: - Duplicates

/// Finds the same thing imported twice: the same conversation in two exports, the same note
/// in two folders, the same picture under two names, or texts that differ only slightly.
enum Deduplicator {
    struct Result: Sendable {
        var kept: [ImportedItem]
        /// Kept item ID → the IDs folded into it.
        var folded: [String: [String]]
        var removedCount: Int { folded.values.reduce(0) { $0 + $1.count } }
    }

    /// Near-duplicates are texts at least this long whose SimHashes differ in at most
    /// `maxDistance` bits; shorter texts must match exactly.
    static let nearMinimumLength = 200
    static let maxDistance = 3

    /// `imageKey` gives a content hash for a picture (nil: compare by path only).
    static func run(_ items: [ImportedItem], imageKey: (ImportedItem) -> UInt64? = { _ in nil }) -> Result {
        var folded: [String: [String]] = [:]
        // Richer first, so the kept copy is the fullest one.
        func richer(_ a: ImportedItem, _ b: ImportedItem) -> Bool {
            if a.turns.count != b.turns.count { return a.turns.count > b.turns.count }
            let la = a.fullText.count, lb = b.fullText.count
            if la != lb { return la > lb }
            return (a.date ?? .distantPast) > (b.date ?? .distantPast)
        }
        let order = Dictionary(items.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })

        // 1. Same ID (one conversation in two exports).
        var byID: [String: ImportedItem] = [:]
        for item in items where !item.isEmpty {
            if let existing = byID[item.id] {
                if richer(item, existing) { byID[item.id] = item }
                // Same ID: nothing to list as folded, it is one item.
            } else {
                byID[item.id] = item
            }
        }
        var pool = byID.values.sorted(by: richer)

        // 2. Exactly the same content.
        var seen: [UInt64: String] = [:]
        var afterExact: [ImportedItem] = []
        for item in pool {
            let key = item.kind == .image ? (imageKey(item) ?? TextTools.fnv1a(item.normalizedText)) : TextTools.fnv1a(item.normalizedText)
            if let keeper = seen[key] {
                folded[keeper, default: []].append(item.id)
            } else {
                seen[key] = item.id
                afterExact.append(item)
            }
        }
        pool = afterExact

        // 3. Nearly the same text, compared within each kind.
        var kept: [ImportedItem] = []
        var hashes: [(kind: ImportKind, hash: UInt64, id: String)] = []
        for item in pool {
            let text = item.normalizedText
            guard item.kind != .image, text.count >= nearMinimumLength else {
                kept.append(item)
                continue
            }
            let hash = TextTools.simhash(text)
            if let match = hashes.first(where: { $0.kind == item.kind && TextTools.distance($0.hash, hash) <= maxDistance }) {
                folded[match.id, default: []].append(item.id)
            } else {
                hashes.append((item.kind, hash, item.id))
                kept.append(item)
            }
        }
        kept.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        return Result(kept: kept, folded: folded)
    }
}

// MARK: - Condensing

/// Summarizes one item with the model when there is one, and on the device otherwise (or
/// when the model fails), so an import always finishes.
struct Condenser: Sendable {
    var model: (any ImportLanguageModel)?

    static let system = """
        You condense a person's own records (their chats with AI assistants, notes, memories, pictures) \
        into a compact personal knowledge base they will keep. Write in the language the person wrote in. \
        Be concrete: names, numbers, decisions, steps. Leave out pleasantries and anything generic an \
        assistant would say to anyone. Reply with one JSON object and nothing else.
        """

    static let format = """
        Reply with this JSON object:
        {"title": "a short descriptive title, at most 8 words",
         "summary": "1 to 3 sentences: what this was about and what was decided, made or learned",
         "key_points": ["up to 5 short points worth keeping: facts, decisions, steps, names, links"],
         "topics": ["1 to 3 short lowercase topic labels, e.g. 'fitness', 'desk app', 'taxes'"],
         "about_me": ["facts this reveals about the person themself: their work, projects, goals, people, preferences, circumstances; each a short sentence in the third person; empty if none"]}
        """

    struct Reply: Decodable, Sendable {
        var title: String?
        var summary: String?
        var key_points: [String]?
        var topics: [String]?
        var about_me: [String]?
    }

    enum Outcome: Sendable, Equatable {
        case model
        case local
        case modelFailed(String)
    }

    /// The share of the model's window one request uses, leaving room for the reply.
    var chunkCharacters: Int {
        guard let model else { return 0 }
        return max(4_000, min(model.contextCharacters / 2, 48_000))
    }

    /// At most this many chunks of one very long conversation are read (spread over it).
    static let maxChunks = 8

    func condense(_ item: ImportedItem, imageData: Data? = nil, imageMIME: String? = nil) async -> (CondensedItem, Outcome) {
        let local = Self.local(item)
        guard let model else { return (local, .local) }
        do {
            if item.kind == .image {
                guard model.supportsImages, let imageData, let imageMIME else { return (local, .local) }
                let caption = try await model.describeImage(data: imageData, mimeType: imageMIME)
                var c = local
                c.summary = caption.trimmingCharacters(in: .whitespacesAndNewlines)
                c.topics = Array(Self.frequentWords(caption).prefix(3))
                c.byModel = true
                return (c, .model)
            }
            let reply = try await summarize(item, model: model)
            return (Self.merge(reply, into: local), .model)
        } catch is CancellationError {
            return (local, .local)
        } catch {
            return (local, .modelFailed(error.localizedDescription))
        }
    }

    private func summarize(_ item: ImportedItem, model: any ImportLanguageModel) async throws -> Reply {
        let header = Self.header(item)
        let text = item.fullText
        let size = chunkCharacters
        if text.count <= size {
            return try await ask(model, header + "\n\n" + text)
        }
        // Map: each chunk on its own; reduce: one summary from the chunk summaries.
        var chunks = Self.chunks(text, size: size)
        if chunks.count > Self.maxChunks {
            let step = Double(chunks.count - 1) / Double(Self.maxChunks - 1)
            chunks = (0..<Self.maxChunks).map { chunks[Int((Double($0) * step).rounded())] }
        }
        var partials: [Reply] = []
        for (i, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            partials.append(try await ask(model, header + " (part \(i + 1) of \(chunks.count))\n\n" + chunk))
        }
        var combined: [String] = []
        for (i, r) in partials.enumerated() {
            var part = "Part \(i + 1): \(r.summary ?? "")"
            for point in r.key_points ?? [] { part += "\n- " + point }
            let about = (r.about_me ?? []).joined(separator: " ")
            if !about.isEmpty { part += "\nAbout the person: " + about }
            combined.append(part)
        }
        return try await ask(model, header + "\n\nSummaries of its parts, in order:\n\n"
                                + combined.joined(separator: "\n\n") + "\n\nCombine them into one.")
    }

    private func ask(_ model: any ImportLanguageModel, _ prompt: String) async throws -> Reply {
        let text = try await model.complete(system: Self.system, prompt: prompt + "\n\n" + Self.format, maxTokens: 4_000)
        guard let reply = ModelJSON.decode(Reply.self, from: text) else {
            // Unreadable JSON still carries a summary; keep the prose.
            return Reply(summary: TextTools.clip(text, 400))
        }
        return reply
    }

    static func header(_ item: ImportedItem) -> String {
        let kind: String = switch item.kind {
        case .conversation: "A conversation with \(item.source.displayName)"
        case .memory: "What an assistant remembered about the person"
        case .project: "A \(item.source.displayName) project (its description, instructions and documents)"
        case .note: "A note"
        case .image: "A picture"
        }
        var line = kind
        if let date = item.date { line += ", " + day(date) }
        return line + ", titled “\(item.title)”."
    }

    static func merge(_ reply: Reply, into local: CondensedItem) -> CondensedItem {
        var c = local
        if let t = reply.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { c.title = TextTools.clip(t, 80) }
        if let s = reply.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { c.summary = s }
        c.keyPoints = clean(reply.key_points, max: 5) ?? c.keyPoints
        c.topics = clean(reply.topics, max: 3)?.map { $0.lowercased() } ?? c.topics
        c.aboutMe = clean(reply.about_me, max: 8) ?? []
        c.byModel = true
        return c
    }

    private static func clean(_ list: [String]?, max: Int) -> [String]? {
        guard let list else { return nil }
        let out = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return Array(out.prefix(max))
    }

    /// Pieces of at most `size` characters, cut between paragraphs where possible.
    static func chunks(_ text: String, size: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for paragraph in text.components(separatedBy: "\n\n") {
            if current.count + paragraph.count + 2 > size, !current.isEmpty {
                out.append(current)
                current = ""
            }
            if paragraph.count > size {
                var rest = Substring(paragraph)
                while rest.count > size {
                    out.append(String(rest.prefix(size)))
                    rest = rest.dropFirst(size)
                }
                current = String(rest)
            } else {
                current += current.isEmpty ? paragraph : "\n\n" + paragraph
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    // MARK: On the device

    /// A summary picked out of the text itself: what was asked, the sentences carrying the
    /// most frequent words, and those words as topics.
    static func local(_ item: ImportedItem) -> CondensedItem {
        var c = CondensedItem(id: item.id, source: item.source, kind: item.kind, title: item.title, date: item.date,
                              summary: "", assetPath: item.assetPath, attachments: item.attachments,
                              messageCount: item.turns.count)
        switch item.kind {
        case .image:
            c.summary = "A picture" + (item.date.map { " from " + day($0) } ?? "") + "."
            return c
        case .conversation:
            let asked = item.turns.first { $0.speaker == .me }?.text ?? item.body
            c.summary = "Asked: " + TextTools.clip(asked.replacingOccurrences(of: "\n", with: " "), 240)
        case .memory, .project, .note:
            c.summary = TextTools.clip(TextTools.sentences(item.body).prefix(3).joined(separator: " "), 320)
        }
        let text = item.kind == .conversation
            ? item.turns.filter { $0.speaker == .assistant }.map(\.text).joined(separator: "\n")
            : item.body
        let frequent = frequentWords(item.fullText)
        c.topics = Array(frequent.prefix(5))
        let summary = c.summary
        c.keyPoints = keySentences(text, words: Set(frequent.prefix(12)), count: 3)
            .filter { !summary.contains($0) }
        return c
    }

    /// Words by how often they occur, most frequent first.
    static func frequentWords(_ text: String) -> [String] {
        var counts: [String: Int] = [:]
        for w in TextTools.words(text) where !w.allSatisfy(\.isNumber) { counts[w, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    static func keySentences(_ text: String, words: Set<String>, count: Int) -> [String] {
        let candidates = TextTools.sentences(text).filter { (40...240).contains($0.count) }
        let scored = candidates.enumerated().map { index, s -> (Int, Int, String) in
            let hits = TextTools.words(s).filter { words.contains($0) }.count
            return (hits, index, s)
        }
        return scored.filter { $0.0 > 0 }
            .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
            .prefix(count)
            .sorted { $0.1 < $1.1 }
            .map { $0.2.trimmingCharacters(in: CharacterSet(charactersIn: "-*• ")) }
    }

    /// "2026-03-02", in the device's time zone.
    static func day(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - Profile

/// "About me": what every assistant remembered and every conversation revealed about the
/// person, merged into one page.
enum ProfileWriter {
    static func write(memories: [ImportedItem], facts: [String], model: (any ImportLanguageModel)?) async -> (text: String, byModel: Bool) {
        var unique: [String] = []
        var seen = Set<String>()
        for fact in facts {
            let key = TextTools.normalize(fact)
            if !key.isEmpty, seen.insert(key).inserted { unique.append(fact) }
        }
        let local = localProfile(memories: memories, facts: unique)
        guard let model, !(memories.isEmpty && unique.isEmpty) else { return (local, false) }
        let budget = max(4_000, min(model.contextCharacters / 2, 60_000))
        var input = memories.map { "[\($0.title)]\n\($0.body)" }.joined(separator: "\n\n")
        input += "\n\n[Facts noticed in conversations]\n" + unique.map { "- \($0)" }.joined(separator: "\n")
        let prompt = """
            Below is what was learned about a person from their AI assistants' memories and their \
            conversations. Write their profile as plain text: a heading line per section (Work and \
            projects; Goals; How they like to work; People; Health and routines; Interests; Other), \
            each followed by "- " points. Merge repeats, prefer the newest when facts conflict, keep \
            it concrete, skip empty sections, at most about 600 words. Write in the language most of \
            the input is in. Reply with the profile only, no JSON.

            \(TextTools.clip(input, budget))
            """
        do {
            let text = try await model.complete(system: Condenser.system.replacingOccurrences(of: " Reply with one JSON object and nothing else.", with: ""),
                                                prompt: prompt, maxTokens: 4_000)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? (local, false) : (trimmed, true)
        } catch {
            return (local, false)
        }
    }

    static func localProfile(memories: [ImportedItem], facts: [String]) -> String {
        var parts: [String] = memories.map { "\($0.title)\n\($0.body.trimmingCharacters(in: .whitespacesAndNewlines))" }
        if !facts.isEmpty {
            parts.append("Noticed in conversations\n" + facts.prefix(80).map { "- \($0)" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}
