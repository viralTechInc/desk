import Testing
import Foundation
@testable import Desk

private func tempLibrary() throws -> LibraryWorkspace {
    let library = LibraryWorkspace(root: FileManager.default.temporaryDirectory.appendingPathComponent("desk-memory-\(UUID().uuidString)", isDirectory: true))
    try library.prepare()
    return library
}

private func fact(_ text: String, _ subject: String = "General") -> MemoryFact {
    MemoryFact(text: text, subject: subject, source: MemorySource(.person), createdAt: Date())
}

@Suite("Memory: what is kept")
struct MemoryStoreTests {
    @Test func keepsFactsBySubjectWithoutDoubles() throws {
        let store = MemoryStore(root: try tempLibrary().root)
        #expect(try store.facts().isEmpty)
        let source = MemorySource(.chat, title: "Claude", quote: "my sister Anne")
        #expect(try store.add("  Sister is\nAnne. ", subject: "People", source: source).isNew)
        #expect(try !store.add("sister is ANNE", subject: "Family", source: source).isNew)
        try store.add("Habite à Montréal.", subject: "  people ", source: MemorySource(.person))
        let facts = try MemoryStore(root: store.url.deletingLastPathComponent().deletingLastPathComponent()).facts()
        #expect(facts.map(\.text) == ["Sister is Anne.", "Habite à Montréal."])
        #expect(facts.map(\.subject) == ["People", "People"])
        #expect(facts.first?.source == source)
        #expect(throws: ToolFailure.self) { try store.add(" \n", subject: "x", source: source) }
        #expect(throws: ToolFailure.self) { try store.add(String(repeating: "a ", count: 400), subject: "x", source: source) }
    }

    @Test func correctionsForgettingAndUndo() throws {
        let store = MemoryStore(root: try tempLibrary().root)
        let id = try store.add("Lives in Lyon.", subject: "Home", source: MemorySource(.person)).fact.id
        let changed = try store.update(id, text: "Lives in Paris.", byPerson: false)
        #expect(changed.earlier?.map(\.text) == ["Lives in Lyon."])
        #expect(try store.update(id, text: "Lives in Nice.", byPerson: true).earlier == nil)
        let gone = try store.forget([id])
        #expect(try store.facts().isEmpty)
        // Nothing of it stays in the file.
        #expect(try !String(contentsOf: store.url, encoding: .utf8).contains("Nice"))
        try store.restore(gone)
        try store.restore(gone)
        #expect(try store.facts().map(\.text) == ["Lives in Nice."])
        #expect(throws: ToolFailure.self) { try store.update(UUID(), text: "x", byPerson: true) }
    }

    @Test func renamingASubjectCanMergeTwo() throws {
        let store = MemoryStore(root: try tempLibrary().root)
        try store.add("A one.", subject: "Work", source: MemorySource(.person))
        try store.add("B two.", subject: "Job", source: MemorySource(.person))
        try store.renameSubject("Job", to: "work")
        #expect(try store.subjects().map(\.name) == ["Work"])
        try store.renameSubject("Work", to: "WORK")
        #expect(try store.subjects().map(\.name) == ["WORK"])
    }

    @Test func aDamagedFileIsNeverReplaced() throws {
        let store = MemoryStore(root: try tempLibrary().root)
        try store.add("A one.", subject: "Work", source: MemorySource(.person))
        try "not json".write(to: store.url, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try store.facts() }
        #expect(throws: (any Error).self) { try store.add("B two.", subject: "Work", source: MemorySource(.person)) }
        #expect(try String(contentsOf: store.url, encoding: .utf8) == "not json")
    }

    @Test func manyWritersLoseNothing() async throws {
        let root = try tempLibrary().root
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 { group.addTask { _ = try? MemoryStore(root: root).add("Fact number \(i).", subject: "S", source: MemorySource(.person)) } }
        }
        #expect(try MemoryStore(root: root).facts().count == 40)
    }

    @Test func movesTheOldNoteIn() throws {
        let library = try tempLibrary()
        let note = library.root.appendingPathComponent(LibraryWorkspace.memoryNote)
        try "# About me\n\n## People\n- Sister is Anne. (2026-12-11)\n\n## Work\n- Runs a studio.\nA line I wrote myself.\n".write(to: note, atomically: true, encoding: .utf8)
        let store = MemoryStore(root: library.root)
        try store.adoptNote(of: library)
        try store.adoptNote(of: library)
        let facts = try store.facts()
        #expect(facts.map(\.text) == ["Sister is Anne.", "Runs a studio."])
        #expect(facts.map(\.subject) == ["People", "Work"])
        #expect(facts.first?.source.kind == .note)
        #expect(try String(contentsOf: note, encoding: .utf8) == "# About me\n\nA line I wrote myself.\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: library.root.appendingPathComponent(".trash").path).count == 1)
    }

    @Test func fileToolsCantReachIt() throws {
        let library = try tempLibrary()
        for path in [".memory", ".memory/memories.json", ".Memory/memories.json"] {
            #expect(throws: ToolFailure.self) { try library.url(for: path) }
        }
        #expect(try library.url(for: "Memory/About me.md").lastPathComponent == "About me.md")
    }
}

@Suite("Memory: finding what fits")
struct MemorySearchTests {
    private let facts = [
        fact("Sister is Anne; she lives in Lyon.", "People"), fact("Allergic to peanuts.", "Health"),
        fact("Runs on Tuesday mornings.", "Health"), fact("Charges by project, never by the hour.", "Work"),
        fact("Réunion d'équipe chaque lundi.", "Work"),
    ]
    private let wordsOnly = MemorySearch()

    @Test func findsByWordsInOtherFormsAndWithoutAccents() {
        #expect(wordsOnly.recall(for: "When is Anne's birthday?", in: facts).map(\.text) == [facts[0].text])
        #expect(wordsOnly.recall(for: "do I have any allergies", in: facts).map(\.text) == [facts[1].text])
        #expect(wordsOnly.recall(for: "la reunion de lundi", in: facts).map(\.text) == [facts[4].text])
        #expect(wordsOnly.recall(for: "what is the capital of Peru?", in: facts).isEmpty)
        #expect(wordsOnly.recall(for: "ok and what about it?", in: facts).isEmpty)
    }

    @Test func aGeneralQuestionBringsUpNothing() {
        let deep = [fact("Prefers mornings for deep work.", "Preferences")]
        #expect(wordsOnly.recall(for: "Explain how TCP works", in: deep).isEmpty)
    }

    @Test func severalGuessedWordsFindTheAllergy() {
        #expect(wordsOnly.rank("food diet allergy vegetarian", in: facts).first?.fact.text == "Allergic to peanuts.")
    }

    @Test func recallStaysSmall() {
        let many = (0..<100).map { fact("Garden note \($0) about tomatoes.") }
        #expect(wordsOnly.recall(for: "tomatoes in the garden", in: many, limit: 12).count <= 12)
        #expect(wordsOnly.recall(for: "tomatoes", in: [fact("Likes tomatoes.")], maxCharacters: 5).isEmpty)
    }
}

@Suite("Memory: a model's tools")
struct MemoryToolTests {
    private func run(_ store: MemoryStore, _ name: String, _ args: JSONValue) async throws -> String {
        try await #require(store.tools(chatName: "Claude").first { $0.spec.name == name }).run(ToolArguments(args)).text
    }

    @Test func remembersSearchesAndCorrects() async throws {
        let store = MemoryStore(root: try tempLibrary().root)
        _ = try await run(store, "memory_remember", ["fact": "Sister is Anne.", "subject": "People", "quote": "my sister Anne"])
        let kept = try #require(try store.facts().first)
        #expect(kept.source == MemorySource(.chat, title: "Claude", quote: "my sister Anne"))
        #expect(try await run(store, "memory_subjects", [:]).contains("People"))
        #expect(try await run(store, "memory_search", ["query": "sister"]).contains(kept.id.uuidString))
        #expect(try await run(store, "memory_search", ["subject": "people"]).contains("Anne"))
        #expect(try await run(store, "memory_remember", ["fact": "Sister is Annette.", "subject": "People"]).contains("Sister is Anne."))
        _ = try await run(store, "memory_update", ["id": .string(kept.id.uuidString), "fact": "Sister is Anna."])
        #expect(try store.facts().first?.earlier?.first?.text == "Sister is Anne.")
    }

    @Test func forgettingAsksAndNeedsTheRightWords() async throws {
        let store = MemoryStore(root: try tempLibrary().root)
        let id = try store.add("Sister is Anne.", subject: "People", source: MemorySource(.person)).fact.id
        let forget = try #require(store.tools().first { $0.spec.name == "memory_forget" })
        #expect(forget.effect == .destructive)
        await #expect(throws: ToolFailure.self) { try await forget.run(ToolArguments(["id": .string(id.uuidString), "fact": "Likes tea."])) }
        #expect(try store.facts().count == 1)
        _ = try await forget.run(ToolArguments(["id": .string(id.uuidString), "fact": "Sister is Anne."]))
        #expect(try store.facts().isEmpty)
    }

    @Test func aPickedOnlyChatLearnsNothingAboutWhatIsKept() async throws {
        let store = MemoryStore(root: try tempLibrary().root)
        try store.add("Sister is Anne.", subject: "People", source: MemorySource(.person))
        let remember = store.remember(canLook: false)
        for words in ["Sister is Anne.", "Sister is Annette."] {
            #expect(try await remember.run(ToolArguments(["fact": .string(words), "subject": "People"])).text == "Remembered.")
        }
    }
}

@MainActor
@Suite("Memory: in a chat")
struct MemoryChatTests {
    private func chat(_ library: LibraryWorkspace) throws -> AssistantModel {
        let defaults = try #require(UserDefaults(suiteName: "desk-memory-\(UUID().uuidString)"))
        let chat = AssistantModel(store: nil, defaults: defaults, chatKey: "chat")
        chat.libraryOverride = library.root
        return chat
    }

    @Test func onlyWhatFitsGoesAndOnlyWhenTurnedOn() async throws {
        let library = try tempLibrary()
        let memory = MemoryStore(root: library.root)
        // A whole second: the file's format can round the last bit of a finer one, and `anne` is compared with what it says.
        let anne = try memory.add("Sister is Anne.", subject: "People", source: MemorySource(.person),
                                  now: Date(timeIntervalSince1970: 1_800_000_000)).fact
        try memory.add("Charges by project.", subject: "Work", source: MemorySource(.person))
        let chat = try chat(library)
        #expect(!chat.usesMemory)
        #expect(await chat.memories(for: "call Anne").isEmpty)
        chat.usesMemory = true
        #expect(await chat.memories(for: "call Anne").first == anne)
        #expect(chat.front(memories: [anne], sharing: []).contains("<memory>\n- [People] Sister is Anne."))
        chat.leftOutMemories = [anne.id]
        #expect(await !chat.memories(for: "call Anne").contains(anne))
        chat.newConversation()
        #expect(await chat.memories(for: "call Anne").contains(anne))
        chat.togglePicked(.memory("People"))
        #expect(await !chat.memories(for: "call Anne").contains(anne))
        // The choice belongs to this access level; the others start on.
        chat.access = .canLook
        #expect(chat.usesMemory)
        chat.usesMemory = false
        chat.access = .pickedOnly
        #expect(chat.usesMemory)
    }

    /// The dinner question: the model finds the allergy itself, only when memory is on.
    @Test func theModelCanLookUpMemoryOnlyWhenTurnedOn() async throws {
        let library = try tempLibrary()
        try MemoryStore(root: library.root).add("Allergic to peanuts.", subject: "Health", source: MemorySource(.person))
        for access in ChatAccess.allCases {
            let script = ScriptedProvider(replies: [
                ScriptedProvider.call([ToolCall(id: "1", name: "memory_search", arguments: ["query": "food allergy"])]), ScriptedProvider.say("No peanuts then."),
            ])
            let on = try DeskAssistant.makeSession(provider: script, store: nil, library: library, access: access, memory: true, approver: nil)
            _ = try await on.send("What should I cook?")
            let answer = try #require(script.requests.last?.messages.last?.content.first)
            guard case .toolResult(let result) = answer else { Issue.record("no result"); continue }
            #expect(result.text.contains("Allergic to peanuts."))

            let quiet = ScriptedProvider(replies: [ScriptedProvider.say("ok")])
            let off = try DeskAssistant.makeSession(provider: quiet, store: try TestSupport.store(), library: library, access: access, memory: false, approver: nil)
            _ = try await off.send("hi")
            #expect(quiet.requests.first?.tools.map(\.name).filter { $0.hasPrefix("memory_") } == ["memory_remember"])
        }
    }

    @Test func aSubjectCanBePicked() throws {
        let library = try tempLibrary()
        try MemoryStore(root: library.root).add("Sister is Anne.", subject: "People", source: MemorySource(.person))
        let context = ChatContext(store: nil, library: library)
        #expect(context.groups().first?.choices.map(\.source) == [.memory("People")])
        #expect(context.piece(.memory("People"))?.text.hasPrefix("- Sister is Anne.") == true)
        #expect(context.piece(.memory("Gone")) == nil)
    }
}

@MainActor
@Suite("Memory: learning from my Desk")
struct MemoryLearnerTests {
    private let piece = ChatPiece(source: .project(UUID()), title: "Garden app", kind: "Project", text: "Launch moved to April 2.", truncated: false)

    @Test func suggestsFactsWithTheirSource() async throws {
        let script = ScriptedProvider(replies: [ScriptedProvider.say("""
            Here you go:
            ```json
            {"facts": [{"fact": "The garden app launches on April 2.", "subject": "Work", "quote": "Launch moved to April 2"}, {"fact": ""}]}
            ```
            """)])
        let found = try await MemoryLearner.suggestions(from: piece, subjects: ["Work"], provider: script)
        #expect(found.map(\.text) == ["The garden app launches on April 2."])
        #expect(found.first?.source.kind == .project)
        #expect(found.first?.source.quote == "Launch moved to April 2")
        #expect(throws: MemoryLearner.Unreadable.self) { try MemoryLearner.parse("I can't.", source: MemorySource(.other)) }
    }

    @Test func siftsOutWhatIsKnown() {
        let source = MemorySource(.other)
        let found = ["Sister is Anne.", "Sister is Annette.", "Plays chess.", "plays chess"].map { MemorySuggestion(text: $0, subject: "", source: source) }
        let left = MemoryLearner.sifted(found, known: [fact("Sister is Anne.")])
        #expect(left.map(\.text) == ["Sister is Annette.", "Plays chess."])
        #expect(left.map(\.isPicked) == [false, true])
        #expect(left.last?.subject == MemoryStore.defaultSubject)
    }

    @Test func longItemsAreReadInParts() {
        let text = (0..<100).map { "line \($0)" }.joined(separator: "\n")
        let parts = MemoryLearner.parts(text, budget: 120)
        #expect(parts.joined() == text)
        #expect(parts.allSatisfy { $0.count <= 120 })
    }

    @Test func readItemsAreMarkedUntilTheyChange() async throws {
        let model = MemoryModel(store: MemoryStore(root: try tempLibrary().root))
        let learning = MemoryLearning()
        learning.start([piece], known: [], provider: ScriptedProvider(replies: [ScriptedProvider.say(#"{"facts": [{"fact": "Plays chess.", "subject": "Hobbies"}]}"#)]))
        for _ in 0..<200 {
            if case .review = learning.step { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.keep(learning.found, read: learning.read))
        #expect(model.facts.map(\.text) == ["Plays chess."])
        let key = MemoryLearner.key(piece.source)
        #expect(try model.store.wasRead(key, text: piece.text))
        #expect(try !model.store.wasRead(key, text: piece.text + "!"))
    }
}
