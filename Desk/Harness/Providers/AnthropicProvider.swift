import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Claude through Anthropic's Messages API (raw HTTP: there is no official Swift SDK).
///
/// - Adaptive thinking is on; Claude's thinking blocks come back as `.opaque` parts and are
///   sent back unchanged, which the API requires for tool use with thinking.
/// - Tools are sent as client tools; Claude's `tool_use` blocks become `.toolCall` parts.
/// - On models that support it, server-side refusal fallbacks are on (`fallbacks: "default"`):
///   if a safety classifier declines, the API retries on a fallback model inside the same call.
public struct AnthropicProvider: ModelProvider {
    public static let providerID = "anthropic"
    public static let defaultBaseURL = URL(string: "https://api.anthropic.com/v1")!
    public static let defaultModel = "claude-opus-5-5"
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    /// Models known to the settings picker. Any other id can be typed in.
    public static let knownModels = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"]

    public var apiKey: String
    public var model: String
    public var baseURL: URL
    public var displayName: String
    public var transport: any HTTPTransport
    public var timeout: TimeInterval

    public init(apiKey: String, model: String = AnthropicProvider.defaultModel, baseURL: URL = AnthropicProvider.defaultBaseURL,
                displayName: String = "Claude", transport: any HTTPTransport = URLSessionTransport(), timeout: TimeInterval = 300) {
        self.apiKey = apiKey
        self.model = model
        self.baseURL = baseURL
        self.displayName = displayName
        self.transport = transport
        self.timeout = timeout
    }

    public var info: ProviderInfo {
        ProviderInfo(name: displayName, model: model, isLocal: false, contextCharacters: 600_000, supportsImages: true, supportsTools: true)
    }

    /// The models that take `fallbacks` (Opus 5.5 / 5, Fable 5.x, Sonnet 5.5).
    var usesRefusalFallbacks: Bool {
        ["claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5", "claude-fable-5-1", "claude-fable-5-2"].contains(model)
    }

    /// Haiku 4.5 and older take thinking budgets, not adaptive thinking; leave thinking off there.
    var usesAdaptiveThinking: Bool {
        !(model.hasPrefix("claude-3") || model.hasPrefix("claude-haiku-4") || model.hasPrefix("claude-sonnet-4-5") || model.hasPrefix("claude-opus-4-5") || model.hasPrefix("claude-opus-4-1") || model.hasPrefix("claude-opus-4-0") || model.hasPrefix("claude-sonnet-4-0"))
    }

    // MARK: Request

    /// The request body; separate so tests can check it without a network.
    public func body(for request: ModelRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "max_tokens": .number(Double(request.maxTokens)),
            "messages": .array(request.messages.map(Self.encode)),
        ]
        if !request.system.isEmpty { body["system"] = .string(request.system) }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                ["name": .string(tool.name), "description": .string(tool.description), "input_schema": tool.inputSchema]
            })
        }
        if usesAdaptiveThinking { body["thinking"] = ["type": "adaptive"] }
        if let effort = request.effort { body["output_config"] = ["effort": .string(effort.rawValue)] }
        if usesRefusalFallbacks { body["fallbacks"] = "default" }
        return .object(body)
    }

    public func urlRequest(for request: ModelRequest) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ModelError.notConfigured("Add your Anthropic API key to use Claude.")
        }
        var headers = ["x-api-key": apiKey, "anthropic-version": Self.apiVersion]
        if usesRefusalFallbacks { headers["anthropic-beta"] = Self.fallbackBeta }
        return try HTTPJSON.post(baseURL.appendingPathComponent("messages"), body: body(for: request), headers: headers, timeout: timeout)
    }

    static func encode(_ message: ChatMessage) -> JSONValue {
        // Tool results go first in a user turn, as the API requires.
        let ordered = message.content.filter { if case .toolResult = $0 { return true } else { return false } }
            + message.content.filter { if case .toolResult = $0 { return false } else { return true } }
        let blocks: [JSONValue] = ordered.compactMap { (part: ContentPart) -> JSONValue? in
            switch part {
            case .text(let t):
                return t.isEmpty ? nil : ["type": "text", "text": .string(t)]
            case .image(let image):
                return imageBlock(image)
            case .toolCall(let call):
                let input: JSONValue = call.arguments.objectValue != nil ? call.arguments : [:]
                return ["type": "tool_use", "id": .string(call.id), "name": .string(call.name), "input": input]
            case .toolResult(let result):
                var content: [JSONValue] = [["type": "text", "text": .string(result.text.isEmpty ? "(no output)" : result.text)]]
                content += result.images.map(imageBlock)
                var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(result.callID), "content": .array(content)]
                if result.isError { block["is_error"] = true }
                return .object(block)
            case .opaque(let provider, let payload):
                return provider == providerID ? payload : nil
            }
        }
        return ["role": .string(message.role.rawValue), "content": .array(blocks)]
    }

    static func imageBlock(_ image: ImageInput) -> JSONValue {
        ["type": "image", "source": ["type": "base64", "media_type": .string(image.mimeType), "data": .string(image.data.base64EncodedString())]]
    }

    // MARK: Response

    public func respond(to request: ModelRequest) async throws -> ModelResponse {
        let (data, http) = try await transport.send(try urlRequest(for: request))
        guard http.statusCode == 200 else {
            throw ModelError.api(status: http.statusCode, message: HTTPJSON.errorMessage(data, status: http.statusCode))
        }
        return try Self.decode(data, requestedModel: model)
    }

    static func decode(_ data: Data, requestedModel: String) throws -> ModelResponse {
        guard let json = try? JSONValue.parse(data), let blocks = json["content"]?.arrayValue else {
            throw ModelError.badReply(String(decoding: data.prefix(200), as: UTF8.self))
        }
        var parts: [ContentPart] = []
        for block in blocks {
            switch block["type"]?.stringValue {
            case "text":
                parts.append(.text(block["text"]?.stringValue ?? ""))
            case "tool_use":
                parts.append(.toolCall(ToolCall(id: block["id"]?.stringValue ?? UUID().uuidString,
                                                name: block["name"]?.stringValue ?? "",
                                                arguments: block["input"] ?? [:])))
            default:
                // thinking, redacted_thinking, fallback, server tool blocks: keep as they came.
                parts.append(.opaque(provider: providerID, payload: block))
            }
        }
        let stop: StopReason
        switch json["stop_reason"]?.stringValue {
        case "end_turn", "stop_sequence": stop = .endTurn
        case "tool_use": stop = .toolUse
        case "max_tokens": stop = .maxTokens
        case "refusal": stop = .refusal
        case "pause_turn": stop = .pause
        default: stop = .other
        }
        let usage = TokenUsage(inputTokens: json["usage"]?["input_tokens"]?.intValue ?? 0,
                               outputTokens: json["usage"]?["output_tokens"]?.intValue ?? 0)
        return ModelResponse(message: ChatMessage(role: .assistant, content: parts), stopReason: stop, usage: usage,
                             model: json["model"]?.stringValue ?? requestedModel)
    }
}
