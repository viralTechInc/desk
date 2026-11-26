import Foundation

/// A minimal client for Anthropic's Messages API (no official Swift SDK): one request, one
/// reply, no streaming. The key never leaves the process except in this header.
struct ClaudeClient: Sendable {
    var apiKey: String
    var model: String
    var session: URLSession = .shared

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    static let defaultModel = "claude-opus-5-5"

    struct Message: Codable, Sendable {
        var role: String
        var content: String
    }

    struct Request: Encodable, Sendable {
        var model: String
        var max_tokens: Int
        var system: String
        var messages: [Message]
    }

    struct Response: Decodable, Sendable {
        struct Block: Decodable, Sendable {
            var type: String
            var text: String?
        }
        var content: [Block]
        var stop_reason: String?
    }

    struct APIFailure: Decodable, Sendable {
        struct Inner: Decodable, Sendable {
            var type: String
            var message: String
        }
        var error: Inner
    }

    /// The request body Desk sends; separate so tests can check it without a network.
    func body(system: String, messages: [Message], maxTokens: Int) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Request(model: model, max_tokens: maxTokens, system: system, messages: messages))
    }

    func urlRequest(system: String, messages: [Message], maxTokens: Int) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.httpBody = try body(system: system, messages: messages, maxTokens: maxTokens)
        request.timeoutInterval = 90
        return request
    }

    /// The text blocks of the reply, joined.
    func complete(system: String, messages: [Message], maxTokens: Int = 1_500) async throws -> String {
        let request = try urlRequest(system: system, messages: messages, maxTokens: maxTokens)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AdvisorError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw AdvisorError.network("No response") }
        guard http.statusCode == 200 else {
            let message = (try? JSONDecoder().decode(APIFailure.self, from: data))?.error.message ?? "HTTP \(http.statusCode)"
            throw AdvisorError.api(http.statusCode, message)
        }
        return try Self.text(from: data)
    }

    static func text(from data: Data) throws -> String {
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else { throw AdvisorError.badReply }
        return decoded.content.compactMap { $0.type == "text" ? $0.text : nil }.joined()
    }
}

/// The week check with Claude, using the person's own API key: the review answers, the
/// coming week's plan and the conversation are sent to Anthropic for each reply.
struct ClaudeWeekAdvisor: WeekAdvisor {
    let client: ClaudeClient
    var displayName: String { "Claude" }
    var isCloud: Bool { true }

    static let system = AdvisorPrompts.role + "\n\n" + AdvisorPrompts.jsonFormat

    /// The conversation as the API wants it: the context as the first user message, then the
    /// turns so far (assistant replies as plain text), ending with the person's message.
    static func messages(context: WeekPlanContext, transcript: [AdvisorTurn]) -> [ClaudeClient.Message] {
        var messages = [ClaudeClient.Message(role: "user", content: context.rendered(limit: 14_000) + "\n\nCheck the plan for the coming week.")]
        for turn in transcript {
            messages.append(ClaudeClient.Message(role: turn.role == .user ? "user" : "assistant", content: turn.text))
        }
        return messages
    }

    func advise(context: WeekPlanContext, transcript: [AdvisorTurn]) async throws -> WeekAdvice {
        let text = try await client.complete(system: Self.system, messages: Self.messages(context: context, transcript: transcript))
        let raw = Self.parse(text)
        return WeekAdvice.make(message: raw.message, raw: raw.suggestions, context: context)
    }

    /// The JSON object in the reply (models sometimes wrap it in prose or a code fence).
    /// Anything unreadable becomes a plain message with no suggestions, never an error.
    static func parse(_ text: String) -> RawAdvice {
        if let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close {
            let slice = text[open...close]
            if let data = slice.data(using: .utf8), let advice = try? JSONDecoder().decode(RawAdvice.self, from: data) {
                return advice
            }
        }
        return RawAdvice(message: text.trimmingCharacters(in: .whitespacesAndNewlines), suggestions: [])
    }
}
