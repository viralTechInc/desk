import Foundation

/// Lets the life-data import use any model the harness can reach: Claude, ChatGPT, or a
/// local model through Ollama, LM Studio or another OpenAI-compatible server. It forwards
/// to the provider and takes the name, locality and size limits from its `ProviderInfo`.
struct HarnessImportModel: ImportLanguageModel {
    let provider: any ModelProvider

    var name: String {
        let info = provider.info
        return info.model.isEmpty ? info.name : "\(info.model) (\(info.name))"
    }
    var isLocal: Bool { provider.info.isLocal }
    var contextCharacters: Int { provider.info.contextCharacters }
    var supportsImages: Bool { provider.info.supportsImages }

    func complete(system: String, prompt: String, maxTokens: Int) async throws -> String {
        try await provider.complete(system: system, prompt: prompt, maxTokens: maxTokens)
    }

    func describeImage(data: Data, mimeType: String) async throws -> String {
        try await provider.describeImage(data: data, mimeType: mimeType, prompt: nil)
    }
}
