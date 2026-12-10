import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a model is and what it can do, for settings screens and for callers that adapt to it
/// (an importer chunks text by `contextCharacters`; images are only sent when `supportsImages`).
public struct ProviderInfo: Sendable, Hashable, Codable {
    /// Shown to the person: "Claude", "ChatGPT", "Ollama", …
    public var name: String
    public var model: String
    /// True when the model runs on the person's own machine or network: nothing leaves it.
    public var isLocal: Bool
    /// About how much text fits in one request, in characters (≈ 4 per token, kept conservative).
    public var contextCharacters: Int
    public var supportsImages: Bool
    public var supportsTools: Bool

    public init(name: String, model: String, isLocal: Bool, contextCharacters: Int, supportsImages: Bool, supportsTools: Bool) {
        self.name = name
        self.model = model
        self.isLocal = isLocal
        self.contextCharacters = contextCharacters
        self.supportsImages = supportsImages
        self.supportsTools = supportsTools
    }
}

/// One model behind one API. Everything in Desk that talks to a model goes through this:
/// the assistant's agent loop, importers that condense and sort data, the week check.
public protocol ModelProvider: Sendable {
    var info: ProviderInfo { get }
    /// One request, one reply. Tool calls come back in the reply; running them is the
    /// caller's job (see `AgentSession`).
    func respond(to request: ModelRequest) async throws -> ModelResponse
}

extension ModelProvider {
    /// A plain completion: one prompt in, the reply's text out.
    public func complete(system: String, prompt: String, maxTokens: Int = 4_000) async throws -> String {
        let response = try await respond(to: ModelRequest(system: system, messages: [.user(prompt)], maxTokens: maxTokens))
        if response.stopReason == .refusal { throw ModelError.api(status: 200, message: "The model declined this request.") }
        return response.message.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A caption for an image: what it shows, any text in it, and when/where it seems taken.
    public func describeImage(data: Data, mimeType: String, prompt: String? = nil) async throws -> String {
        guard info.supportsImages else { throw ModelError.unsupported("\(info.name) (\(info.model)) cannot read images.") }
        let ask = prompt ?? "Describe this image for a personal archive in two or three sentences: what it shows, any readable text, and anything that dates or places it. No preamble."
        let request = ModelRequest(
            system: "You describe images from a person's own library, plainly and briefly.",
            messages: [.user(ask, images: [ImageInput(data: data, mimeType: mimeType)])],
            maxTokens: 1_000)
        let response = try await respond(to: request)
        return response.message.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - HTTP

/// The network seam: providers send through this so tests can answer without a network.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ModelError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw ModelError.network("No HTTP response") }
        return (data, http)
    }
}

enum HTTPJSON {
    static func post(_ url: URL, body: JSONValue, headers: [String: String], timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = Data(body.jsonString().utf8)
        request.timeoutInterval = timeout
        return request
    }

    /// The most useful message in an error body, from either API family.
    static func errorMessage(_ data: Data, status: Int) -> String {
        if let json = try? JSONValue.parse(data) {
            if let m = json["error"]?["message"]?.stringValue { return m }
            if let m = json["error"]?.stringValue { return m }
            if let m = json["message"]?.stringValue { return m }
        }
        let text = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "HTTP \(status)" : text
    }
}
