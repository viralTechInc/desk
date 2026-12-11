import Foundation

/// A provider that plays back replies written in advance and records what it was sent:
/// for tests, previews and demo mode, with no network and no key.
public final class ScriptedProvider: ModelProvider, @unchecked Sendable {
    public let info: ProviderInfo
    private let lock = NSLock()
    private var replies: [ModelResponse]
    private var received: [ModelRequest] = []

    public init(info: ProviderInfo = ProviderInfo(name: "Scripted", model: "scripted", isLocal: true, contextCharacters: 24_000, supportsImages: true, supportsTools: true),
                replies: [ModelResponse]) {
        self.info = info
        self.replies = replies
    }

    /// The requests it has answered, oldest first.
    public var requests: [ModelRequest] {
        lock.withLock { received }
    }

    public func respond(to request: ModelRequest) async throws -> ModelResponse {
        let next: ModelResponse? = lock.withLock {
            received.append(request)
            return replies.isEmpty ? nil : replies.removeFirst()
        }
        guard let next else { throw ModelError.badReply("The script has no more replies.") }
        return next
    }

    /// A reply that ends the turn with text.
    public static func say(_ text: String) -> ModelResponse {
        ModelResponse(message: .assistant(text), stopReason: .endTurn, usage: TokenUsage(inputTokens: 10, outputTokens: 5), model: "scripted")
    }

    /// A reply that calls tools, with optional text before the calls.
    public static func call(_ calls: [ToolCall], text: String = "") -> ModelResponse {
        var parts: [ContentPart] = text.isEmpty ? [] : [.text(text)]
        parts += calls.map(ContentPart.toolCall)
        return ModelResponse(message: ChatMessage(role: .assistant, content: parts), stopReason: .toolUse, usage: TokenUsage(inputTokens: 10, outputTokens: 5), model: "scripted")
    }
}
