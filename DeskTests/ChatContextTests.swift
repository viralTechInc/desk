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

    private func toolNames(_ access: ChatAccess, approval: ApprovalPolicy = .askBeforeDestructive) async throws -> [String] {
        let script = ScriptedProvider(replies: [ScriptedProvider.say("ok")])
        let session = try DeskAssistant.makeSession(provider: script, store: try TestSupport.store(), library: try library(),
                                                    options: AgentOptions(approval: approval), access: access, approver: nil)
        _ = try await session.send("hi")
        return script.requests.first?.tools.map(\.name) ?? []
    }

    @Test func everyAccessCanAddEventsUnlessReadOnly() async throws {
        let closed = try await toolNames(.pickedOnly)
        #expect(closed == ["calendar_add", "memory_remember", "todos_add"])
        let closedReadOnly = try await toolNames(.pickedOnly, approval: .readOnly)
        #expect(closedReadOnly.isEmpty)
        let looking = try await toolNames(.canLook)
        #expect(looking.contains("calendar_add"))
        #expect(looking.contains("calendar_look"))
        #expect(!looking.contains("projects_create"))
        #expect(looking.contains("todos_add") && looking.contains("todos_list"))
        #expect(!looking.contains("todos_update"))
        #expect(looking.contains("memory_search") && looking.contains("memory_remember"))
        #expect(!looking.contains("memory_update") && !looking.contains("memory_forget"))
        let readOnly = try await toolNames(.canOrganize, approval: .readOnly)
        #expect(!readOnly.contains("calendar_add"))
        #expect(!readOnly.contains("todos_add") && !readOnly.contains("memory_remember"))
        let organizing = try await toolNames(.canOrganize)
        #expect(organizing.contains("projects_create"))
        #expect(organizing.contains("calendar_add"))
        #expect(organizing.contains("todos_update"))
        #expect(organizing.filter { $0 == "memory_remember" }.count == 1)
        // Mail and meetings are for the Chat page, which passes them in.
        #expect(!organizing.contains { $0.hasPrefix("mail_") || $0.hasPrefix("meetings_") })
    }

    @Test func aPickedOnlyChatPutsAnEventOnTheCalendar() async throws {
        let store = try TestSupport.store()
        let script = ScriptedProvider(replies: [
            ScriptedProvider.call([
                ToolCall(id: "1", name: "calendar_add", arguments: ["title": "Dentist", "date": "2025-11-04", "start": "15:00", "category": "personal"]),
                ToolCall(id: "2", name: "calendar_add", arguments: ["title": "Gym", "date": "2025-11-04", "start": "07:00", "end": "08:30", "repeat_on": ["tue", "thu"]]),
            ]),
            ScriptedProvider.say("Added both."),
        ])
        let session = try DeskAssistant.makeSession(provider: script, store: store, library: try library(), access: .pickedOnly, approver: nil)
        _ = try await session.send("dentist tuesday at 3, gym tue and thu 7 to 8:30")

        let tuesday = store.occurrences(on: TestSupport.d(2025, 11, 4))
        let dentist = try #require(tuesday.first { $0.title == "Dentist" })
        #expect(dentist.startMinutes == 15 * 60)
        #expect(dentist.endMinutes == 16 * 60)
        #expect(dentist.category == .personal)
        #expect(tuesday.contains { $0.title == "Gym" && $0.isRecurring && $0.endMinutes == 8 * 60 + 30 })
        #expect(store.occurrences(on: TestSupport.d(2025, 11, 6)).map(\.title) == ["Gym"])
        store.undoManager.undo()
        #expect(store.occurrences(on: TestSupport.d(2025, 11, 4)).map(\.title) == ["Dentist"])
    }

    @Test func addingRefusesBadTimesAndDoublesAndTellsNothingElse() async throws {
        let store = try TestSupport.store()
        let day = TestSupport.d(2025, 11, 4)
        store.createBlock(BlockDraft(title: "Secret", date: day, startMinutes: 900, endMinutes: 960))
        let add = CalendarTools.add(store)
        let good: JSONValue = ["title": "Call", "date": "2025-11-04", "start": "15:00", "end": "15:30"]
        let answer = try await add.run(ToolArguments(good))
        #expect(answer.text.hasPrefix("Added “Call”"))
        #expect(!answer.text.contains("Secret"))
        _ = try await add.run(ToolArguments(good))
        #expect(store.occurrences(on: day).filter { $0.title == "Call" }.count == 1)
        let bad: [JSONValue] = [
            ["title": "x", "date": "2025-02-30", "start": "10:00"],
            ["title": "x", "date": "tomorrow", "start": "10:00"],
            ["title": "x", "date": "2025-11-04", "start": "3pm"],
            ["title": "x", "date": "2025-11-04", "start": "23:00", "end": "01:00"],
        ]
        for arguments in bad {
            await #expect(throws: ToolFailure.self) { try await add.run(ToolArguments(arguments)) }
        }
        #expect(store.occurrences(on: day).count == 2)
    }

    @Test func messagesSayWhatDayItIs() {
        // 2025-11-01 08:26 in Toronto, the day before clocks change.
        let line = CalendarTools.today(Date(timeIntervalSince1970: 1_762_000_000), calendar: TestSupport.calendar())
        #expect(line.hasPrefix("(It is Saturday 2025-11-01, 08:26."))
        #expect(line.contains("Tuesday 2025-11-04"))
        #expect(line.contains("Saturday 2025-11-08"))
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
