import Testing
import Foundation
@testable import Desk

/// Answers every request with one canned HTTP reply and keeps what was sent.
private final class CannedTransport: HTTPTransport, @unchecked Sendable {
    let status: Int
    let body: String
    private let lock = NSLock()
    private var sent: [URLRequest] = []

    init(status: Int = 200, body: String) {
        self.status = status
        self.body = body
    }

    var requests: [URLRequest] { lock.withLock { sent } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { sent.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

private func tempLibrary() throws -> LibraryWorkspace {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-harness-\(UUID().uuidString)", isDirectory: true)
    let library = LibraryWorkspace(root: root)
    try library.prepare()
    return library
}

private func body(_ request: URLRequest) throws -> JSONValue {
    try JSONValue.parse(request.httpBody ?? Data())
}

@Suite("Harness: JSON")
struct HarnessJSONTests {
    @Test func roundTripsAndPrintsWholeNumbersWithoutAFraction() throws {
        let value: JSONValue = ["a": 1, "b": [true, .null, "x"], "c": 1.5]
        #expect(value.jsonString() == #"{"a":1,"b":[true,null,"x"],"c":1.5}"#)
        #expect(try JSONValue.parse(value.jsonString()) == value)
        #expect(value["b"]?.arrayValue?.count == 3)
        #expect(JSONValue.string("12").intValue == 12)
    }
}

@Suite("Harness: Claude provider")
struct AnthropicProviderTests {
    let provider = AnthropicProvider(apiKey: "sk-ant-test")

    @Test func requestUsesAdaptiveThinkingFallbacksAndClientTools() throws {
        let request = ModelRequest(system: "sys", messages: [.user("hi")],
                                   tools: [ToolSpec(name: "t", description: "d", inputSchema: ToolSchema.object([]))], maxTokens: 1000, effort: .high)
        let urlRequest = try provider.urlRequest(for: request)
        #expect(urlRequest.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(urlRequest.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(urlRequest.value(forHTTPHeaderField: "anthropic-version") == AnthropicProvider.apiVersion)
        #expect(urlRequest.value(forHTTPHeaderField: "anthropic-beta") == AnthropicProvider.fallbackBeta)
        let json = try body(urlRequest)
        #expect(json["model"] == "claude-opus-5-5")
        #expect(json["thinking"] == ["type": "adaptive"])
        #expect(json["output_config"] == ["effort": "high"])
        #expect(json["fallbacks"] == "default")
        #expect(json["temperature"] == nil)
        #expect(json["tools"]?.arrayValue?.first?["input_schema"]?["type"] == "object")
    }

    @Test func missingKeyIsAClearError() {
        #expect(throws: ModelError.self) { try AnthropicProvider(apiKey: " ").urlRequest(for: ModelRequest(system: "", messages: [.user("x")])) }
    }

    @Test func toolResultsComeFirstAndOpaqueBlocksGoBackUnchanged() {
        let thinking: JSONValue = ["type": "thinking", "thinking": "", "signature": "sig"]
        let assistant = ChatMessage(role: .assistant, content: [.opaque(provider: "anthropic", payload: thinking), .text("Let me look."),
                                                              .toolCall(ToolCall(id: "tu_1", name: "library_list", arguments: [:]))])
        let encodedAssistant = AnthropicProvider.encode(assistant)
        #expect(encodedAssistant["content"]?.arrayValue?.first == thinking)
        #expect(encodedAssistant["content"]?.arrayValue?.last?["type"] == "tool_use")

        let image = ImageInput(data: Data([1, 2, 3]), mimeType: "image/png")
        let user = ChatMessage(role: .user, content: [.text("and this"), .toolResult(ToolResult(callID: "tu_1", text: "ok", images: [image], isError: true))])
        let blocks = AnthropicProvider.encode(user)["content"]?.arrayValue ?? []
        #expect(blocks.first?["type"] == "tool_result")
        #expect(blocks.first?["is_error"] == true)
        #expect(blocks.first?["content"]?.arrayValue?.last?["source"]?["data"] == .string(Data([1, 2, 3]).base64EncodedString()))
        #expect(blocks.last?["type"] == "text")

        // Another provider's private block is left out.
        let foreign = ChatMessage(role: .assistant, content: [.opaque(provider: "other", payload: ["x": 1]), .text("hi")])
        #expect(AnthropicProvider.encode(foreign)["content"]?.arrayValue?.count == 1)
    }

    @Test func replyBecomesNeutralParts() async throws {
        let reply = """
        {"model":"claude-opus-5-5","stop_reason":"tool_use","usage":{"input_tokens":12,"output_tokens":34},
         "content":[{"type":"thinking","thinking":"","signature":"abc"},{"type":"text","text":"Looking."},
                    {"type":"tool_use","id":"tu_9","name":"library_list","input":{"path":"Inbox"}}]}
        """
        let transport = CannedTransport(body: reply)
        let p = AnthropicProvider(apiKey: "k", transport: transport)
        let response = try await p.respond(to: ModelRequest(system: "", messages: [.user("x")]))
        #expect(response.stopReason == .toolUse)
        #expect(response.usage == TokenUsage(inputTokens: 12, outputTokens: 34))
        #expect(response.message.text == "Looking.")
        #expect(response.message.toolCalls == [ToolCall(id: "tu_9", name: "library_list", arguments: ["path": "Inbox"])])
        guard case .opaque(let provider, let payload) = response.message.content.first else { Issue.record("thinking was not kept"); return }
        #expect(provider == "anthropic")
        #expect(payload["signature"] == "abc")
    }

    @Test func errorStatusCarriesTheAPIMessage() async {
        let transport = CannedTransport(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)
        let p = AnthropicProvider(apiKey: "k", transport: transport)
        await #expect(throws: ModelError.api(status: 401, message: "invalid x-api-key")) {
            try await p.respond(to: ModelRequest(system: "", messages: [.user("x")]))
        }
    }
}

@Suite("Harness: OpenAI-compatible provider")
struct OpenAICompatibleProviderTests {
    @Test func ollamaPresetIsLocalAndNeedsNoKey() throws {
        let provider = ProviderFactory.make(ProviderConfig(kind: .ollama), apiKey: nil)
        #expect(provider.info.isLocal)
        let request = try (provider as! OpenAICompatibleProvider).urlRequest(for: ModelRequest(system: "s", messages: [.user("hi")], maxTokens: 50))
        #expect(request.url?.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "authorization") == nil)
        let json = try body(request)
        #expect(json["max_tokens"] == 50)
        #expect(json["messages"]?.arrayValue?.first == ["role": "system", "content": "s"])
        #expect(json["messages"]?.arrayValue?.last == ["role": "user", "content": "hi"])
    }

    @Test func openAINeedsAKeyAndUsesMaxCompletionTokens() throws {
        let noKey = ProviderFactory.make(ProviderConfig(kind: .openAI), apiKey: nil) as! OpenAICompatibleProvider
        #expect(throws: ModelError.self) { try noKey.urlRequest(for: ModelRequest(system: "", messages: [.user("x")])) }
        let withKey = ProviderFactory.make(ProviderConfig(kind: .openAI), apiKey: "sk-x") as! OpenAICompatibleProvider
        let request = try withKey.urlRequest(for: ModelRequest(system: "", messages: [.user("x")], maxTokens: 10))
        #expect(request.value(forHTTPHeaderField: "authorization") == "Bearer sk-x")
        #expect(try body(request)["max_completion_tokens"] == 10)
    }

    @Test func toolTurnsMapToToolMessagesAndImagesToDataURLs() {
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "http://localhost:1234/v1")!, model: "m", displayName: "LM Studio", isLocal: true)
        let call = ToolCall(id: "c1", name: "library_view_image", arguments: ["path": "a.png"])
        let assistant = provider.encode(ChatMessage(role: .assistant, content: [.toolCall(call)]))
        #expect(assistant.first?["content"] == JSONValue.null)
        #expect(assistant.first?["tool_calls"]?.arrayValue?.first?["function"]?["arguments"] == #"{"path":"a.png"}"#)

        let image = ImageInput(data: Data([9]), mimeType: "image/png")
        let results = provider.encode(ChatMessage(role: .user, content: [.toolResult(ToolResult(callID: "c1", text: "Image a.png", images: [image]))]))
        #expect(results.count == 2)
        #expect(results.first?["role"] == "tool")
        #expect(results.first?["tool_call_id"] == "c1")
        let url = results.last?["content"]?.arrayValue?.last?["image_url"]?["url"]?.stringValue
        #expect(url == "data:image/png;base64,\(Data([9]).base64EncodedString())")
    }

    @Test func replyWithToolCallsDecodes() throws {
        let reply = """
        {"model":"qwen3-vl","choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":"",
          "tool_calls":[{"id":"","type":"function","function":{"name":"library_list","arguments":"{\\"path\\":\\"Inbox\\"}"}}]}}],
         "usage":{"prompt_tokens":5,"completion_tokens":6}}
        """
        let response = try OpenAICompatibleProvider.decode(Data(reply.utf8), requestedModel: "x")
        #expect(response.stopReason == .toolUse)
        #expect(response.model == "qwen3-vl")
        let call = try #require(response.message.toolCalls.first)
        #expect(call.name == "library_list")
        #expect(call.arguments == ["path": "Inbox"])
        #expect(call.id.hasPrefix("call_0_"))   // local servers can leave the id empty
        #expect(response.usage == TokenUsage(inputTokens: 5, outputTokens: 6))
    }
}

@Suite("Harness: library tools")
struct LibraryToolTests {
    func tool(_ library: LibraryWorkspace, _ name: String) throws -> any HarnessTool {
        try #require(library.tools().first { $0.spec.name == name })
    }

    @Test func pathsCannotLeaveTheLibrary() throws {
        let library = try tempLibrary()
        #expect(throws: ToolFailure.self) { try library.url(for: "../outside") }
        #expect(throws: ToolFailure.self) { try library.url(for: "a/../../b") }
        #expect(try library.url(for: "/Inbox/") == library.root.appendingPathComponent("Inbox").standardizedFileURL)
    }

    @Test func notesAreCreatedAppendedAndNeverSilentlyOverwritten() async throws {
        let library = try tempLibrary()
        let write = try tool(library, "library_write_note")
        _ = try await write.run(ToolArguments(["path": "People/Marie", "text": "Met in Lyon."]))
        let url = library.root.appendingPathComponent("People/Marie.md")
        #expect(try String(contentsOf: url, encoding: .utf8) == "Met in Lyon.")
        await #expect(throws: ToolFailure.self) { try await write.run(ToolArguments(["path": "People/Marie.md", "text": "x"])) }
        _ = try await write.run(ToolArguments(["path": "People/Marie.md", "text": "Likes tea.", "mode": "append"]))
        #expect(try String(contentsOf: url, encoding: .utf8) == "Met in Lyon.\n\nLikes tea.")
        #expect(write.effect == .write)
    }

    @Test func moveSortsIntoFoldersAndDeleteGoesToTrash() async throws {
        let library = try tempLibrary()
        try Data([1]).write(to: library.root.appendingPathComponent("Inbox/photo.jpg"))
        _ = try await tool(library, "library_create_folder").run(ToolArguments(["path": "Travel/Japan"]))
        _ = try await tool(library, "library_move").run(ToolArguments(["from": "Inbox/photo.jpg", "to": "Travel/Japan"]))
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("Travel/Japan/photo.jpg").path))

        let delete = try tool(library, "library_delete")
        #expect(delete.effect == .destructive)
        _ = try await delete.run(ToolArguments(["path": "Travel/Japan/photo.jpg"]))
        #expect(!FileManager.default.fileExists(atPath: library.root.appendingPathComponent("Travel/Japan/photo.jpg").path))
        let trash = try FileManager.default.contentsOfDirectory(atPath: library.root.appendingPathComponent(".trash").path)
        #expect(trash.count == 1)
    }

    @Test func rememberFilesFactsUnderTopics() async throws {
        let library = try tempLibrary()
        let date = Date(timeIntervalSince1970: 1_765_000_000)
        let remember = try #require(library.tools(now: { date }).first { $0.spec.name == "memory_remember" })
        _ = try await remember.run(ToolArguments(["fact": "Prefers mornings for deep work.", "topic": "Preferences"]))
        _ = try await remember.run(ToolArguments(["fact": "Sister is Anne.", "topic": "People"]))
        _ = try await remember.run(ToolArguments(["fact": "Drinks tea, not coffee.", "topic": "Preferences"]))
        let text = try String(contentsOf: library.root.appendingPathComponent(LibraryWorkspace.memoryNote), encoding: .utf8)
        let preferences = try #require(text.range(of: "## Preferences"))
        let people = try #require(text.range(of: "## People"))
        let tea = try #require(text.range(of: "Drinks tea"))
        #expect(preferences.lowerBound < tea.lowerBound && tea.lowerBound < people.lowerBound)
    }

    @Test func viewImageReturnsTheImageAndReadPagesLongText() async throws {
        let library = try tempLibrary()
        try Data([0x89, 0x50]).write(to: library.root.appendingPathComponent("Inbox/a.png"))
        let seen = try await tool(library, "library_view_image").run(ToolArguments(["path": "Inbox/a.png"]))
        #expect(seen.images == [ImageInput(data: Data([0x89, 0x50]), mimeType: "image/png")])

        try String(repeating: "abc", count: 10).write(to: library.root.appendingPathComponent("long.txt"), atomically: true, encoding: .utf8)
        let part = try await tool(library, "library_read").run(ToolArguments(["path": "long.txt", "max_chars": 10]))
        let json = try JSONValue.parse(part.text)
        #expect(json["text"] == "abcabcabca")
        #expect(json["next_offset"] == 10)
        #expect(library.tools(canSeeImages: false).contains { $0.spec.name == "library_view_image" } == false)
    }
}

@Suite("Harness: agent loop")
struct AgentSessionTests {
    @Test func runsToolsUntilTheModelAnswers() async throws {
        let library = try tempLibrary()
        let script = ScriptedProvider(replies: [
            ScriptedProvider.call([ToolCall(id: "1", name: "library_create_folder", arguments: ["path": "Recipes"]),
                                   ToolCall(id: "2", name: "library_write_note", arguments: ["path": "Recipes/Crêpes", "text": "Flour, eggs, milk."])],
                                  text: "Filing it."),
            ScriptedProvider.say("Saved under Recipes/Crêpes.md."),
        ])
        let session = AgentSession(provider: script, system: AssistantPrompt.system(), tools: library.tools())
        let events = EventLog()
        let turn = try await session.send("Save my crêpe recipe") { events.add($0) }

        #expect(turn.reply == "Saved under Recipes/Crêpes.md.")
        #expect(turn.steps == 2)
        #expect(turn.toolCalls == 2)
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("Recipes/Crêpes.md").path))

        // The second request carried both results in one user turn, after the assistant's calls.
        let second = try #require(script.requests.last)
        let resultTurn = try #require(second.messages.last)
        #expect(resultTurn.role == .user)
        #expect(resultTurn.content.count == 2)
        #expect(second.tools.map(\.name) == second.tools.map(\.name).sorted())
        #expect(events.all.contains(.text("Filing it.")))
        let messages = await session.messages
        #expect(messages.count == 4)
    }

    @Test func destructiveToolsWaitForAYes() async throws {
        let library = try tempLibrary()
        try "x".write(to: library.root.appendingPathComponent("Inbox/old.md"), atomically: true, encoding: .utf8)
        let script = ScriptedProvider(replies: [
            ScriptedProvider.call([ToolCall(id: "d", name: "library_delete", arguments: ["path": "Inbox/old.md"])]),
            ScriptedProvider.say("Left it."),
        ])
        let session = AgentSession(provider: script, system: "", tools: library.tools(), approver: { _, _ in false })
        _ = try await session.send("clean up")
        #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent("Inbox/old.md").path))
        let result = try #require(script.requests.last?.messages.last?.content.first)
        guard case .toolResult(let r) = result else { Issue.record("no tool result"); return }
        #expect(r.isError)
    }

    @Test func readOnlyOffersNoWritingTools() async throws {
        let library = try tempLibrary()
        let script = ScriptedProvider(replies: [ScriptedProvider.say("ok")])
        let session = AgentSession(provider: script, system: "", tools: library.tools(), options: AgentOptions(approval: .readOnly))
        _ = try await session.send("hi")
        let names = script.requests.first?.tools.map(\.name) ?? []
        #expect(names.contains("library_list"))
        #expect(!names.contains("library_write_note"))
        #expect(!names.contains("library_delete"))
    }

    @Test func unknownToolsAndBadArgumentsGoBackAsErrors() async throws {
        let script = ScriptedProvider(replies: [
            ScriptedProvider.call([ToolCall(id: "a", name: "nope", arguments: [:]), ToolCall(id: "b", name: "library_list", arguments: "not json")]),
            ScriptedProvider.say("Sorry."),
        ])
        let session = AgentSession(provider: script, system: "", tools: try tempLibrary().tools())
        _ = try await session.send("go")
        let results = script.requests.last?.messages.last?.content ?? []
        #expect(results.count == 2)
        #expect(results.allSatisfy { if case .toolResult(let r) = $0 { return r.isError } else { return false } })
    }

    @Test func stopsAtTheStepLimit() async throws {
        let call = ScriptedProvider.call([ToolCall(id: "x", name: "library_list", arguments: [:])])
        let script = ScriptedProvider(replies: [call, call, call])
        let session = AgentSession(provider: script, system: "", tools: try tempLibrary().tools(), options: AgentOptions(maxSteps: 2))
        let turn = try await session.send("loop")
        #expect(turn.hitStepLimit)
        #expect(script.requests.count == 2)
    }

    @Test func plainCompletionHelperReturnsText() async throws {
        let script = ScriptedProvider(replies: [ScriptedProvider.say("  A summary.  ")])
        #expect(try await script.complete(system: "s", prompt: "p") == "A summary.")
        #expect(script.requests.first?.tools.isEmpty == true)
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [AgentEvent] = []
    func add(_ event: AgentEvent) { lock.withLock { events.append(event) } }
    var all: [AgentEvent] { lock.withLock { events } }
}
