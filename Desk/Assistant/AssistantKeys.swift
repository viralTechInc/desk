import Foundation

/// API keys for the assistant's providers, in the Keychain (Mac and iPhone alike), one item
/// per saved provider. Never in UserDefaults, a backup or the sync folder.
enum AssistantKeys {
    static let service = "ca.viraltech.desk.assistant"
    private static let store = SecretStore(service: service)

    static func read(_ account: String) -> String? { store.read(account) }

    /// Stores the key, replacing any earlier one; a blank key removes it.
    static func write(_ value: String, account: String) { store.write(value, account: account) }
}
