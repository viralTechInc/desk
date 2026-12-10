import Foundation

// The provider-neutral conversation: what Desk keeps, shows and sends. Each provider turns it
// into its own wire format and back. Nothing here imports a platform framework, so the same
// types compile for the Mac app, the iPhone app, desk-agent and the tests.

/// An image the model can look at: the bytes as stored, never re-encoded.
public struct ImageInput: Sendable, Hashable, Codable {
    public var data: Data
    /// image/jpeg, image/png, image/gif or image/webp.
    public var mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }

    /// The MIME type from a file extension; nil for files that are not images a model reads.
    public static func mimeType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        default: return nil
        }
    }
}

/// The model asking Desk to run one of its tools.
public struct ToolCall: Sendable, Hashable, Codable {
    public var id: String
    public var name: String
    public var arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// What a tool gave back, sent to the model in the next user turn.
public struct ToolResult: Sendable, Hashable, Codable {
    public var callID: String
    public var text: String
    /// Images the tool returns for the model to see (e.g. view_image).
    public var images: [ImageInput]
    public var isError: Bool

    public init(callID: String, text: String, images: [ImageInput] = [], isError: Bool = false) {
        self.callID = callID
        self.text = text
        self.images = images
        self.isError = isError
    }
}

public enum ContentPart: Sendable, Hashable, Codable {
    case text(String)
    case image(ImageInput)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    /// A block only its own provider understands (Claude's thinking blocks with their
    /// signature, fallback markers, …). Kept byte for byte and sent back unchanged to that
    /// provider; other providers skip it.
    case opaque(provider: String, payload: JSONValue)

    public var text: String? {
        if case .text(let t) = self { return t }
        return nil
    }
}

public enum ChatRole: String, Sendable, Hashable, Codable {
    case user
    case assistant
}

public struct ChatMessage: Sendable, Hashable, Codable {
    public var role: ChatRole
    public var content: [ContentPart]

    public init(role: ChatRole, content: [ContentPart]) {
        self.role = role
        self.content = content
    }

    public static func user(_ text: String, images: [ImageInput] = []) -> ChatMessage {
        ChatMessage(role: .user, content: images.map(ContentPart.image) + [.text(text)])
    }

    public static func assistant(_ text: String) -> ChatMessage {
        ChatMessage(role: .assistant, content: [.text(text)])
    }

    /// The text parts, joined.
    public var text: String {
        content.compactMap(\.text).joined()
    }

    public var toolCalls: [ToolCall] {
        content.compactMap { if case .toolCall(let c) = $0 { return c } else { return nil } }
    }
}

/// A tool as the model sees it: a name, what it does, and a JSON Schema for its arguments.
public struct ToolSpec: Sendable, Hashable, Codable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

/// How hard the model should think. Claude maps it to `output_config.effort`; providers
/// that have no such setting ignore it.
public enum ReasoningEffort: String, Sendable, Hashable, Codable, CaseIterable {
    case low, medium, high, xhigh, max
}

public struct ModelRequest: Sendable, Hashable {
    public var system: String
    public var messages: [ChatMessage]
    public var tools: [ToolSpec]
    public var maxTokens: Int
    public var effort: ReasoningEffort?

    public init(system: String, messages: [ChatMessage], tools: [ToolSpec] = [], maxTokens: Int = 16_000, effort: ReasoningEffort? = nil) {
        self.system = system
        self.messages = messages
        self.tools = tools
        self.maxTokens = maxTokens
        self.effort = effort
    }
}

public enum StopReason: String, Sendable, Hashable, Codable {
    /// The model finished its reply.
    case endTurn
    /// The model wants tools run; the reply holds the calls.
    case toolUse
    /// The reply was cut off at maxTokens.
    case maxTokens
    /// The model declined (Claude's safety classifiers).
    case refusal
    /// The provider paused a long turn; send the conversation back to continue it.
    case pause
    case other
}

public struct TokenUsage: Sendable, Hashable, Codable {
    public var inputTokens: Int
    public var outputTokens: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(inputTokens: a.inputTokens + b.inputTokens, outputTokens: a.outputTokens + b.outputTokens)
    }
}

public struct ModelResponse: Sendable, Hashable {
    /// The assistant turn, to append to the conversation as it is.
    public var message: ChatMessage
    public var stopReason: StopReason
    public var usage: TokenUsage
    /// The model that answered (a server-side fallback can differ from the one asked).
    public var model: String

    public init(message: ChatMessage, stopReason: StopReason, usage: TokenUsage = TokenUsage(), model: String) {
        self.message = message
        self.stopReason = stopReason
        self.usage = usage
        self.model = model
    }
}

public enum ModelError: Error, Sendable, Equatable, LocalizedError {
    /// No API key, a bad endpoint, a model name missing.
    case notConfigured(String)
    case network(String)
    /// The provider answered with an error status.
    case api(status: Int, message: String)
    /// The reply could not be read.
    case badReply(String)
    /// The provider cannot do what was asked (images on a text-only model, …).
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let m): return m
        case .network(let m): return "Could not reach the model: \(m)"
        case .api(let status, let m): return "The model service answered \(status): \(m)"
        case .badReply(let m): return "The model's reply could not be read: \(m)"
        case .unsupported(let m): return m
        }
    }
}
