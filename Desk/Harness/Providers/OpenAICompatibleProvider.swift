import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Any server that speaks OpenAI's Chat Completions API: OpenAI itself, and the local
/// runners Ollama (`http://localhost:11434/v1`), LM Studio (`http://localhost:1234/v1`),
/// llama.cpp's server, vLLM, Jan, and hosted gateways such as OpenRouter.
///
/// Tool calls use the `tools` / `tool_calls` fields; images go as base64 data URLs (Ollama and
/// LM Studio take only those, not web links). A local model without tool support simply
/// answers in text, and the agent loop ends there.
public struct OpenAICompatibleProvider: ModelProvider {
    public var baseURL: URL
    public var model: String
    public var apiKey: String?
    public var displayName: String
    public var isLocal: Bool
    public var supportsImages: Bool
    public var supportsTools: Bool
    public var contextCharacters: Int
    /// OpenAI's newer models take `max_completion_tokens`; most local servers take `max_tokens`.
    public var maxTokensField: String
    public var transport: any HTTPTransport
    public var timeout: TimeInterval

    public init(baseURL: URL, model: String, apiKey: String? = nil, displayName: String, isLocal: Bool,
                supportsImages: Bool = true, supportsTools: Bool = true, contextCharacters: Int = 24_000,
                maxTokensField: String = "max_tokens", transport: any HTTPTransport = URLSessionTransport(), timeout: TimeInterval = 600) {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.displayName = displayName
        self.isLocal = isLocal
        self.supportsImages = supportsImages
        self.supportsTools = supportsTools
        self.contextCharacters = contextCharacters
        self.maxTokensField = maxTokensField
        self.transport = transport
        self.timeout = timeout
    }

    public var info: ProviderInfo {
        ProviderInfo(name: displayName, model: model, isLocal: isLocal, contextCharacters: contextCharacters,
                     supportsImages: supportsImages, supportsTools: supportsTools)
    }

    // MARK: Request

    public func body(for request: ModelRequest) -> JSONValue {
        var messages: [JSONValue] = []
        if !request.system.isEmpty { messages.append(["role": "system", "content": .string(request.system)]) }
        for message in request.messages { messages += encode(message) }
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages),
            "stream": false,
        ]
        body[maxTokensField] = .number(Double(request.maxTokens))
        if supportsTools, !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                ["type": "function", "function": ["name": .string(tool.name), "description": .string(tool.description), "parameters": tool.inputSchema]]
            })
        }
        return .object(body)
    }

    public func urlRequest(for request: ModelRequest) throws -> URLRequest {
        var headers: [String: String] = [:]
        if let key = apiKey?.trimmingCharacters(in: .whitespaces), !key.isEmpty { headers["authorization"] = "Bearer \(key)" }
        else if !isLocal { throw ModelError.notConfigured("Add an API key for \(displayName).") }
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ModelError.notConfigured("Choose which \(displayName) model to use.")
        }
        return try HTTPJSON.post(baseURL.appendingPathComponent("chat/completions"), body: body(for: request), headers: headers, timeout: timeout)
    }

    /// One neutral message can become several here: tool results are their own `tool`
    /// messages, and images a tool returned follow them in a user message (tool messages
    /// carry text only).
    func encode(_ message: ChatMessage) -> [JSONValue] {
        switch message.role {
        case .assistant:
            var out: [String: JSONValue] = ["role": "assistant"]
            let text = message.text
            out["content"] = text.isEmpty ? .null : .string(text)
            let calls = message.toolCalls
            if !calls.isEmpty {
                out["tool_calls"] = .array(calls.map { call in
                    ["id": .string(call.id), "type": "function",
                     "function": ["name": .string(call.name), "arguments": .string(call.arguments.jsonString())]]
                })
            }
            return [.object(out)]
        case .user:
            var out: [JSONValue] = []
            var userParts: [JSONValue] = []
            var hasImage = false
            for part in message.content {
                switch part {
                case .toolResult(let result):
                    let text = result.isError ? "Error: \(result.text)" : result.text
                    out.append(["role": "tool", "tool_call_id": .string(result.callID), "content": .string(text.isEmpty ? "(no output)" : text)])
                    if supportsImages, !result.images.isEmpty {
                        userParts.append(["type": "text", "text": .string("Images returned by the tool call \(result.callID):")])
                        userParts += result.images.map(imagePart)
                        hasImage = true
                    }
                case .text(let t):
                    if !t.isEmpty { userParts.append(["type": "text", "text": .string(t)]) }
                case .image(let image):
                    if supportsImages {
                        userParts.append(imagePart(image))
                        hasImage = true
                    } else {
                        userParts.append(["type": "text", "text": "[An image was attached, but this model cannot see images.]"])
                    }
                case .toolCall, .opaque:
                    continue
                }
            }
            if !userParts.isEmpty {
                // Text-only turns go as a plain string, which every local server accepts.
                if !hasImage {
                    let joined = userParts.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n")
                    out.append(["role": "user", "content": .string(joined)])
                } else {
                    out.append(["role": "user", "content": .array(userParts)])
                }
            }
            return out
        }
    }

    func imagePart(_ image: ImageInput) -> JSONValue {
        ["type": "image_url", "image_url": ["url": .string("data:\(image.mimeType);base64,\(image.data.base64EncodedString())")]]
    }

    // MARK: Response

    public func respond(to request: ModelRequest) async throws -> ModelResponse {
        let (data, http) = try await transport.send(try urlRequest(for: request))
        guard (200..<300).contains(http.statusCode) else {
            var message = HTTPJSON.errorMessage(data, status: http.statusCode)
            if http.statusCode == 404, isLocal { message += " (is the model “\(model)” downloaded on that machine?)" }
            throw ModelError.api(status: http.statusCode, message: message)
        }
        return try Self.decode(data, requestedModel: model)
    }

    static func decode(_ data: Data, requestedModel: String) throws -> ModelResponse {
        guard let json = try? JSONValue.parse(data), let choice = json["choices"]?.arrayValue?.first, let message = choice["message"] else {
            throw ModelError.badReply(String(decoding: data.prefix(200), as: UTF8.self))
        }
        var parts: [ContentPart] = []
        if let text = message["content"]?.stringValue, !text.isEmpty { parts.append(.text(text)) }
        for (index, call) in (message["tool_calls"]?.arrayValue ?? []).enumerated() {
            let function = call["function"]
            let rawArguments = function?["arguments"]
            let arguments: JSONValue
            switch rawArguments ?? .null {
            case .string(let s): arguments = (try? JSONValue.parse(s)) ?? .string(s)   // a bad string is reported by the tool runner
            case .object(let o): arguments = .object(o)
            default: arguments = [:]
            }
            let givenID = call["id"]?.stringValue ?? ""
            let id = givenID.isEmpty ? "call_\(index)_\(UUID().uuidString.prefix(8))" : givenID
            parts.append(.toolCall(ToolCall(id: id, name: function?["name"]?.stringValue ?? "", arguments: arguments)))
        }
        let stop: StopReason
        switch choice["finish_reason"]?.stringValue {
        case "tool_calls", "function_call": stop = .toolUse
        case "length": stop = .maxTokens
        case "content_filter": stop = .refusal
        case "stop", nil: stop = parts.contains { if case .toolCall = $0 { return true } else { return false } } ? .toolUse : .endTurn
        default: stop = .other
        }
        let usage = TokenUsage(inputTokens: json["usage"]?["prompt_tokens"]?.intValue ?? 0,
                               outputTokens: json["usage"]?["completion_tokens"]?.intValue ?? 0)
        return ModelResponse(message: ChatMessage(role: .assistant, content: parts), stopReason: stop, usage: usage,
                             model: json["model"]?.stringValue ?? requestedModel)
    }
}
