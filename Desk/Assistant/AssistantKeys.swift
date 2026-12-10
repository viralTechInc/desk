import Foundation
import Security

/// API keys for the assistant's providers, in the Keychain (Mac and iPhone alike), one item
/// per saved provider. Never in UserDefaults, a backup or the sync folder.
enum AssistantKeys {
    static let service = "ca.viraltech.desk.assistant"

    private static let isOff = ProcessInfo.processInfo.environment["DESK_NO_KEYCHAIN"] == "1"

    static func read(_ account: String) -> String? {
        guard !isOff else { return nil }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stores the key, replacing any earlier one; a blank key removes it.
    static func write(_ value: String, account: String) {
        guard !isOff else { return }
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(base as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var insert = base
        insert[kSecValueData] = Data(trimmed.utf8)
        insert[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insert as CFDictionary, nil)
    }
}
