import Foundation

/// The app's own secrets in the Keychain. Used for the Claude API key, which must never sit
/// in UserDefaults or a backup. See `SecretStore` for why keys survive app updates.
enum Keychain {
    static let service = "ca.viraltech.desk"
    private static let store = SecretStore(service: service)

    static func read(_ account: String) -> String? { store.read(account) }

    /// Stores `value`, replacing any existing item; an empty value deletes it.
    @discardableResult
    static func write(_ value: String, account: String) -> Bool { store.write(value, account: account) }

    @discardableResult
    static func delete(_ account: String) -> Bool { store.delete(account) }
}
