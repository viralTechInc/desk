import Foundation

struct ImportOptions: Sendable {
    /// Ask the model to describe pictures (only when it can see them).
    var describeImages = true
    /// Write a short overview at the top of each project that gathers several items.
    var writeOverviews = true
    /// Requests running at once: more for cloud models, one for a model on this computer.
    var maxConcurrent = 4
}

struct ImportProgress: Sendable, Equatable {
    enum Phase: String, Sendable {
        case reading, deduplicating, condensing, profiling, organizing, writing, done

        var title: String {
            switch self {
            case .reading: "Reading your files"
            case .deduplicating: "Removing duplicates"
            case .condensing: "Condensing"
            case .profiling: "Writing “About me”"
            case .organizing: "Sorting into folders"
            case .writing: "Writing the pages"
            case .done: "Ready"
            }
        }
    }

    var phase: Phase
    var done = 0
    var total = 0
}

struct ImportStats: Codable, Sendable, Hashable {
    var read: [ImportSource: Int] = [:]
    var conversations = 0
    var notes = 0
    var pictures = 0
    var memories = 0
    var duplicatesRemoved = 0
    var emptySkipped = 0
    var alreadyImported = 0
    var condensedByModel = 0
    var condensedLocally = 0
    var modelFailures = 0
    var firstModelError: String?
    var sortedByModel = false
    var warnings: [String] = []
}

/// What the import will add to Projects; nothing is written until the person says so.
struct ImportPlan: Sendable {
    var folders: [PlannedFolder]
    var stats: ImportStats
    /// Item IDs and the fingerprints of what was imported, for the ledger.
    var ledgerEntries: [String: UInt64]
    var modelName: String?

    var projectCount: Int { folders.reduce(0) { $0 + $1.projects.count } }
}

/// The whole import: read → drop duplicates and what was imported before → condense → write
/// "About me" → sort into folders → write the pages. The result is a plan the person looks at
/// before anything reaches their planner.
struct LifeImporter: Sendable {
    var model: (any ImportLanguageModel)?
    var options = ImportOptions()
    /// Where kept pictures are copied (nil: not copied, as in tests).
    var picturesFolder: URL?

    func run(_ containers: [any ImportContainer], ledger: [String: UInt64] = [:],
             progress: @escaping @Sendable (ImportProgress) -> Void = { _ in }) async throws -> ImportPlan {
        var stats = ImportStats()

        // Read.
        progress(ImportProgress(phase: .reading, done: 0, total: containers.count))
        var items: [ImportedItem] = []
        var origin: [String: Int] = [:]
        for (index, container) in containers.enumerated() {
            try Task.checkCancellation()
            let result = ExportReader.read(container)
            for item in result.items { origin[item.id] = index }
            items += result.items
            stats.warnings += result.warnings
            progress(ImportProgress(phase: .reading, done: index + 1, total: containers.count))
        }
        for item in items { stats.read[item.source, default: 0] += 1 }
        guard !items.isEmpty else { throw LifeImportError.nothingFound }

        // Duplicates, empty items, and what an earlier import already brought in.
        progress(ImportProgress(phase: .deduplicating))
        stats.emptySkipped = items.filter(\.isEmpty).count
        let originMap = origin
        let pictureKey: @Sendable (ImportedItem) -> UInt64? = { item in
            guard let path = item.assetPath, let i = originMap[item.id],
                  let data = try? containers[i].data(at: path) else { return nil }
            return TextTools.fnv1a(data.prefix(1 << 20)) ^ UInt64(data.count)
        }
        let dedup = Deduplicator.run(items, imageKey: pictureKey)
        stats.duplicatesRemoved = dedup.removedCount
        var fingerprints: [String: UInt64] = [:]
        var fresh: [ImportedItem] = []
        for item in dedup.kept {
            let fingerprint = TextTools.fnv1a(item.normalizedText)
            fingerprints[item.id] = fingerprint
            if ledger[item.id] == fingerprint { stats.alreadyImported += 1 } else { fresh.append(item) }
        }
        try Task.checkCancellation()

        // Condense, a few at a time.
        progress(ImportProgress(phase: .condensing, done: 0, total: fresh.count))
        let condenser = Condenser(model: model)
        let limit = max(1, model?.isLocal == true ? 1 : options.maxConcurrent)
        let describe = options.describeImages && model?.supportsImages == true
        let pending = fresh
        var condensed = [CondensedItem?](repeating: nil, count: pending.count)
        var finished = 0
        // The work for item i, built outside the group so it captures only constants.
        func work(_ i: Int) -> @Sendable () async -> (Int, CondensedItem, Condenser.Outcome) {
            let item = pending[i]
            let container = originMap[item.id].map { containers[$0] }
            return {
                var data: Data?
                var mime: String?
                if describe, item.kind == .image, let path = item.assetPath, let container {
                    data = try? container.data(at: path)
                    mime = Self.mimeType(path)
                }
                let (c, outcome) = await condenser.condense(item, imageData: data, imageMIME: mime)
                return (i, c, outcome)
            }
        }
        try await withThrowingTaskGroup(of: (Int, CondensedItem, Condenser.Outcome).self) { group in
            var next = 0
            while next < min(limit, pending.count) { group.addTask(operation: work(next)); next += 1 }
            while let result = try await group.next() {
                try Task.checkCancellation()
                let (i, outcome) = (result.0, result.2)
                var c = result.1
                c.duplicateIDs = dedup.folded[c.id] ?? []
                condensed[i] = c
                switch outcome {
                case .model: stats.condensedByModel += 1
                case .local: stats.condensedLocally += 1
                case .modelFailed(let message):
                    stats.condensedLocally += 1
                    stats.modelFailures += 1
                    if stats.firstModelError == nil { stats.firstModelError = message }
                }
                finished += 1
                progress(ImportProgress(phase: .condensing, done: finished, total: pending.count))
                if next < pending.count { group.addTask(operation: work(next)); next += 1 }
            }
        }
        var kept = condensed.compactMap { $0 }
        for item in kept {
            switch item.kind {
            case .conversation, .project: stats.conversations += 1
            case .note: stats.notes += 1
            case .image: stats.pictures += 1
            case .memory: stats.memories += 1
            }
        }

        // About me: every memory plus every fact noticed, merged into one page.
        progress(ImportProgress(phase: .profiling))
        let memories = fresh.filter { $0.kind == .memory }
        let facts = kept.flatMap(\.aboutMe)
        if !memories.isEmpty || !facts.isEmpty {
            let profile = await ProfileWriter.write(memories: memories, facts: facts, model: model)
            kept.append(CondensedItem(id: "profile", source: memories.first?.source ?? .claude, kind: .memory,
                                      title: "About me", date: Date(), summary: profile.text, byModel: profile.byModel))
        }
        try Task.checkCancellation()

        // Folders.
        progress(ImportProgress(phase: .organizing))
        let organizer = Organizer(model: model)
        let (placements, sortedByModel) = await organizer.place(kept) { done, total in
            progress(ImportProgress(phase: .organizing, done: done, total: total))
        }
        stats.sortedByModel = sortedByModel
        try Task.checkCancellation()

        // Pictures into Desk's own folder, then the pages.
        progress(ImportProgress(phase: .writing))
        var pictureNames: [String: String] = [:]
        if let picturesFolder {
            try? FileManager.default.createDirectory(at: picturesFolder, withIntermediateDirectories: true)
            for item in kept where item.kind == .image {
                guard let path = item.assetPath, let i = origin[item.id], let data = try? containers[i].data(at: path) else { continue }
                let name = Self.uniqueName((path as NSString).lastPathComponent, in: picturesFolder)
                if (try? data.write(to: picturesFolder.appendingPathComponent(name))) != nil { pictureNames[item.id] = name }
            }
        }
        var overviews: [Organizer.Placement: String] = [:]
        if let model, options.writeOverviews {
            overviews = await Self.overviews(kept, placements: placements, model: model)
        }
        let folders = DigestWriter.folders(items: kept, placements: placements, overviews: overviews, pictureNames: pictureNames)
        progress(ImportProgress(phase: .done))

        var ledgerEntries: [String: UInt64] = [:]
        for item in fresh { ledgerEntries[item.id] = fingerprints[item.id] }
        for (keeper, others) in dedup.folded where ledgerEntries[keeper] != nil {
            for id in others { ledgerEntries[id] = fingerprints[keeper] ?? 0 }
        }
        return ImportPlan(folders: folders, stats: stats, ledgerEntries: ledgerEntries, modelName: model?.name)
    }

    /// Two to four sentences on top of each project that gathers several items: what it is
    /// about overall and what is still open.
    static func overviews(_ items: [CondensedItem], placements: [String: Organizer.Placement],
                          model: any ImportLanguageModel) async -> [Organizer.Placement: String] {
        var groups: [Organizer.Placement: [CondensedItem]] = [:]
        for item in items {
            guard let p = placements[item.id], item.kind != .memory, p.topic != Organizer.leftovers else { continue }
            groups[p, default: []].append(item)
        }
        let budget = max(4_000, min(model.contextCharacters / 2, 40_000))
        var result: [Organizer.Placement: String] = [:]
        for (placement, entries) in groups where entries.count >= 2 {
            if Task.isCancelled { break }
            let listing = entries.map { "- \($0.title): \($0.summary)" }.joined(separator: "\n")
            let prompt = """
                These are a person's records about “\(placement.topic)” (\(placement.folder)):

                \(TextTools.clip(listing, budget))

                In 2 to 4 sentences, in the person's language: what this is about overall, where it \
                stands now, and what is still open. Plain text only.
                """
            if let text = try? await model.complete(system: "You write short, concrete overviews of a person's own notes.", prompt: prompt, maxTokens: 1_500) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result[placement] = trimmed }
            }
        }
        return result
    }

    static func mimeType(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "heic", "heif": "image/heic"
        case "tif", "tiff": "image/tiff"
        default: "application/octet-stream"
        }
    }

    static func uniqueName(_ name: String, in folder: URL) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        return candidate
    }
}

/// Which items earlier imports brought in, so importing the same export again only adds what
/// is new or changed. Kept beside the planner, never synced or backed up.
enum ImportLedger {
    static func url() -> URL? {
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true) else { return nil }
        return base.appendingPathComponent("Desk/Imported/ledger.json")
    }

    static func picturesFolder() -> URL? {
        url()?.deletingLastPathComponent().appendingPathComponent("Pictures", isDirectory: true)
    }

    static func load() -> [String: UInt64] {
        guard let url = url(), let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: UInt64].self, from: data)) ?? [:]
    }

    static func record(_ entries: [String: UInt64]) {
        guard let url = url(), !entries.isEmpty else { return }
        var all = load()
        all.merge(entries) { _, new in new }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
    }
}
