import Testing
import Foundation
@testable import Desk

@MainActor
@Suite("Chat: what gets shared")
struct ChatContextTests {
    private func library() throws -> LibraryWorkspace {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-chat-\(UUID().uuidString)", isDirectory: true)
        let library = LibraryWorkspace(root: root)
        try library.prepare()
        return library
    }

    @Test func listsAboutMeProjectsFoldersMeetingsAndFiles() throws {
        let store = try TestSupport.store()
        let library = try library()
        try "Lives in Montréal.".write(to: library.root.appendingPathComponent(LibraryWorkspace.memoryNote), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: library.root.appendingPathComponent("Travel"), withIntermediateDirectories: true)
        try "Kyoto in April.".write(to: library.root.appendingPathComponent("Travel/Japan.md"), atomically: true, encoding: .utf8)
        let folder = try #require(store.createFolder(named: "Work"))
        _ = try #require(store.createProject(title: "Launch", in: folder.id))
        _ = try #require(store.createProject(title: "Garden"))
        _ = store.addMeeting(title: "Sync", eventIdentifier: nil, startedAt: Date(), endedAt: Date().addingTimeInterval(600), transcript: "Hello.")

        let groups = ChatContext(store: store, library: library).groups()
        let titles = groups.map(\.title)
        #expect(titles.first == "About me")
        #expect(titles.contains("Projects"))
        #expect(titles.contains("Work"))
        #expect(titles.contains("Meetings"))
        #expect(titles.last == "Desk Library")
        let work = try #require(groups.first { $0.title == "Work" })
        #expect(work.choices.map(\.title) == ["All of Work", "Launch"])
        let files = try #require(groups.last).choices.map(\.title)
        #expect(files == ["Travel/Japan.md"])

        let filtered = ChatContext(store: store, library: library).groups(matching: "japan")
        #expect(filtered.map(\.title) == ["Desk Library"])
    }

    @Test func writesOutProjectsAndFoldersWithNotesAndTasks() throws {
        let store = try TestSupport.store()
        let folder = try #require(store.createFolder(named: "Work"))
        let p = try #require(store.createProject(title: "Launch", in: folder.id))
        store.setProjectNotes("Ship on Thursday.", for: p.id)
        store.setProjectTasks([TaskItem(text: "Pricing table"), TaskItem(text: "Landing page", isDone: true)], for: p.id)
        let context = ChatContext(store: store, library: try library())

        let piece = try #require(context.piece(.project(p.id)))
        #expect(piece.text.contains("Ship on Thursday."))
        #expect(piece.text.contains("- [ ] Pricing table"))
        #expect(piece.text.contains("- [x] Landing page"))
        let whole = try #require(context.piece(.folder(folder.id)))
        #expect(whole.text.contains("## Launch"))
        #expect(context.piece(.project(UUID())) == nil)
    }

    @Test func preambleLabelsEachItemAndCutsLongOnes() throws {
        let library = try library()
        let long = String(repeating: "a", count: ChatContext.perItemLimit + 10)
        try long.write(to: library.root.appendingPathComponent("Inbox/big.txt"), atomically: true, encoding: .utf8)
        let context = ChatContext(store: nil, library: library)
        let piece = try #require(context.piece(.file("Inbox/big.txt")))
        #expect(piece.truncated)
        #expect(piece.characters == ChatContext.perItemLimit)
        let text = ChatContext.preamble([piece])
        #expect(text.contains("<shared kind=\"Library file\" title=\"Inbox/big.txt\" (cut at"))
        #expect(text.hasSuffix("---\n\n"))
        #expect(ChatContext.preamble([]).isEmpty)
        #expect(context.piece(.file("../outside.txt")) == nil)
    }

    @Test func pickedOnlyChatsOfferNoTools() async throws {
        let script = ScriptedProvider(replies: [ScriptedProvider.say("ok"), ScriptedProvider.say("ok")])
        let closed = try DeskAssistant.makeSession(provider: script, store: nil, library: try library(), access: .pickedOnly, approver: nil)
        _ = try await closed.send("hi")
        #expect(script.requests.first?.tools.isEmpty == true)
        #expect(script.requests.first?.system.contains("no tools") == true)

        let script2 = ScriptedProvider(replies: [ScriptedProvider.say("ok")])
        let looking = try DeskAssistant.makeSession(provider: script2, store: nil, library: try library(), access: .canLook, approver: nil)
        _ = try await looking.send("hi")
        let names = script2.requests.first?.tools.map(\.name) ?? []
        #expect(names.contains("library_read"))
        #expect(!names.contains("library_write_note"))
    }

    @Test func chatRemembersAccessAndPicksSeparately() throws {
        let defaults = try #require(UserDefaults(suiteName: "desk-chat-\(UUID().uuidString)"))
        let chat = AssistantModel(store: nil, defaults: defaults, chatKey: "chat")
        #expect(chat.access == .pickedOnly)
        let id = UUID()
        chat.togglePicked(.project(id))
        chat.access = .canLook
        let again = AssistantModel(store: nil, defaults: defaults, chatKey: "chat")
        #expect(again.access == .canLook)
        #expect(again.picked == [.project(id)])
        #expect(AssistantModel(store: nil, defaults: defaults).access == .canOrganize)
    }
}

@Suite("Import through the harness")
struct HarnessImportModelTests {
    @Test func forwardsToTheProviderAndTakesItsLimits() async throws {
        let script = ScriptedProvider(replies: [ScriptedProvider.say("  A short summary.  "), ScriptedProvider.say("A cat on a sofa.")])
        let model: any ImportLanguageModel = HarnessImportModel(provider: script)
        #expect(model.isLocal)
        #expect(model.contextCharacters == 24_000)
        #expect(model.supportsImages)
        #expect(model.name == "scripted (Scripted)")
        let summary = try await model.complete(system: "Condense.", prompt: "Long chat", maxTokens: 500)
        #expect(summary == "A short summary.")
        #expect(script.requests.first?.system == "Condense.")
        #expect(script.requests.first?.maxTokens == 500)
        let caption = try await model.describeImage(data: Data([0xFF, 0xD8]), mimeType: "image/jpeg")
        #expect(caption == "A cat on a sofa.")
    }
}

@MainActor
@Suite("Assistant keys stay put")
struct AssistantProviderIDTests {
    @Test func startingModelsKeepTheirIdsAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: "desk-ids-\(UUID().uuidString)"))
        let first = AssistantModel(store: nil, defaults: defaults)
        let second = AssistantModel(store: nil, defaults: defaults, chatKey: "chat")
        let third = AssistantModel(store: nil, defaults: defaults)
        #expect(first.providers.map(\.id) == second.providers.map(\.id))
        #expect(first.providers.map(\.keychainAccount) == third.providers.map(\.keychainAccount))
    }
}

@MainActor
@Suite("One Claude key for the whole app")
struct SharedClaudeKeyTests {
    @Test func assistantFindsTheSettingsKeyByTheSameNames() {
        #expect(AssistantModel.settingsKeyService == Keychain.service)
        #expect(AssistantModel.settingsKeyAccount == AppSettings.claudeKeyAccount)
    }
}
