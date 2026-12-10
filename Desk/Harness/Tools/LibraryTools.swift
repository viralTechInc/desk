import Foundation

/// The person's library: an ordinary folder of folders, Markdown notes and images that the
/// assistant may read and organize (imports land in `Inbox/`, facts it keeps go to
/// `Memory/`). Every path a tool takes is relative to the root and cannot leave it.
/// Deleting moves things to `.trash/` inside the library, never out of existence.
public struct LibraryWorkspace: Sendable {
    public let root: URL

    public static let inboxFolder = "Inbox"
    public static let memoryFolder = "Memory"
    public static let memoryNote = "Memory/About me.md"
    public static let trashFolder = ".trash"

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    /// Creates the root and its standard folders when they are missing.
    public func prepare() throws {
        let fm = FileManager.default
        for folder in ["", Self.inboxFolder, Self.memoryFolder] {
            try fm.createDirectory(at: root.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
        }
    }

    /// The file URL for a library path, refusing anything that would land outside the root.
    public func url(for path: String) throws -> URL {
        let cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleaned.isEmpty || cleaned == "." { return root }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.contains("..") else { throw ToolFailure("Paths cannot go above the library: \(path)") }
        let url = root.appendingPathComponent(cleaned).standardizedFileURL
        guard url.path == root.path || url.path.hasPrefix(root.path + "/") else {
            throw ToolFailure("That path is outside the library: \(path)")
        }
        return url
    }

    public func relativePath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(root.path) else { return url.lastPathComponent }
        return String(path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func exists(_ url: URL) -> (exists: Bool, isFolder: Bool) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return (exists, isDirectory.boolValue)
    }

    static let textExtensions: Set<String> = ["md", "markdown", "txt", "json", "csv", "html", "htm", "xml", "yaml", "yml"]

    static func isText(_ url: URL) -> Bool { textExtensions.contains(url.pathExtension.lowercased()) }

    // MARK: - Tools

    /// The library tools. `canSeeImages`: offer view_image only to models that read images.
    public func tools(canSeeImages: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) -> [any HarnessTool] {
        var tools: [any HarnessTool] = [list, read, search, createFolder, writeNote, move, remember(now: now), delete]
        if canSeeImages { tools.append(viewImage) }
        return tools
    }

    var list: FunctionTool {
        FunctionTool(
            name: "library_list",
            description: "List what is in a folder of the person's library (folders first, then files with their size). Start here; the root holds Inbox (new imports waiting to be sorted) and Memory (what you keep about the person).",
            effect: .read,
            schema: ToolSchema.object([
                .string("path", "Folder inside the library; empty for the root."),
                .boolean("recursive", "Also list everything below, up to 300 entries."),
            ])
        ) { args in
            let folder = try self.url(for: args.string("path") ?? "")
            guard self.exists(folder).isFolder else { throw ToolFailure("No folder at “\(args.string("path") ?? "")”.") }
            let fm = FileManager.default
            var entries: [JSONValue] = []
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
            let urls: [URL]
            if args.bool("recursive") == true {
                let enumerator = fm.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
                urls = (enumerator?.allObjects as? [URL] ?? []).prefix(300).map { $0 }
            } else {
                urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            }
            for url in urls.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isFolder = values?.isDirectory ?? false
                var entry: [String: JSONValue] = ["path": .string(self.relativePath(url)), "kind": isFolder ? "folder" : "file"]
                if !isFolder { entry["bytes"] = .number(Double(values?.fileSize ?? 0)) }
                entries.append(.object(entry))
            }
            entries.sort { ($0["kind"]?.stringValue ?? "") > ($1["kind"]?.stringValue ?? "") }
            return .json(["folder": .string(self.relativePath(folder)), "entries": .array(entries)])
        }
    }

    var read: FunctionTool {
        FunctionTool(
            name: "library_read",
            description: "Read a text file (note, export, transcript) from the library. Long files come back in parts: pass offset to read on.",
            effect: .read,
            schema: ToolSchema.object([
                .string("path", "The file.", required: true),
                .integer("offset", "Character to start from (default 0)."),
                .integer("max_chars", "How much to return (default 20000, at most 60000)."),
            ])
        ) { args in
            let url = try self.url(for: try args.require("path"))
            let state = self.exists(url)
            guard state.exists, !state.isFolder else { throw ToolFailure("No file at “\(args.string("path") ?? "")”.") }
            guard Self.isText(url) else {
                throw ToolFailure("That is not a text file. Use library_view_image for images.")
            }
            let data = try Data(contentsOf: url)
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let offset = max(0, args.int("offset") ?? 0)
            let limit = min(max(1, args.int("max_chars") ?? 20_000), 60_000)
            guard offset < text.count || text.isEmpty else { throw ToolFailure("The file has only \(text.count) characters.") }
            let start = text.index(text.startIndex, offsetBy: min(offset, text.count))
            let end = text.index(start, offsetBy: min(limit, text.distance(from: start, to: text.endIndex)))
            let next = text.distance(from: text.startIndex, to: end)
            var result: [String: JSONValue] = ["path": .string(self.relativePath(url)), "total_chars": .number(Double(text.count)), "text": .string(String(text[start..<end]))]
            if next < text.count { result["next_offset"] = .number(Double(next)) }
            return .json(.object(result))
        }
    }

    var viewImage: FunctionTool {
        FunctionTool(
            name: "library_view_image",
            description: "Look at an image in the library, to describe it, read text in it, or decide where it belongs.",
            effect: .read,
            schema: ToolSchema.object([.string("path", "The image file (jpg, png, gif or webp).", required: true)])
        ) { args in
            let url = try self.url(for: try args.require("path"))
            guard let mime = ImageInput.mimeType(forExtension: url.pathExtension) else { throw ToolFailure("Not an image a model can read: \(url.lastPathComponent)") }
            let data = try Data(contentsOf: url)
            guard data.count <= 5_000_000 else { throw ToolFailure("The image is over 5 MB; it needs to be made smaller first.") }
            return ToolOutput("Image \(self.relativePath(url)), \(data.count / 1024) KB.", images: [ImageInput(data: data, mimeType: mime)])
        }
    }

    var search: FunctionTool {
        FunctionTool(
            name: "library_search",
            description: "Find files whose name or text contains all the given words (case-insensitive). Returns paths with a short excerpt.",
            effect: .read,
            schema: ToolSchema.object([
                .string("query", "Words to look for.", required: true),
                .string("path", "Folder to search in; empty for the whole library."),
            ])
        ) { args in
            let words = try args.require("query").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            let folder = try self.url(for: args.string("path") ?? "")
            let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            var hits: [JSONValue] = []
            while let url = enumerator?.nextObject() as? URL, hits.count < 40 {
                let name = url.lastPathComponent.lowercased()
                var excerpt = ""
                var haystack = name
                if Self.isText(url), let text = try? String(contentsOf: url, encoding: .utf8) {
                    haystack += "\n" + text.lowercased()
                    if let first = words.first, let range = text.range(of: first, options: .caseInsensitive) {
                        let lower = text.index(range.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
                        let upper = text.index(range.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
                        excerpt = String(text[lower..<upper]).replacingOccurrences(of: "\n", with: " ")
                    }
                }
                guard words.allSatisfy({ haystack.contains($0) }) else { continue }
                hits.append(["path": .string(self.relativePath(url)), "excerpt": .string(excerpt)])
            }
            return .json(["matches": .array(hits)])
        }
    }

    var createFolder: FunctionTool {
        FunctionTool(
            name: "library_create_folder",
            description: "Make a folder (and any missing parents) in the library, e.g. “Travel/Japan 2025”.",
            effect: .write,
            schema: ToolSchema.object([.string("path", "The new folder.", required: true)])
        ) { args in
            let url = try self.url(for: try args.require("path"))
            guard url != self.root else { throw ToolFailure("Give the folder a name.") }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return ToolOutput("Folder ready: \(self.relativePath(url))")
        }
    }

    var writeNote: FunctionTool {
        FunctionTool(
            name: "library_write_note",
            description: "Write a Markdown note. mode “create” (default) refuses to overwrite; “append” adds to the end of an existing note (or starts it); “replace” overwrites it, which needs the person's yes. Missing folders are made. “.md” is added when the path has no extension.",
            effect: .write,
            schema: ToolSchema.object([
                .string("path", "Where the note goes, e.g. “People/Marie.md”.", required: true),
                .string("text", "The Markdown text.", required: true),
                .oneOf("mode", ["create", "append", "replace"], "How to write (default create)."),
            ])
        ) { args in
            var path = try args.require("path")
            if (path as NSString).pathExtension.isEmpty { path += ".md" }
            let url = try self.url(for: path)
            guard Self.isText(url) else { throw ToolFailure("Notes must be text files (.md or .txt).") }
            let text = args.string("text") ?? ""
            let mode = args.string("mode") ?? "create"
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let state = self.exists(url)
            if state.isFolder { throw ToolFailure("“\(path)” is a folder.") }
            switch mode {
            case "append" where state.exists:
                let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let joiner = old.isEmpty || old.hasSuffix("\n\n") ? "" : (old.hasSuffix("\n") ? "\n" : "\n\n")
                try (old + joiner + text).write(to: url, atomically: true, encoding: .utf8)
                return ToolOutput("Added to \(self.relativePath(url)).")
            case "create" where state.exists:
                throw ToolFailure("“\(self.relativePath(url))” already exists. Use mode append, or replace with the person's yes.")
            case "replace" where state.exists:
                try self.moveToTrash(url, copyOnly: true)
                try text.write(to: url, atomically: true, encoding: .utf8)
                return ToolOutput("Replaced \(self.relativePath(url)) (the old text is in .trash).")
            default:
                try text.write(to: url, atomically: true, encoding: .utf8)
                return ToolOutput("Wrote \(self.relativePath(url)).")
            }
        }
    }

    var move: FunctionTool {
        FunctionTool(
            name: "library_move",
            description: "Move or rename a file or folder inside the library. If “to” is an existing folder, the item goes into it. Never overwrites.",
            effect: .write,
            schema: ToolSchema.object([
                .string("from", "What to move.", required: true),
                .string("to", "The new path, or a folder to move it into.", required: true),
            ])
        ) { args in
            let from = try self.url(for: try args.require("from"))
            guard from != self.root else { throw ToolFailure("The library itself cannot move.") }
            guard self.exists(from).exists else { throw ToolFailure("Nothing at “\(args.string("from") ?? "")”.") }
            var to = try self.url(for: try args.require("to"))
            if self.exists(to).isFolder { to = to.appendingPathComponent(from.lastPathComponent) }
            guard !self.exists(to).exists else { throw ToolFailure("“\(self.relativePath(to))” already exists.") }
            guard !to.path.hasPrefix(from.path + "/") else { throw ToolFailure("A folder cannot go inside itself.") }
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: from, to: to)
            return ToolOutput("Moved \(self.relativePath(from)) → \(self.relativePath(to)).")
        }
    }

    func remember(now: @escaping @Sendable () -> Date) -> FunctionTool {
        FunctionTool(
            name: "memory_remember",
            description: "Keep a lasting fact about the person (preferences, people, projects, routines, important dates) in Memory/About me.md, so later conversations know it. One short sentence per fact; check library_read on that note first to avoid repeats.",
            effect: .write,
            schema: ToolSchema.object([
                .string("fact", "The fact, in one sentence.", required: true),
                .string("topic", "A heading to file it under, e.g. People, Work, Health, Preferences."),
            ])
        ) { args in
            let fact = try args.require("fact").trimmingCharacters(in: .whitespacesAndNewlines)
            let topic = (args.string("topic") ?? "General").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = try self.url(for: Self.memoryNote)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var text = (try? String(contentsOf: url, encoding: .utf8)) ?? "# About me\n"
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            let line = "- \(fact) (\(formatter.string(from: now())))"
            let heading = "## \(topic.isEmpty ? "General" : topic)"
            if let range = text.range(of: heading + "\n") {
                // Insert at the end of that section: before the next heading, or at the end.
                let rest = text[range.upperBound...]
                let insertAt = rest.range(of: "\n## ")?.lowerBound ?? text.endIndex
                let before = text[..<insertAt]
                let needsBreak = !before.hasSuffix("\n")
                text.insert(contentsOf: (needsBreak ? "\n" : "") + line + "\n", at: insertAt)
            } else {
                if !text.hasSuffix("\n") { text += "\n" }
                text += "\n\(heading)\n\(line)\n"
            }
            try text.write(to: url, atomically: true, encoding: .utf8)
            return ToolOutput("Remembered under \(topic).")
        }
    }

    var delete: FunctionTool {
        FunctionTool(
            name: "library_delete",
            description: "Move a file or folder to the library's trash (.trash). Needs the person's yes.",
            effect: .destructive,
            schema: ToolSchema.object([.string("path", "What to remove.", required: true)])
        ) { args in
            let url = try self.url(for: try args.require("path"))
            guard url != self.root else { throw ToolFailure("The library itself cannot be deleted.") }
            guard self.exists(url).exists else { throw ToolFailure("Nothing at “\(args.string("path") ?? "")”.") }
            try self.moveToTrash(url, copyOnly: false)
            return ToolOutput("Moved \(self.relativePath(url)) to .trash.")
        }
    }

    /// Keeps a copy (or moves the item) into `.trash/<timestamp>/<path>`.
    func moveToTrash(_ url: URL, copyOnly: Bool) throws {
        let stamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let destination = root.appendingPathComponent(Self.trashFolder).appendingPathComponent(stamp).appendingPathComponent(relativePath(url))
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if copyOnly { try FileManager.default.copyItem(at: url, to: destination) } else { try FileManager.default.moveItem(at: url, to: destination) }
    }
}
