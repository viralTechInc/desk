import Foundation

/// Claude through the app's existing Messages API client (the key from Settings → AI).
struct ClaudeImportModel: ImportLanguageModel {
    let client: ClaudeClient
    var name: String { "Claude" }
    var isLocal: Bool { false }
    var contextCharacters: Int { 400_000 }

    func complete(system: String, prompt: String, maxTokens: Int) async throws -> String {
        try await client.complete(system: system, messages: [ClaudeClient.Message(role: "user", content: prompt)], maxTokens: maxTokens)
    }
}
