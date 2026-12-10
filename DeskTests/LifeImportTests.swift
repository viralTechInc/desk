import Foundation
import Testing
@testable import Desk

/// A container built in memory, for tests.
struct MemoryContainer: ImportContainer {
    var displayName = "test"
    var files: [String: Data]
    var paths: [String] { files.keys.sorted() }
    func data(at path: String) throws -> Data {
        guard let d = files[path] else { throw CocoaError(.fileNoSuchFile) }
        return d
    }
}

/// A model that answers from a script: the first rule whose key the prompt contains wins.
struct ScriptedModel: ImportLanguageModel {
    var name = "Scripted"
    var isLocal = true
    var contextCharacters = 20_000
    var rules: [(String, String)]
    var failing = false

    func complete(system: String, prompt: String, maxTokens: Int) async throws -> String {
        if failing { throw AdvisorError.network("offline") }
        for (key, reply) in rules where prompt.contains(key) { return reply }
        return #"{"title": "Something", "summary": "A summary.", "key_points": [], "topics": ["misc"], "about_me": []}"#
    }
}

enum Fixtures {
    static let claudeConversations = """
    [
      {"uuid": "c1", "name": "Marathon training plan", "created_at": "2026-03-02T10:15:30.123456Z",
       "chat_messages": [
         {"uuid": "m1", "sender": "human", "text": "", "content": [{"type": "text", "text": "Help me train for the Montreal marathon in September."}],
          "attachments": [{"file_name": "runs.csv", "extracted_content": "date,km\\n2026-03-01,12"}], "files": []},
         {"uuid": "m2", "sender": "assistant", "content": [{"type": "thinking", "thinking": "secret"}, {"type": "text", "text": "Build up to 60 km a week. Long runs on Sundays."}]}
       ]},
      {"uuid": "c2", "name": "", "created_at": "2026-04-01T08:00:00Z", "chat_messages": []}
    ]
    """

    static let claudeProjects = """
    [{"uuid": "p1", "name": "Desk app", "description": "A calm planner for Mac and iPhone.", "prompt_template": "Use Swift 6.", "docs": [{"filename": "spec.md", "content": "Day, Week, Projects."}]}]
    """

    static let claudeMemories = """
    [{"conversations_memory": "Louis is building Desk, a planner app.", "project_memories": {"p1": "Purpose: ship the iPhone app."}, "account_uuid": "a"}]
    """

    /// One conversation with an edited message: the branch that was showing (n3b) must win.
    static let chatGPT = """
    [{"title": "Tax questions", "create_time": 1767225600.5, "conversation_id": "g1", "current_node": "n3b",
      "mapping": {
        "root": {"id": "root", "message": null, "parent": null, "children": ["n1"]},
        "n1": {"id": "n1", "parent": "root", "children": ["n2"], "message": {"author": {"role": "system"}, "content": {"content_type": "text", "parts": ["You are ChatGPT"]}}},
        "n2": {"id": "n2", "parent": "n1", "children": ["n3a", "n3b"], "message": {"author": {"role": "user"}, "create_time": 1767225601, "content": {"content_type": "multimodal_text", "parts": [{"content_type": "image_asset_pointer", "asset_pointer": "file-service://file-Abc123"}, "Can I deduct my home office in Quebec?"]}}},
        "n3a": {"id": "n3a", "parent": "n2", "children": [], "message": {"author": {"role": "assistant"}, "create_time": 1767225602, "content": {"content_type": "text", "parts": ["OLD ANSWER"]}}},
        "n3b": {"id": "n3b", "parent": "n2", "children": [], "message": {"author": {"role": "assistant"}, "create_time": 1767225603, "content": {"content_type": "text", "parts": ["Yes, a share of rent and utilities."]}}}
      }},
     {"title": "Custom", "create_time": 1767225700, "id": "g2", "current_node": "u1",
      "mapping": {"u1": {"id": "u1", "parent": null, "children": [], "message": {"author": {"role": "user"}, "content": {"content_type": "user_editable_context", "user_profile": "I live in Montreal.", "user_instructions": "Be brief."}}}}}
    ]
    """

    static func data(_ s: String) -> Data { Data(s.utf8) }

    /// A zip with stored (uncompressed) entries, as `zip -0` writes it.
    static func storedZip(_ files: [(String, Data)]) -> Data {
        var out = Data()
        var central = Data()
        func le16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func le32(_ v: Int, _ d: inout Data) { le16(v & 0xFFFF, &d); le16((v >> 16) & 0xFFFF, &d) }
        for (name, content) in files {
            let offset = out.count
            let nameData = Data(name.utf8)
            le32(0x04034b50, &out); le16(20, &out); le16(0x0800, &out); le16(0, &out); le16(0, &out); le16(0x21, &out)
            le32(0, &out); le32(content.count, &out); le32(content.count, &out); le16(nameData.count, &out); le16(0, &out)
            out.append(nameData); out.append(content)
            le32(0x02014b50, &central); le16(20, &central); le16(20, &central); le16(0x0800, &central); le16(0, &central)
            le16(0, &central); le16(0x21, &central); le32(0, &central); le32(content.count, &central); le32(content.count, &central)
            le16(nameData.count, &central); le16(0, &central); le16(0, &central); le16(0, &central); le16(0, &central)
            le32(0, &central); le32(offset, &central); central.append(nameData)
        }
        let centralOffset = out.count
        out.append(central)
        le32(0x06054b50, &out); le16(0, &out); le16(0, &out); le16(files.count, &out); le16(files.count, &out)
        le32(central.count, &out); le32(centralOffset, &out); le16(0, &out)
        return out
    }
}

@Suite("Life import: reading")
struct LifeImportReadingTests {
    @Test func readsClaudeExport() throws {
        let container = MemoryContainer(files: [
            "conversations.json": Fixtures.data(Fixtures.claudeConversations),
            "projects.json": Fixtures.data(Fixtures.claudeProjects),
            "memories.json": Fixtures.data(Fixtures.claudeMemories),
            "users.json": Fixtures.data("[]"),
        ])
        let result = ExportReader.read(container)
        let chat = try #require(result.items.first { $0.id == "claude:c1" })
        #expect(chat.source == .claude && chat.kind == .conversation)
        #expect(chat.title == "Marathon training plan")
        #expect(chat.turns.map(\.speaker) == [.me, .assistant])
        #expect(chat.turns[0].text.contains("Montreal marathon"))
        #expect(chat.turns[0].text.contains("[Attached: runs.csv]"))
        #expect(!chat.turns[1].text.contains("secret"))  // thinking is left out
        #expect(chat.attachments == ["runs.csv"])
        #expect(chat.date != nil)
        #expect(result.items.first { $0.id == "claude:c2" }?.isEmpty == true)

        let project = try #require(result.items.first { $0.kind == .project })
        #expect(project.title == "Desk app")
        #expect(project.body.contains("Use Swift 6.") && project.body.contains("[spec.md]"))
        let memories = result.items.filter { $0.kind == .memory }.map(\.title).sorted()
        #expect(memories == ["Claude's memory of Desk app", "What Claude remembers about me"])
    }

    @Test func readsChatGPTExportFollowingTheShownBranch() throws {
        let picture = Data([0xFF, 0xD8, 0xFF, 0x00])
        let container = MemoryContainer(files: [
            "conversations.json": Fixtures.data(Fixtures.chatGPT),
            "file-Abc123-receipt.jpg": picture,
            "chat.html": Fixtures.data("<html>copy</html>"),
            "user.json": Fixtures.data("{}"),
        ])
        let result = ExportReader.read(container)
        let chat = try #require(result.items.first { $0.id == "chatgpt:g1" })
        #expect(chat.turns.map(\.text) == ["Can I deduct my home office in Quebec?", "Yes, a share of rent and utilities."])
        #expect(chat.attachments == ["file-Abc123-receipt.jpg"])
        // The picture belongs to the conversation, the HTML copy is skipped, the system prompt is not a turn.
        #expect(!result.items.contains { $0.kind == .image })
        #expect(!result.items.contains { $0.kind == .note })
        let instructions = try #require(result.items.first { $0.kind == .memory })
        #expect(instructions.body.contains("I live in Montreal.") && instructions.body.contains("Be brief."))
    }

    @Test func readsNotesAndPicturesFromAFolder() throws {
        let container = MemoryContainer(files: [
            "journal/2026-01-01.md": Fixtures.data("# New year\nRun more. Read more."),
            "journal/page.html": Fixtures.data("<p>Groceries &amp; errands</p><script>x()</script>"),
            "photos/beach.png": Data([0x89, 0x50]),
            ".DS_Store": Data([0]),
            "__MACOSX/photos/._beach.png": Data([0]),
        ])
        let result = ExportReader.read(container)
        #expect(result.items.count == 3)
        #expect(result.items.first { $0.id.hasSuffix("2026-01-01.md") }?.title == "New year")
        #expect(result.items.first { $0.id.hasSuffix("page.html") }?.body == "Groceries & errands")
        #expect(result.items.first { $0.kind == .image }?.assetPath == "photos/beach.png")
    }

    @Test func readsAnExportSplitIntoSeveralZips() throws {
        // Newer Claude exports: one zip per kind, downloaded side by side.
        let parts: [any ImportContainer] = [
            try ZipContainer(data: Fixtures.storedZip([("conversations.json", Fixtures.data(Fixtures.claudeConversations))]), name: "conversations-000.zip"),
            try ZipContainer(data: Fixtures.storedZip([("projects.json", Fixtures.data(Fixtures.claudeProjects))]), name: "projects-000.zip"),
            try ZipContainer(data: Fixtures.storedZip([("memories.json", Fixtures.data(Fixtures.claudeMemories))]), name: "memories-000.zip"),
        ]
        let combined = CombinedContainer(displayName: "Claude Export", parts: parts)
        #expect(combined.paths.contains("projects-000.zip/projects.json"))
        let items = ExportReader.read(combined).items
        #expect(items.contains { $0.id == "claude:c1" })
        #expect(items.contains { $0.kind == .project && $0.title == "Desk app" })
        // The project memory finds its project's name in the other zip.
        #expect(items.contains { $0.title == "Claude's memory of Desk app" })
    }

    @Test func readsTheNewerClaudeExportLayout() throws {
        // December 2026: a file per project, per memory set and per design chat, plus the
        // shared project chats, all recognized by shape rather than by name.
        let container = MemoryContainer(files: [
            "projects-000.zip/projects/p1.json": Fixtures.data(#"{"uuid": "p1", "name": "Desk app", "description": "A planner.", "prompt_template": "", "docs": []}"#),
            "memories-000.zip/memories/m1.json": Fixtures.data(#"{"conversations_memory": "Lives in Montreal.", "project_memories": {"p1": "Ship the iPhone app."}, "memory_files": [{"path": "/memories/running.md", "content": "Marathon in September.", "updated_at": "2026-11-01T00:00:00Z"}], "account_uuid": "a"}"#),
            "design_chats-000.zip/design_chats/d1.json": Fixtures.data(#"{"uuid": "d1", "title": "Landing page", "project": {"uuid": "x", "name": "Site"}, "messages": [{"uuid": "1", "role": "user", "content": {"role": "user", "content": "Make it calm."}}, {"uuid": "2", "role": "assistant", "content": {"role": "assistant", "content": "Here is a calm layout."}}]}"#),
            "claude_code_cloud-000.zip/claude_code_cloud/channels/channels.json": Fixtures.data(#"{"claude_code_cloud": [{"channel_id": "c1", "content": {"name": "desk"}}]}"#),
            "claude_code_cloud-000.zip/claude_code_cloud/channels/messages.json": Fixtures.data(#"{"claude_code_cloud": [{"message_id": "2", "channel_id": "c1", "author_agent_id": "ag", "text": "Done.", "created_at": "2026-12-10T10:01:00Z"}, {"message_id": "1", "channel_id": "c1", "author_account_uuid": "u", "text": "Build the iPhone app", "created_at": "2026-12-10T10:00:00Z"}]}"#),
            "claude_code_cloud-000.zip/claude_code_cloud/channel_session_transcripts.json": Fixtures.data(#"{"claude_code_cloud": [{"session_id": "s", "role": "assistant", "content": []}]}"#),
            "light_metadata-000.zip/users.json": Fixtures.data(#"[{"uuid": "a", "full_name": "L", "email_address": "x"}]"#),
            "light_metadata-000.zip/login_history.json": Fixtures.data(#"[{"ip": "1.2.3.4"}]"#),
        ])
        let items = ExportReader.read(container).items
        #expect(items.contains { $0.kind == .project && $0.title == "Desk app" })
        #expect(items.contains { $0.title == "Claude's memory of Desk app" && $0.body == "Ship the iPhone app." })
        #expect(items.contains { $0.title == "Claude memory: running" && $0.body == "Marathon in September." })
        let design = try #require(items.first { $0.id == "claude-design:d1" })
        #expect(design.title == "Landing page" && design.turns.map(\.speaker) == [.me, .assistant])
        let channel = try #require(items.first { $0.id == "claude-channel:c1" })
        #expect(channel.title == "desk")
        #expect(channel.turns.map(\.text) == ["Build the iPhone app", "Done."])
        #expect(!items.contains { $0.body.contains("1.2.3.4") })
    }

    @Test func readsAStoredZip() throws {
        let zip = Fixtures.storedZip([
            ("conversations.json", Fixtures.data(Fixtures.claudeConversations)),
            ("notes/idea.txt", Fixtures.data("A note about gardening")),
        ])
        let container = try ZipContainer(data: zip, name: "export.zip")
        #expect(container.paths == ["conversations.json", "notes/idea.txt"])
        #expect(try container.data(at: "notes/idea.txt") == Fixtures.data("A note about gardening"))
        let items = ExportReader.read(container).items
        #expect(items.contains { $0.id == "claude:c1" })
        #expect(items.contains { $0.kind == .note })
        #expect(throws: LifeImportError.self) { try ZipContainer(data: Data("not a zip".utf8), name: "bad.zip") }
    }
}

@Suite("Life import: condensing and sorting")
struct LifeImportCondenseTests {
    func chat(_ id: String, _ text: String, source: ImportSource = .claude) -> ImportedItem {
        ImportedItem(id: id, source: source, kind: .conversation, title: id, date: nil,
                     turns: [ImportedTurn(speaker: .me, text: text), ImportedTurn(speaker: .assistant, text: "Sure. " + text)])
    }

    @Test func removesExactAndNearDuplicates() {
        let long = String(repeating: "We planned the garden beds with tomatoes, basil and peppers along the south fence. ", count: 6)
        let items = [
            chat("a", long),
            chat("b", long),  // same content, another ID
            chat("c", long + " Also some marigolds."),  // nearly the same
            chat("d", "Something else entirely about taxes and receipts for the year."),
            chat("a", long),  // the same conversation in a second export
        ]
        let result = Deduplicator.run(items)
        #expect(result.kept.map(\.id).sorted() == ["c", "d"] || result.kept.map(\.id).sorted() == ["a", "d"])
        #expect(result.removedCount == 2)
    }

    @Test func condensesLocallyWithoutAModel() async {
        let item = chat("x", "How should I structure my marathon training? I run four days a week and want a long run on Sundays.")
        let (c, outcome) = await Condenser(model: nil).condense(item)
        #expect(outcome == .local)
        #expect(c.summary.hasPrefix("Asked: How should I structure"))
        #expect(!c.topics.isEmpty)
        #expect(c.messageCount == 2)
        #expect(!c.byModel)
    }

    @Test func condensesWithAModelAndFallsBackWhenItFails() async {
        let model = ScriptedModel(rules: [("marathon", #"Here you go: {"title": "Marathon plan", "summary": "A 16-week plan.", "key_points": ["Long runs Sunday"], "topics": ["Running"], "about_me": ["Training for the Montreal marathon."]}"#)])
        let item = chat("x", "Plan my marathon")
        let (c, outcome) = await Condenser(model: model).condense(item)
        #expect(outcome == .model)
        #expect(c.title == "Marathon plan")
        #expect(c.topics == ["running"])
        #expect(c.aboutMe == ["Training for the Montreal marathon."])

        let (fallback, failed) = await Condenser(model: ScriptedModel(rules: [], failing: true)).condense(item)
        #expect(failed == .modelFailed(AdvisorError.network("offline").localizedDescription))
        #expect(!fallback.byModel)
    }

    @Test func longConversationsAreChunked() {
        let text = (0..<50).map { "Paragraph \($0) " + String(repeating: "word ", count: 40) }.joined(separator: "\n\n")
        let chunks = Condenser.chunks(text, size: 1_000)
        #expect(chunks.count > 5)
        #expect(chunks.allSatisfy { $0.count <= 1_000 })
        #expect(chunks.joined(separator: "\n\n") == text)
    }

    @Test func sortsLocallyBySourceAndSharedWords() {
        func c(_ id: String, _ topics: [String], _ source: ImportSource = .chatGPT) -> CondensedItem {
            CondensedItem(id: id, source: source, kind: .conversation, title: id, date: nil, summary: id, topics: topics)
        }
        let items = [
            c("1", ["garden", "tomatoes"]), c("2", ["garden", "soil"]), c("3", ["garden", "compost"]),
            c("4", ["taxes", "receipts"]), c("5", ["recipe"]),
            c("6", ["swift"], .claude), c("7", ["swift"], .claude), c("8", ["swift"], .claude),
            CondensedItem(id: "m", source: .claude, kind: .memory, title: "About me", date: nil, summary: "Louis."),
        ]
        let p = Organizer.localPlacements(items)
        #expect(p["1"] == Organizer.Placement(folder: "ChatGPT chats", topic: "Garden"))
        #expect(p["3"]?.topic == "Garden")
        #expect(p["4"]?.topic == Organizer.leftovers)
        #expect(p["6"] == Organizer.Placement(folder: "Claude chats", topic: "Swift"))
        #expect(p["m"]?.folder == Organizer.meFolder)

        let folders = DigestWriter.folders(items: items, placements: p)
        #expect(folders.first?.name == Organizer.meFolder)
        let chatgpt = folders.first { $0.name == "ChatGPT chats" }
        #expect(chatgpt?.projects.map(\.title) == ["Garden", Organizer.leftovers])
        #expect(chatgpt?.projects.first?.notes.contains("3 items") == true)
    }

    @Test func sortsWithTheModel() async {
        let model = ScriptedModel(rules: [
            ("Propose how to file", #"{"folders": [{"name": "Home", "topics": ["Garden"]}, {"name": "Money", "topics": ["Taxes"]}]}"#),
            ("Put every item", #"{"assignments": [{"id": 0, "folder": "home", "topic": "garden"}, {"id": "1", "folder": "Money", "topic": "Taxes"}]}"#),
        ])
        let items = [
            CondensedItem(id: "a", source: .claude, kind: .conversation, title: "Beds", date: nil, summary: "Garden beds"),
            CondensedItem(id: "b", source: .chatGPT, kind: .conversation, title: "Return", date: nil, summary: "Tax return"),
        ]
        let (placements, byModel) = await Organizer(model: model).place(items)
        #expect(byModel)
        #expect(placements["a"] == Organizer.Placement(folder: "Home", topic: "Garden"))
        #expect(placements["b"] == Organizer.Placement(folder: "Money", topic: "Taxes"))
    }

    @Test func fullRunSkipsWhatWasImportedBefore() async throws {
        let container = MemoryContainer(files: [
            "conversations.json": Fixtures.data(Fixtures.claudeConversations),
            "memories.json": Fixtures.data(Fixtures.claudeMemories),
            "projects.json": Fixtures.data(Fixtures.claudeProjects),
        ])
        let first = try await LifeImporter(model: nil).run([container])
        #expect(first.stats.conversations == 2)  // the chat and the Claude project
        #expect(first.stats.memories == 2)
        #expect(first.stats.emptySkipped == 1)
        let me = try #require(first.folders.first { $0.name == Organizer.meFolder })
        #expect(me.projects.contains { $0.title == "About me" && $0.notes.contains("Louis is building Desk") })

        let second = try await LifeImporter(model: nil).run([container], ledger: first.ledgerEntries)
        #expect(second.stats.alreadyImported == first.ledgerEntries.count)
        #expect(second.folders.isEmpty)

        await #expect(throws: LifeImportError.nothingFound) {
            try await LifeImporter(model: nil).run([MemoryContainer(files: ["x.bin": Data([1])])])
        }
    }
}

@Suite("Life import: adding to Projects", .serialized)
@MainActor
struct LifeImportStoreTests {
    @Test func addsFoldersAndMergesIntoExistingPages() throws {
        let store = try TestSupport.store()
        let existing = try #require(store.createFolder(named: "Health"))
        let page = try #require(store.createProject(title: "Running", in: existing.id))
        store.setProjectNotes("My own notes.", for: page.id)

        let counts = store.applyLifeImport([
            PlannedFolder(name: "health", projects: [
                PlannedProject(title: "running", notes: "Imported plan.", itemIDs: ["a"]),
                PlannedProject(title: "Sleep", notes: "Eight hours.", itemIDs: ["b"]),
            ]),
            PlannedFolder(name: "Money", projects: [PlannedProject(title: "Taxes", notes: "Home office.", itemIDs: ["c"])]),
        ])
        #expect(counts.folders == 1 && counts.projects == 2)
        #expect(store.folderRecords().map(\.name) == ["Health", "Money"])
        #expect(store.projectRecord(page.id)?.notes == "My own notes.\n\n———\n\nImported plan.")
        #expect(store.projectRecords(in: existing.id).map(\.title) == ["Running", "Sleep"])

        store.undoManager.undo()
        #expect(store.folderRecords().map(\.name) == ["Health"])
        #expect(store.projectRecord(page.id)?.notes == "My own notes.")
    }
}
