import Foundation

/// What reading the chosen files produced, before anything is condensed.
struct ImportReadResult: Sendable {
    var items: [ImportedItem] = []
    /// Things skipped or half-read, in words for the person.
    var warnings: [String] = []

    mutating func merge(_ other: ImportReadResult) {
        items += other.items
        warnings += other.warnings
    }
}

/// Reads Claude and ChatGPT data exports, notes and pictures out of a container. The JSON is
/// read loosely (JSONSerialization, every field optional) because neither company promises
/// the shape of its export and both have changed it before.
enum ExportReader {
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff"]
    static let noteExtensions: Set<String> = ["md", "markdown", "txt", "text", "html", "htm"]

    static func read(_ container: any ImportContainer) -> ImportReadResult {
        var result = ImportReadResult()
        var consumed = Set<String>()
        let paths = container.visiblePaths
        let jsonPaths = paths.filter { $0.lowercased().hasSuffix(".json") }

        // JSON is recognized by its shape, not its name: exports name and split their files
        // differently over time (Claude's newer export is one zip per kind, with a file per
        // project, per memory and per design chat). Each file is read once; the small ones
        // that need names from elsewhere (memories, team chats) wait until the end.
        let imageIndex = ChatGPTExport.imageIndex(paths.filter { imageExtensions.contains(ext($0)) })
        var referencedImages = Set<String>()
        var projectNames: [String: String] = [:]
        var pendingMemories: [[String: Any]] = []
        var cloud = ClaudeCloudExport()
        for path in jsonPaths {
            let name = fileName(path)
            // Account details and sign-in history: personal, and nothing to condense.
            if ["users.json", "user.json", "login_history.json", "message_feedback.json",
                "shared_conversations.json", "model_comparisons.json"].contains(name) {
                consumed.insert(path)
                continue
            }
            guard let json = loadJSON(container, path, &result) else { continue }
            if let object = json as? [String: Any], let list = object["claude_code_cloud"] as? [[String: Any]] {
                cloud.add(list, file: name)
                consumed.insert(path)
                continue
            }
            let array: [[String: Any]]
            if let a = json as? [[String: Any]] { array = a } else if let o = json as? [String: Any] { array = [o] } else { continue }
            guard let first = array.first else { continue }
            if first["chat_messages"] != nil {
                result.items += ClaudeExport.conversations(array)
            } else if first["mapping"] != nil {
                let (items, used) = ChatGPTExport.conversations(array, images: imageIndex)
                result.items += items
                referencedImages.formUnion(used)
            } else if first["conversations_memory"] != nil || first["project_memories"] != nil || first["memory_files"] != nil {
                pendingMemories += array
            } else if first["uuid"] != nil, first["prompt_template"] != nil || first["docs"] != nil {
                let (items, names) = ClaudeExport.projects(array)
                result.items += items
                projectNames.merge(names) { a, _ in a }
            } else if first["uuid"] != nil, let messages = first["messages"] as? [[String: Any]],
                      messages.first.map({ $0["content"] is [String: Any] }) ?? true {
                result.items += ClaudeExport.designChats(array)
            } else {
                continue
            }
            consumed.insert(path)
        }
        result.items += ClaudeExport.memories(pendingMemories, projectNames: projectNames)
        result.items += cloud.items()

        // Everything else: notes and pictures. The export's own chat.html is a copy of the
        // conversations, so it is skipped once they were read.
        let readConversations = !consumed.isEmpty
        for path in paths where !consumed.contains(path) {
            let e = ext(path)
            if imageExtensions.contains(e) {
                guard !referencedImages.contains(path) else { continue }
                result.items.append(ImportedItem(
                    id: "file:\(container.displayName)/\(path)", source: .images, kind: .image,
                    title: titleFromFileName(path), date: container.modificationDate(at: path), assetPath: path))
            } else if noteExtensions.contains(e) {
                if readConversations && fileName(path) == "chat.html" { continue }
                guard let data = try? container.data(at: path) else {
                    result.warnings.append("Couldn't read \(path).")
                    continue
                }
                guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { continue }
                let text = (e == "html" || e == "htm") ? TextTools.plainText(fromHTML: raw) : raw
                result.items.append(ImportedItem(
                    id: "file:\(container.displayName)/\(path)", source: .notes, kind: .note,
                    title: noteTitle(text, path: path), date: container.modificationDate(at: path), body: text))
            }
        }
        return result
    }

    // MARK: - Helpers

    static func fileName(_ path: String) -> String { (path as NSString).lastPathComponent.lowercased() }
    static func ext(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }

    static func titleFromFileName(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            .replacingOccurrences(of: "_", with: " ")
    }

    /// A Markdown heading or the first line, else the file name.
    static func noteTitle(_ text: String, path: String) -> String {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(5) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("#") {
                let heading = t.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !heading.isEmpty { return TextTools.clip(heading, 80) }
            }
        }
        return titleFromFileName(path)
    }

    static func loadJSON(_ container: any ImportContainer, _ path: String, _ result: inout ImportReadResult) -> Any? {
        do {
            return try JSONSerialization.jsonObject(with: container.data(at: path))
        } catch {
            result.warnings.append("Couldn't read \(path): \(error.localizedDescription)")
            return nil
        }
    }

    // ISO8601DateFormatter is thread-safe (documented), so one shared copy is fine.
    nonisolated(unsafe) private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let isoPlain = ISO8601DateFormatter()

    /// ISO 8601 strings (Claude) or seconds since 1970 (ChatGPT).
    static func date(_ value: Any?) -> Date? {
        if let n = value as? Double { return Date(timeIntervalSince1970: n) }
        if let n = value as? Int { return Date(timeIntervalSince1970: TimeInterval(n)) }
        guard let s = value as? String else { return nil }
        // Claude writes microseconds; the formatter wants at most milliseconds.
        let trimmed = s.replacingOccurrences(of: "(\\.\\d{3})\\d+", with: "$1", options: .regularExpression)
        return isoFractional.date(from: trimmed) ?? isoPlain.date(from: trimmed)
    }
}

// MARK: - Claude

/// The export from claude.ai (Settings → Privacy → Export data): conversations.json,
/// projects.json, memories.json, users.json.
enum ClaudeExport {
    static func conversations(_ array: [[String: Any]]) -> [ImportedItem] {
        array.compactMap { conversation -> ImportedItem? in
            guard let uuid = conversation["uuid"] as? String else { return nil }
            let messages = conversation["chat_messages"] as? [[String: Any]] ?? []
            var turns: [ImportedTurn] = []
            var attachments: [String] = []
            for message in messages {
                var text = messageText(message)
                for attachment in message["attachments"] as? [[String: Any]] ?? [] {
                    let name = attachment["file_name"] as? String ?? "attachment"
                    attachments.append(name)
                    if let extracted = attachment["extracted_content"] as? String, !extracted.isEmpty {
                        text += "\n\n[Attached: \(name)]\n" + TextTools.clip(extracted, 2_000)
                    }
                }
                for file in message["files"] as? [[String: Any]] ?? [] {
                    if let name = file["file_name"] as? String { attachments.append(name) }
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                turns.append(ImportedTurn(speaker: message["sender"] as? String == "human" ? .me : .assistant, text: trimmed))
            }
            let name = (conversation["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = !name.isEmpty ? name : turns.first.map { TextTools.clip($0.text, 60) } ?? "Untitled conversation"
            var body = ""
            if let summary = conversation["summary"] as? String, !summary.isEmpty { body = summary }
            return ImportedItem(id: "claude:\(uuid)", source: .claude, kind: .conversation, title: title,
                                date: ExportReader.date(conversation["created_at"]), turns: turns, body: body,
                                attachments: attachments)
        }
    }

    /// The text blocks of a message (thinking, tool calls and tool results are left out),
    /// falling back to the older top-level "text".
    static func messageText(_ message: [String: Any]) -> String {
        let blocks = message["content"] as? [[String: Any]] ?? []
        let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        if !texts.isEmpty { return texts.joined(separator: "\n\n") }
        return message["text"] as? String ?? ""
    }

    static func projects(_ array: [[String: Any]]) -> (items: [ImportedItem], names: [String: String]) {
        var names: [String: String] = [:]
        var items: [ImportedItem] = []
        for project in array {
            guard let uuid = project["uuid"] as? String else { continue }
            let name = (project["name"] as? String) ?? "Claude project"
            names[uuid] = name
            var parts: [String] = []
            if let d = project["description"] as? String, !d.isEmpty { parts.append(d) }
            if let p = project["prompt_template"] as? String, !p.isEmpty { parts.append("Instructions:\n" + p) }
            for doc in project["docs"] as? [[String: Any]] ?? [] {
                let file = doc["filename"] as? String ?? "document"
                let content = doc["content"] as? String ?? ""
                parts.append("[\(file)]\n" + TextTools.clip(content, 3_000))
            }
            guard !parts.isEmpty else { continue }
            items.append(ImportedItem(id: "claude-project:\(uuid)", source: .claude, kind: .project, title: name,
                                      date: ExportReader.date(project["created_at"]), body: parts.joined(separator: "\n\n")))
        }
        return (items, names)
    }

    static func memories(_ array: [[String: Any]], projectNames: [String: String]) -> [ImportedItem] {
        var items: [ImportedItem] = []
        for (index, entry) in array.enumerated() {
            if let general = entry["conversations_memory"] as? String, !general.isEmpty {
                items.append(ImportedItem(id: "claude-memory:\(index)", source: .claude, kind: .memory,
                                          title: "What Claude remembers about me", body: general))
            }
            for (uuid, text) in entry["project_memories"] as? [String: String] ?? [:] where !text.isEmpty {
                let name = projectNames[uuid] ?? "a project"
                items.append(ImportedItem(id: "claude-memory:\(uuid)", source: .claude, kind: .memory,
                                          title: "Claude's memory of \(name)", body: text))
            }
            // Memory files Claude kept: one item each, titled by their path.
            for file in entry["memory_files"] as? [[String: Any]] ?? [] {
                guard let path = file["path"] as? String, let content = file["content"] as? String,
                      !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                items.append(ImportedItem(id: "claude-memory-file:\(path)", source: .claude, kind: .memory,
                                          title: "Claude memory: " + ExportReader.titleFromFileName(path),
                                          date: ExportReader.date(file["updated_at"]), body: content))
            }
        }
        return items
    }
}

extension ClaudeExport {
    /// Claude Design chats: an object per chat, each message's text in content.content.
    static func designChats(_ array: [[String: Any]]) -> [ImportedItem] {
        array.compactMap { chat -> ImportedItem? in
            guard let uuid = chat["uuid"] as? String else { return nil }
            var turns: [ImportedTurn] = []
            for message in chat["messages"] as? [[String: Any]] ?? [] {
                let inner = message["content"] as? [String: Any]
                let text = (inner?["content"] as? String) ?? (message["content"] as? String) ?? (message["text"] as? String) ?? ""
                let role = (message["role"] as? String) ?? (inner?["role"] as? String) ?? ""
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                turns.append(ImportedTurn(speaker: role == "user" || role == "human" ? .me : .assistant, text: trimmed))
            }
            let rawTitle = (chat["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var title = !rawTitle.isEmpty ? rawTitle : turns.first.map { TextTools.clip($0.text, 60) } ?? "Design chat"
            if let project = (chat["project"] as? [String: Any])?["name"] as? String, !project.isEmpty, rawTitle.isEmpty {
                title = project
            }
            return ImportedItem(id: "claude-design:\(uuid)", source: .claude, kind: .conversation, title: title,
                                date: ExportReader.date(chat["created_at"]), turns: turns)
        }
    }
}

/// Claude's shared project chats ("claude_code_cloud" files): channel messages become one
/// conversation per channel, channel memory files become memories. Session transcripts,
/// agents and file listings are left out (tool calls and metadata, not your words).
struct ClaudeCloudExport {
    private var channelNames: [String: String] = [:]
    private var messages: [[String: Any]] = []
    private var memoryFiles: [[String: Any]] = []

    mutating func add(_ list: [[String: Any]], file: String) {
        switch file {
        case "channels.json":
            for channel in list {
                guard let id = channel["channel_id"] as? String else { continue }
                channelNames[id] = (channel["content"] as? [String: Any])?["name"] as? String
            }
        case "messages.json": messages += list
        case "channel_memory_files.json": memoryFiles += list
        default: break
        }
    }

    func items() -> [ImportedItem] {
        var items: [ImportedItem] = []
        var byChannel: [String: [[String: Any]]] = [:]
        for m in messages { byChannel[m["channel_id"] as? String ?? "", default: []].append(m) }
        for (channel, list) in byChannel {
            let sorted = list.sorted { (($0["created_at"] as? String) ?? "") < (($1["created_at"] as? String) ?? "") }
            let turns = sorted.compactMap { m -> ImportedTurn? in
                guard let text = (m["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
                return ImportedTurn(speaker: m["author_agent_id"] is String ? .assistant : .me, text: text)
            }
            guard !turns.isEmpty else { continue }
            let name = channelNames[channel].flatMap { $0.isEmpty ? nil : $0 } ?? "Project chat"
            items.append(ImportedItem(id: "claude-channel:\(channel)", source: .claude, kind: .conversation,
                                      title: name, date: ExportReader.date(sorted.first?["created_at"]), turns: turns))
        }
        for file in memoryFiles {
            guard let content = file["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let path = file["path"] as? String ?? "memory"
            let channel = (file["channel"] as? String).flatMap { channelNames[$0] } ?? ""
            items.append(ImportedItem(id: "claude-channel-memory:\(file["channel"] as? String ?? ""):\(path)", source: .claude,
                                      kind: .memory,
                                      title: "Project memory: " + (channel.isEmpty ? "" : channel + " · ") + ExportReader.titleFromFileName(path),
                                      date: ExportReader.date(file["updated_at"]), body: content))
        }
        return items
    }
}

// MARK: - ChatGPT

/// The export from ChatGPT (Settings → Data controls → Export data): conversations.json, whose
/// conversations are trees of messages (every edit or regenerate is a branch), plus the
/// pictures uploaded or generated, named after their file IDs.
enum ChatGPTExport {
    /// Picture paths by the file ID at the start of their name ("file-AbC123-photo.png").
    static func imageIndex(_ paths: [String]) -> [String: String] {
        var index: [String: String] = [:]
        for path in paths {
            let name = (path as NSString).lastPathComponent
            guard name.hasPrefix("file-") || name.hasPrefix("file_") else { continue }
            // Older exports: "file-<id>-<name>.png"; newer ones: "file_<id>-<name>.png".
            let id = name.hasPrefix("file-")
                ? name.split(whereSeparator: { $0 == "-" || $0 == "." }).prefix(2).joined(separator: "-")
                : String(name.split(whereSeparator: { $0 == "-" || $0 == "." }).first ?? "")
            index[id] = path
            index[(name as NSString).deletingPathExtension] = path
        }
        return index
    }

    static func conversations(_ array: [[String: Any]], images: [String: String]) -> (items: [ImportedItem], usedImages: Set<String>) {
        var items: [ImportedItem] = []
        var used = Set<String>()
        var instructions = Set<String>()
        for conversation in array {
            guard let mapping = conversation["mapping"] as? [String: [String: Any]] else { continue }
            let id = conversation["conversation_id"] as? String ?? conversation["id"] as? String
                ?? "\(conversation["title"] as? String ?? "")-\(conversation["create_time"] ?? "")"
            var turns: [ImportedTurn] = []
            var attachments: [String] = []
            for node in shownBranch(mapping, current: conversation["current_node"] as? String) {
                guard let message = node["message"] as? [String: Any] else { continue }
                let metadata = message["metadata"] as? [String: Any] ?? [:]
                if metadata["is_visually_hidden_from_conversation"] as? Bool == true { continue }
                let role = (message["author"] as? [String: Any])?["role"] as? String
                let content = message["content"] as? [String: Any] ?? [:]
                if content["content_type"] as? String == "user_editable_context" {
                    for key in ["user_profile", "user_instructions"] {
                        if let text = content[key] as? String, !text.isEmpty { instructions.insert(text) }
                    }
                    continue
                }
                guard role == "user" || role == "assistant" else { continue }
                let (text, pointers) = contentText(content)
                for pointer in pointers {
                    let fileID = pointer.components(separatedBy: "://").last ?? pointer
                    if let path = images[fileID] {
                        attachments.append(path)
                        used.insert(path)
                    }
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                turns.append(ImportedTurn(speaker: role == "user" ? .me : .assistant, text: trimmed))
            }
            let rawTitle = (conversation["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = !rawTitle.isEmpty ? rawTitle : turns.first.map { TextTools.clip($0.text, 60) } ?? "Untitled conversation"
            items.append(ImportedItem(id: "chatgpt:\(id)", source: .chatGPT, kind: .conversation, title: title,
                                      date: ExportReader.date(conversation["create_time"]), turns: turns,
                                      attachments: attachments))
        }
        if !instructions.isEmpty {
            items.append(ImportedItem(id: "chatgpt-instructions", source: .chatGPT, kind: .memory,
                                      title: "My ChatGPT custom instructions",
                                      body: instructions.sorted().joined(separator: "\n\n")))
        }
        return (items, used)
    }

    /// The branch that was showing: from `current` up to the root, then reversed. Without a
    /// current node, the branch ending at the newest leaf.
    static func shownBranch(_ mapping: [String: [String: Any]], current: String?) -> [[String: Any]] {
        var start = current.flatMap { mapping[$0] != nil ? $0 : nil }
        if start == nil {
            let leaves = mapping.filter { ($0.value["children"] as? [String] ?? []).isEmpty }
            start = leaves.max { a, b in createTime(a.value) < createTime(b.value) }?.key
        }
        var nodes: [[String: Any]] = []
        var seen = Set<String>()
        var cursor = start
        while let id = cursor, let node = mapping[id], !seen.contains(id) {
            seen.insert(id)
            nodes.append(node)
            cursor = node["parent"] as? String
        }
        return nodes.reversed()
    }

    private static func createTime(_ node: [String: Any]) -> Double {
        ((node["message"] as? [String: Any])?["create_time"] as? Double) ?? 0
    }

    /// The text of a message and the file pointers of pictures in it.
    static func contentText(_ content: [String: Any]) -> (String, [String]) {
        var texts: [String] = []
        var pointers: [String] = []
        switch content["content_type"] as? String {
        case "code", "execution_output":
            if let t = content["text"] as? String { texts.append(t) }
        default:
            for part in content["parts"] as? [Any] ?? [] {
                if let s = part as? String {
                    texts.append(s)
                } else if let dict = part as? [String: Any] {
                    if let pointer = dict["asset_pointer"] as? String { pointers.append(pointer) }
                    if let t = dict["text"] as? String { texts.append(t) }
                }
            }
            if texts.isEmpty, let t = content["text"] as? String { texts.append(t) }
        }
        return (texts.joined(separator: "\n"), pointers)
    }
}
