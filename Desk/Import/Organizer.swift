import Foundation

/// Sorts condensed items into folders (life areas) of projects (topics). With a model, it
/// first proposes the folders from a sample of everything, then places every item; without
/// one, folders follow where things came from and projects follow their most telling words.
struct Organizer: Sendable {
    var model: (any ImportLanguageModel)?

    struct Placement: Hashable, Sendable {
        var folder: String
        var topic: String
    }

    struct Taxonomy: Codable, Sendable {
        struct Folder: Codable, Sendable {
            var name: String
            var topics: [String]
        }
        var folders: [Folder]
    }

    struct Assignments: Decodable, Sendable {
        struct Assignment: Decodable, Sendable {
            var id: Int
            var folder: String
            var topic: String

            enum CodingKeys: String, CodingKey { case id, folder, topic }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                if let n = try? c.decode(Int.self, forKey: .id) {
                    id = n
                } else {
                    let s = try c.decode(String.self, forKey: .id)
                    guard let n = Int(s.filter(\.isNumber)) else {
                        throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "id")
                    }
                    id = n
                }
                folder = try c.decode(String.self, forKey: .folder)
                topic = try c.decode(String.self, forKey: .topic)
            }
        }
        var assignments: [Assignment]
    }

    /// The folder for "About me" and assistant memories, whatever else happens.
    static let meFolder = "Me"
    static let leftovers = "Other"

    /// Where each item goes. Items the model leaves out are placed on the device.
    func place(_ items: [CondensedItem], progress: @Sendable (Int, Int) -> Void = { _, _ in }) async -> (placements: [String: Placement], byModel: Bool) {
        var placements = Self.localPlacements(items)
        guard let model, items.count > 1 else { return (placements, false) }
        let sortable = items.filter { $0.kind != .memory }
        guard !sortable.isEmpty else { return (placements, false) }
        let budget = max(4_000, min(model.contextCharacters / 2, 60_000))

        // 1. Folders and topics from a sample spread over everything.
        let lines = sortable.map(Self.line)
        var sample: [String] = []
        var used = 0
        let step = max(1, Int((Double(lines.joined().count) / Double(budget)).rounded(.up)))
        for i in stride(from: 0, to: lines.count, by: step) where used + lines[i].count < budget {
            sample.append(lines[i])
            used += lines[i].count + 1
        }
        let taxonomyPrompt = """
            These are items from one person's records (AI chats, notes, pictures), one per line: \
            title | topics | summary.

            \(sample.joined(separator: "\n"))

            Propose how to file all of their records: 3 to 12 folders for the big areas of their life \
            and work (e.g. a job, a company, health, family, a hobby), each with 1 to 10 topics that \
            will become pages (a specific project, subject or recurring theme). Use the person's own \
            words and language; no folder named "\(Self.meFolder)" (it exists already). Reply with JSON only:
            {"folders": [{"name": "…", "topics": ["…"]}]}
            """
        guard let reply = try? await model.complete(system: Condenser.system, prompt: taxonomyPrompt, maxTokens: 4_000),
              let taxonomy = ModelJSON.decode(Taxonomy.self, from: reply), !taxonomy.folders.isEmpty else {
            return (placements, false)
        }
        let taxonomyText = taxonomy.folders.map { "\($0.name): \($0.topics.joined(separator: "; "))" }.joined(separator: "\n")

        // 2. Every item, in batches that fit, placed into those folders and topics.
        var batches: [[Int]] = [[]]
        var batchSize = 0
        for (i, line) in lines.enumerated() {
            if batchSize + line.count > budget - taxonomyText.count, !batches[batches.count - 1].isEmpty {
                batches.append([])
                batchSize = 0
            }
            batches[batches.count - 1].append(i)
            batchSize += line.count + 8
        }
        var placedByModel = 0
        for (b, batch) in batches.enumerated() {
            if Task.isCancelled { break }
            progress(b, batches.count)
            let listing = batch.map { "\($0): \(lines[$0])" }.joined(separator: "\n")
            let prompt = """
                Folders and their topics:
                \(taxonomyText)

                Items (number: title | topics | summary):
                \(listing)

                Put every item in the folder and topic it fits best. Use a new topic name only when \
                nothing fits. Reply with JSON only:
                {"assignments": [{"id": 0, "folder": "…", "topic": "…"}]}
                """
            // The reply lists every item; room is left for the model's thinking, which counts too.
            let tokens = min(16_000, 2_000 + batch.count * 40)
            guard let text = try? await model.complete(system: Condenser.system, prompt: prompt, maxTokens: tokens),
                  let decoded = ModelJSON.decode(Assignments.self, from: text) else { continue }
            let allowed = Set(batch)
            for a in decoded.assignments where allowed.contains(a.id) {
                let folder = Self.canonical(a.folder, among: taxonomy.folders.map(\.name))
                let topics = taxonomy.folders.first { $0.name == folder }?.topics ?? []
                let topic = Self.canonical(a.topic, among: topics)
                guard !folder.isEmpty, !topic.isEmpty else { continue }
                placements[sortable[a.id].id] = Placement(folder: folder, topic: topic)
                placedByModel += 1
            }
        }
        progress(batches.count, batches.count)
        return (placements, placedByModel > 0)
    }

    static func line(_ item: CondensedItem) -> String {
        let summary = TextTools.clip(item.summary.replacingOccurrences(of: "\n", with: " "), 140)
        return "\(TextTools.clip(item.title, 70)) | \(item.topics.prefix(3).joined(separator: ", ")) | \(summary)"
    }

    /// The model's name matched to an existing one ignoring case and spacing, else trimmed.
    static func canonical(_ name: String, among names: [String]) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = TextTools.normalize(trimmed)
        return names.first { TextTools.normalize($0) == key } ?? TextTools.clip(trimmed, 60)
    }

    // MARK: On the device

    /// Folders by where things came from; projects by each item's most telling topic word (a
    /// word that several items share but not everything does). Small groups join "Other".
    static func localPlacements(_ items: [CondensedItem], minimumGroup: Int = 3, maxProjects: Int = 12) -> [String: Placement] {
        var placements: [String: Placement] = [:]
        var bySourceFolder: [String: [CondensedItem]] = [:]
        for item in items {
            switch item.kind {
            case .memory:
                placements[item.id] = Placement(folder: meFolder, topic: item.title)
            case .image:
                let month = item.date.map(monthName) ?? "Undated"
                placements[item.id] = Placement(folder: "Pictures", topic: "Pictures · \(month)")
            default:
                bySourceFolder[sourceFolder(item), default: []].append(item)
            }
        }

        // How many items each word appears in, over everything.
        var df: [String: Int] = [:]
        for item in items { for t in Set(item.topics) { df[t, default: 0] += 1 } }
        let total = Double(max(items.count, 1))

        for (folder, group) in bySourceFolder {
            var chosen: [String: String] = [:]
            for item in group {
                // Most telling: shared by at least two items, weighted against the very common.
                let best = item.topics.enumerated()
                    .filter { (df[$0.element] ?? 0) >= 2 && Double(df[$0.element] ?? 0) <= total * 0.6 || total < 4 }
                    .max { a, b in score(a.element, rank: a.offset, df: df, total: total) < score(b.element, rank: b.offset, df: df, total: total) }
                chosen[item.id] = best?.element
            }
            var sizes: [String: Int] = [:]
            for t in chosen.values { sizes[t, default: 0] += 1 }
            let keep = Set(sizes.filter { $0.value >= minimumGroup }
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(maxProjects).map(\.key))
            for item in group {
                let topic = chosen[item.id].flatMap { keep.contains($0) ? $0 : nil }
                placements[item.id] = Placement(folder: folder, topic: topic.map { $0.capitalized } ?? leftovers)
            }
        }
        return placements
    }

    private static func score(_ word: String, rank: Int, df: [String: Int], total: Double) -> Double {
        let idf = log(total / Double(max(df[word] ?? 1, 1))) + 1
        return idf / Double(rank + 1)
    }

    static func sourceFolder(_ item: CondensedItem) -> String {
        switch (item.source, item.kind) {
        case (_, .project): "\(item.source.displayName) projects"
        case (.claude, _): "Claude chats"
        case (.chatGPT, _): "ChatGPT chats"
        case (.notes, _): "Notes"
        case (.images, _): "Pictures"
        }
    }

    static func monthName(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: date)
        let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "\(names[max(0, min(11, (c.month ?? 1) - 1))]) \(c.year ?? 0)"
    }
}

// MARK: - Writing the pages

/// Turns placed items into folders of projects whose notes read as a condensed digest.
enum DigestWriter {
    /// Notes longer than this are cut, ending with a count of what was left out.
    static let maxNotes = 30_000

    static func folders(items: [CondensedItem], placements: [String: Organizer.Placement],
                        overviews: [Organizer.Placement: String] = [:], pictureNames: [String: String] = [:]) -> [PlannedFolder] {
        var grouped: [String: [String: [CondensedItem]]] = [:]
        for item in items {
            let p = placements[item.id] ?? Organizer.Placement(folder: Organizer.sourceFolder(item), topic: Organizer.leftovers)
            grouped[p.folder, default: [:]][p.topic, default: []].append(item)
        }
        let folderOrder = grouped.keys.sorted { a, b in
            if (a == Organizer.meFolder) != (b == Organizer.meFolder) { return a == Organizer.meFolder }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        return folderOrder.map { name -> PlannedFolder in
            let topics = grouped[name] ?? [:]
            let order = topics.keys.sorted { a, b in
                if (a == Organizer.leftovers) != (b == Organizer.leftovers) { return b == Organizer.leftovers }
                let ca = topics[a]?.count ?? 0, cb = topics[b]?.count ?? 0
                return ca != cb ? ca > cb : a.localizedStandardCompare(b) == .orderedAscending
            }
            let projects = order.map { topic -> PlannedProject in
                let entries = (topics[topic] ?? []).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
                let overview = overviews[Organizer.Placement(folder: name, topic: topic)]
                return PlannedProject(title: topic, notes: notes(topic: topic, entries: entries, overview: overview, pictureNames: pictureNames),
                                      itemIDs: entries.map(\.id),
                                      pictures: entries.compactMap { pictureNames[$0.id] })
            }
            return PlannedFolder(name: name, projects: projects)
        }
    }

    static func notes(topic: String, entries: [CondensedItem], overview: String?, pictureNames: [String: String]) -> String {
        // A memory page is the memory itself, not a digest of one entry.
        if entries.count == 1, let only = entries.first, only.kind == .memory {
            return only.summary
        }
        var head: [String] = []
        let sources = Set(entries.map(\.source.displayName)).sorted().joined(separator: ", ")
        let dates = entries.compactMap(\.date)
        var line = "Imported from \(sources) · \(entries.count) item\(entries.count == 1 ? "" : "s")"
        if let first = dates.min(), let last = dates.max() {
            let a = Organizer.monthName(first), b = Organizer.monthName(last)
            line += " · " + (a == b ? a : "\(a) – \(b)")
        }
        head.append(line)
        if let overview, !overview.isEmpty { head.append(overview) }

        var body = head.joined(separator: "\n\n") + "\n"
        var written = 0
        for entry in entries {
            var block = "\n"
            let date = entry.date.map { Condenser.day($0) + " · " } ?? ""
            block += "• \(date)\(entry.title)"
            if entry.kind == .conversation { block += " (\(entry.source.displayName), \(entry.messageCount) messages)" }
            block += "\n  " + entry.summary.replacingOccurrences(of: "\n", with: "\n  ") + "\n"
            for point in entry.keyPoints { block += "  – \(point)\n" }
            if let picture = pictureNames[entry.id] { block += "  Picture: \(picture)\n" }
            let attached = entry.attachments.filter { !$0.contains("/") }
            if !attached.isEmpty { block += "  Attached: \(attached.joined(separator: ", "))\n" }
            if !entry.duplicateIDs.isEmpty { block += "  (also imported \(entry.duplicateIDs.count) more time\(entry.duplicateIDs.count == 1 ? "" : "s"))\n" }
            if body.count + block.count > maxNotes {
                body += "\n… and \(entries.count - written) more not shown.\n"
                break
            }
            body += block
            written += 1
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
