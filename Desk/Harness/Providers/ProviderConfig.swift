import Foundation

/// Which kind of API a provider speaks, with the defaults for each.
public enum ProviderKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Claude, through Anthropic's API.
    case anthropic
    /// ChatGPT models, through OpenAI's API.
    case openAI
    /// Ollama on this machine or another one on the network.
    case ollama
    /// LM Studio's local server.
    case lmStudio
    /// Any other OpenAI-compatible server (llama.cpp, vLLM, Jan, OpenRouter, a company gateway…).
    case openAICompatible

    public var displayName: String {
        switch self {
        case .anthropic: return "Claude"
        case .openAI: return "ChatGPT"
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        case .openAICompatible: return "Custom server"
        }
    }

    public var defaultBaseURL: URL {
        switch self {
        case .anthropic: return AnthropicProvider.defaultBaseURL
        case .openAI: return URL(string: "https://api.openai.com/v1")!
        case .ollama: return URL(string: "http://localhost:11434/v1")!
        case .lmStudio: return URL(string: "http://localhost:1234/v1")!
        case .openAICompatible: return URL(string: "http://localhost:8080/v1")!
        }
    }

    /// A starting model; the person can type any other id their server has.
    public var defaultModel: String {
        switch self {
        case .anthropic: return AnthropicProvider.defaultModel
        case .openAI: return "gpt-6.2-astra"
        case .ollama: return "qwen3-vl"
        case .lmStudio, .openAICompatible: return ""
        }
    }

    /// Local runners need no key; a custom server may or may not.
    public var needsAPIKey: Bool {
        switch self {
        case .anthropic, .openAI: return true
        case .ollama, .lmStudio, .openAICompatible: return false
        }
    }

    /// True when requests stay on the person's own machine or network by default.
    public var isLocalByDefault: Bool {
        switch self {
        case .anthropic, .openAI: return false
        case .ollama, .lmStudio, .openAICompatible: return true
        }
    }
}

/// A saved choice of model, as settings keep it (UserDefaults, the sync folder, a file). The
/// API key is not in here: it lives in the Keychain under `keychainAccount`.
public struct ProviderConfig: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    public var kind: ProviderKind
    /// Shown in the picker: "Claude", "Ollama on the Mac mini", …
    public var name: String
    public var baseURL: URL
    public var model: String
    /// Overrides for what the model can do; nil = the kind's default.
    public var supportsImages: Bool?
    public var supportsTools: Bool?
    public var contextCharacters: Int?
    /// Set false for a custom server that is actually remote, so Desk says data leaves the device.
    public var isLocal: Bool?

    public init(id: UUID = UUID(), kind: ProviderKind, name: String? = nil, baseURL: URL? = nil, model: String? = nil,
                supportsImages: Bool? = nil, supportsTools: Bool? = nil, contextCharacters: Int? = nil, isLocal: Bool? = nil) {
        self.id = id
        self.kind = kind
        self.name = name ?? kind.displayName
        self.baseURL = baseURL ?? kind.defaultBaseURL
        self.model = model ?? kind.defaultModel
        self.supportsImages = supportsImages
        self.supportsTools = supportsTools
        self.contextCharacters = contextCharacters
        self.isLocal = isLocal
    }

    /// The Keychain account its API key is stored under.
    public var keychainAccount: String { "harness.key.\(id.uuidString)" }

    /// The choices a fresh install offers.
    public static let presets: [ProviderConfig] = ProviderKind.allCases.map { ProviderConfig(kind: $0) }
}

public enum ProviderFactory {
    /// A ready provider for a saved config. `apiKey` comes from the Keychain (or the
    /// environment, in desk-agent); local runners accept nil.
    public static func make(_ config: ProviderConfig, apiKey: String?, transport: any HTTPTransport = URLSessionTransport()) -> any ModelProvider {
        switch config.kind {
        case .anthropic:
            return AnthropicProvider(apiKey: apiKey ?? "", model: config.model.isEmpty ? AnthropicProvider.defaultModel : config.model,
                                     baseURL: config.baseURL, displayName: config.name, transport: transport)
        case .openAI:
            return OpenAICompatibleProvider(baseURL: config.baseURL, model: config.model, apiKey: apiKey, displayName: config.name,
                                            isLocal: config.isLocal ?? false, supportsImages: config.supportsImages ?? true,
                                            supportsTools: config.supportsTools ?? true, contextCharacters: config.contextCharacters ?? 400_000,
                                            maxTokensField: "max_completion_tokens", transport: transport)
        case .ollama, .lmStudio, .openAICompatible:
            // Local models: modest context by default (Ollama's default window is a few
            // thousand tokens unless the model file raises it), so importers chunk small.
            return OpenAICompatibleProvider(baseURL: config.baseURL, model: config.model, apiKey: apiKey, displayName: config.name,
                                            isLocal: config.isLocal ?? config.kind.isLocalByDefault,
                                            supportsImages: config.supportsImages ?? true, supportsTools: config.supportsTools ?? true,
                                            contextCharacters: config.contextCharacters ?? 24_000, maxTokensField: "max_tokens",
                                            transport: transport)
        }
    }
}
