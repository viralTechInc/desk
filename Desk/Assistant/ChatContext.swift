import Foundation

/// Something the person chose to share with the model in a chat: a project, a whole project
/// folder, a meeting transcript, a subject of the memory, or a file from the Desk Library. Nothing else leaves Desk unless the chat's access lets the model look.
enum ChatSource: Hashable, Codable, Sendable {
    case project(UUID)
    case folder(UUID)
    case meeting(UUID)
    case file(String)   // a path inside the library
    case memory(String) // a subject of Desk's memory
}

/// One chosen source, written out as the model will read it.
struct ChatPiece: Identifiable, Hashable, Sendable {
    let source: ChatSource
    let title: String
    let kind: String
    let text: String
    /// True when the text was shortened to fit `ChatContext.perItemLimit`.
    let truncated: Bool
    var id: ChatSource { source }
    var characters: Int { text.count }
}

/// What the model may reach in a chat.
enum ChatAccess: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Only the items the person picked are sent; the model can add events and to-dos but sees nothing else.
    case pickedOnly
    /// The model may also look through Projects, to-dos, mail, meetings and the library on its
    /// own. It can add events and to-dos, and changes nothing else.
    case canLook
    /// The model may look, file and organize; it asks before removing or overwriting.
    case canOrganize

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pickedOnly: "Only what I pick"
        case .canLook: "Can look at my Desk"
        case .canOrganize: "Can look and organize"
        }
    }

    var detail: String {
        switch self {
        case .pickedOnly: "The model sees your messages and the items you pick, nothing else unless you turn on your memory below. It can add events to your calendar, to-dos to your board and things you tell it to your memory."
        case .canLook: "It may also read your Projects, to-dos, calendar, meeting transcripts, Desk Library and connected mail on its own; what it reads is sent to the model you chose. It can add events, to-dos and memories, and changes nothing else."
        case .canOrganize: "It may read all of that, mail included, and also file and write notes, change to-dos and memories, and add events; what it reads is sent to the model you chose. It asks before deleting or overwriting. Mail is only ever read."
        }
    }

    var symbol: String {
        switch self {
        case .pickedOnly: "hand.raised"
        case .canLook: "eye"
        case .canOrganize: "folder.badge.gearshape"
        }
    }
}

/// The items a person can pick from, and how each one is written out for the model.
@MainActor
struct ChatContext {
    /// Longest text sent for one item; longer notes and transcripts are cut with a note saying so.
    static let perItemLimit = 60_000

    let store: PlannerStore?
    let library: LibraryWorkspace

    private var memories: MemoryStore { MemoryStore(root: library.root) }

    struct Choice: Identifiable, Hashable {
        let source: ChatSource
        let title: String
        let detail: String
        var id: ChatSource { source }
    }

    struct ChoiceGroup: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let choices: [Choice]
    }

    // MARK: What can be picked

    func groups(matching query: String = "") -> [ChoiceGroup] {
        var groups: [ChoiceGroup] = []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func keep(_ c: Choice) -> Bool {
            q.isEmpty || c.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }

        let subjects = ((try? memories.subjects()) ?? []).map {
            Choice(source: .memory($0.name), title: $0.name, detail: $0.count == 1 ? "1 memory" : "\($0.count) memories")
        }.filter(keep)
        if !subjects.isEmpty { groups.append(ChoiceGroup(id: "subjects", title: "Memory", symbol: "brain", choices: subjects)) }

        let memory = libraryFiles(under: LibraryWorkspace.memoryFolder)
        let me = memory.filter(keep)
        if !me.isEmpty { groups.append(ChoiceGroup(id: "memory", title: "About me", symbol: "person.crop.circle", choices: me)) }

        if let store {
            let top = store.projectRecords(in: nil).map(projectChoice).filter(keep)
            if !top.isEmpty { groups.append(ChoiceGroup(id: "projects", title: "Projects", symbol: "folder", choices: top)) }
            for folder in store.folderRecords() {
                let projects = store.projectRecords(in: folder.id)
                let whole = Choice(source: .folder(folder.id), title: "All of \(folder.name)",
                                   detail: projects.count == 1 ? "1 project" : "\(projects.count) projects")
                let choices = ([whole] + projects.map(projectChoice)).filter(keep)
                if !choices.isEmpty {
                    groups.append(ChoiceGroup(id: "folder-\(folder.id)", title: folder.name, symbol: "folder", choices: choices))
                }
            }
            let meetings = store.meetingRecords().prefix(50).map { m in
                Choice(source: .meeting(m.id), title: m.title.isEmpty ? "Meeting" : m.title,
                       detail: m.startedAt.formatted(date: .abbreviated, time: .shortened))
            }.filter(keep)
            if !meetings.isEmpty { groups.append(ChoiceGroup(id: "meetings", title: "Meetings", symbol: "waveform", choices: Array(meetings))) }
        }

        let files = libraryFiles(under: "").filter { !$0.title.hasPrefix(LibraryWorkspace.memoryFolder + "/") }.filter(keep)
        if !files.isEmpty { groups.append(ChoiceGroup(id: "library", title: "Desk Library", symbol: "books.vertical", choices: files)) }
        return groups
    }

    private func projectChoice(_ p: ProjectRecord) -> Choice {
        let open = p.tasks.filter { !$0.isDone }.count
        return Choice(source: .project(p.id), title: p.displayTitle,
                      detail: open == 0 ? "No open tasks" : open == 1 ? "1 open task" : "\(open) open tasks")
    }

    /// Text files in the library (or one folder of it), newest first, at most 400.
    private func libraryFiles(under folder: String) -> [Choice] {
        guard let start = try? library.url(for: folder) else { return [] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: start, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        var found: [(Choice, Date)] = []
        for case let url as URL in walker {
            guard LibraryWorkspace.isText(url),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let path = library.relativePath(url)
            let size = values.fileSize ?? 0
            found.append((Choice(source: .file(path), title: path, detail: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)),
                          values.contentModificationDate ?? .distantPast))
            if found.count >= 2_000 { break }
        }
        return found.sorted { $0.1 > $1.1 }.prefix(400).map(\.0)
    }

    // MARK: Writing out

    /// The chosen item as the model reads it, or nil when it no longer exists.
    func piece(_ source: ChatSource) -> ChatPiece? {
        switch source {
        case .project(let id):
            guard let p = store?.projectRecord(id) else { return nil }
            return make(source, title: p.displayTitle, kind: "Project", text: Self.projectText(p))
        case .folder(let id):
            guard let store, let f = store.folderRecord(id) else { return nil }
            let text = store.projectRecords(in: id).map { "## \($0.displayTitle)\n\n" + Self.projectText($0) }.joined(separator: "\n\n")
            return make(source, title: f.name, kind: "Project folder", text: text.isEmpty ? "(This folder has no projects.)" : text)
        case .meeting(let id):
            guard let m = store?.meetingRecords().first(where: { $0.id == id }) else { return nil }
            return make(source, title: m.title.isEmpty ? "Meeting" : m.title, kind: "Meeting transcript", text: m.projectNotes)
        case .memory(let subject):
            guard let facts = try? memories.facts(in: subject), !facts.isEmpty else { return nil }
            return make(source, title: subject, kind: "Memories", text: MemoryStore.text(facts))
        case .file(let path):
            guard let url = try? library.url(for: path), let data = try? Data(contentsOf: url) else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            return make(source, title: path, kind: path.hasPrefix(LibraryWorkspace.memoryFolder + "/") ? "About me" : "Library file", text: text)
        }
    }

    /// A short name for a source that may since have been deleted.
    func title(_ source: ChatSource) -> String {
        piece(source)?.title ?? "Removed item"
    }

    private func make(_ source: ChatSource, title: String, kind: String, text: String) -> ChatPiece {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > Self.perItemLimit {
            return ChatPiece(source: source, title: title, kind: kind, text: String(trimmed.prefix(Self.perItemLimit)), truncated: true)
        }
        return ChatPiece(source: source, title: title, kind: kind, text: trimmed, truncated: false)
    }

    static func projectText(_ p: ProjectRecord) -> String {
        var parts: [String] = []
        let notes = p.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { parts.append("Notes:\n" + notes) }
        if !p.tasks.isEmpty {
            parts.append("Tasks:\n" + p.tasks.map { "- [\($0.isDone ? "x" : " ")] \($0.text)" }.joined(separator: "\n"))
        }
        return parts.isEmpty ? "(Empty project.)" : parts.joined(separator: "\n\n")
    }

    /// The block put before the person's message: every piece, labeled, in the order picked.
    static func preamble(_ pieces: [ChatPiece]) -> String {
        guard !pieces.isEmpty else { return "" }
        let blocks = pieces.map { piece in
            let note = piece.truncated ? " (cut at \(perItemLimit) characters)" : ""
            return "<shared kind=\"\(piece.kind)\" title=\"\(piece.title.replacingOccurrences(of: "\"", with: "'"))\"\(note)>\n\(piece.text)\n</shared>"
        }
        return "I'm sharing these from my Desk for this chat:\n\n" + blocks.joined(separator: "\n\n") + "\n\n---\n\n"
    }
}
