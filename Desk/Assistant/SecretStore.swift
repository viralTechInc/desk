import Foundation
import Security

/// API keys in the Keychain, kept across app updates.
///
/// On the Mac it uses the data protection keychain (the iPhone-style one). Its items belong
/// to the app's identifier and team, not to one exact signature, so they survive a new
/// TestFlight build. Older versions wrote to the legacy login keychain, where a re-signed
/// build can lose access and the key looks gone, so a key still found there is copied over
/// on first read. Builds without the entitlement the data protection keychain needs
/// (ad-hoc and command-line builds) fall back to the login keychain.
struct SecretStore: Sendable {
    let service: String

    /// `DESK_NO_KEYCHAIN=1`: throwaway copies for screenshots and scripts leave the keychain alone.
    static let isOff = ProcessInfo.processInfo.environment["DESK_NO_KEYCHAIN"] == "1"

    private func base(_ account: String, modern: Bool) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        if modern { q[kSecUseDataProtectionKeychain] = true }
        return q
    }

    private func copy(_ account: String, modern: Bool) -> (status: OSStatus, value: String?) {
        var q = base(account, modern: modern)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return (status, nil) }
        return (status, String(data: data, encoding: .utf8))
    }

    @discardableResult
    private func add(_ value: String, account: String, modern: Bool) -> OSStatus {
        SecItemDelete(base(account, modern: modern) as CFDictionary)
        var q = base(account, modern: modern)
        q[kSecValueData] = Data(value.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(q as CFDictionary, nil)
    }

    func read(_ account: String) -> String? {
        guard !Self.isOff else { return nil }
        let modern = copy(account, modern: true)
        if let value = modern.value { return value }
        #if os(macOS)
        // Not there yet: a key saved by an older version sits in the login keychain.
        if let legacy = copy(account, modern: false).value {
            if modern.status != errSecMissingEntitlement { add(legacy, account: account, modern: true) }
            return legacy
        }
        #endif
        return nil
    }

    /// Stores the value, replacing any earlier one; a blank value removes it. True when saved.
    @discardableResult
    func write(_ value: String, account: String) -> Bool {
        guard !Self.isOff else { return false }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return delete(account) }
        let status = add(trimmed, account: account, modern: true)
        #if os(macOS)
        // An old copy left in the login keychain would come back if this one were removed.
        SecItemDelete(base(account, modern: false) as CFDictionary)
        if status == errSecMissingEntitlement {
            return add(trimmed, account: account, modern: false) == errSecSuccess
        }
        #endif
        return status == errSecSuccess
    }

    @discardableResult
    func delete(_ account: String) -> Bool {
        guard !Self.isOff else { return false }
        var ok = true
        for modern in [true, false] {
            #if !os(macOS)
            if !modern { continue }
            #endif
            let status = SecItemDelete(base(account, modern: modern) as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound && status != errSecMissingEntitlement { ok = false }
        }
        return ok
    }
}
