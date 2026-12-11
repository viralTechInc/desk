import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Asks a server which models it has: the settings screen's “Check connection”, and the
/// model picker for Ollama or LM Studio (whatever is downloaded on that machine).
public enum ModelCatalog {
    public static func listModels(_ config: ProviderConfig, apiKey: String?, transport: any HTTPTransport = URLSessionTransport()) async throws -> [String] {
        var request = URLRequest(url: config.baseURL.appendingPathComponent("models"))
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch config.kind {
        case .anthropic:
            guard !key.isEmpty else { throw ModelError.notConfigured("Add your Anthropic API key first.") }
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")
        default:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization") }
            else if config.kind.needsAPIKey { throw ModelError.notConfigured("Add an API key first.") }
        }
        let (data, http) = try await transport.send(request)
        guard (200..<300).contains(http.statusCode) else {
            throw ModelError.api(status: http.statusCode, message: HTTPJSON.errorMessage(data, status: http.statusCode))
        }
        guard let list = (try? JSONValue.parse(data))?["data"]?.arrayValue else {
            throw ModelError.badReply("No model list at \(request.url?.absoluteString ?? "")")
        }
        return list.compactMap { $0["id"]?.stringValue }.sorted()
    }
}
