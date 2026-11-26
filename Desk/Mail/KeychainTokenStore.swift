import Foundation
import Security

/// Tokens in the login Keychain, one generic-password item per account under Desk's own
/// service name. Uses the data-protection keychain (access tied to the app's identity, no
/// ACL prompts after rebuilds) and falls back to the classic keychain for builds without an
/// application identifier (the unsandboxed screenshot build).
final class KeychainTokenStore: TokenStore {
    static let service = "ca.viraltech.desk.mail"

    func tokens(for account: String) throws -> OAuthTokens? {
        guard let data = try read(account: account) else { return nil }
        return try decoder.decode(OAuthTokens.self, from: data)
    }

    func save(_ tokens: OAuthTokens, for account: String) throws {
        try write(try encoder.encode(tokens), account: account)
    }

    func deleteTokens(for account: String) throws {
        try delete(account: account)
    }

    func secret(named name: String) throws -> String? {
        guard let data = try read(account: "secret:\(name)") else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func saveSecret(_ value: String?, named name: String) throws {
        let account = "secret:\(name)"
        if let value, !value.isEmpty {
            try write(Data(value.utf8), account: account)
        } else {
            try delete(account: account)
        }
    }

    // MARK: SecItem plumbing

    private var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
    private var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    private func baseQuery(account: String, dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
        ]
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        return q
    }

    private func read(account: String) throws -> Data? {
        try withFallback { dp in
            var q = baseQuery(account: account, dataProtection: dp)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            switch status {
            case errSecSuccess: return .success(item as? Data)
            case errSecItemNotFound: return .success(nil)
            default: return .failure(status)
            }
        }
    }

    private func write(_ data: Data, account: String) throws {
        try withFallback { dp in
            var add = baseQuery(account: account, dataProtection: dp)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            add[kSecAttrLabel as String] = "Desk mail: \(account)"
            let status = SecItemAdd(add as CFDictionary, nil)
            switch status {
            case errSecSuccess: return .success(())
            case errSecDuplicateItem:
                let update = SecItemUpdate(baseQuery(account: account, dataProtection: dp) as CFDictionary,
                                           [kSecValueData as String: data] as CFDictionary)
                return update == errSecSuccess ? .success(()) : .failure(update)
            default: return .failure(status)
            }
        }
    }

    private func delete(account: String) throws {
        try withFallback { dp in
            let status = SecItemDelete(baseQuery(account: account, dataProtection: dp) as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound ? .success(()) : .failure(status)
        }
    }

    /// Runs `body` against the data-protection keychain; on "missing entitlement" (a build
    /// without an application identifier) runs it again against the classic keychain.
    private func withFallback<T>(_ body: (Bool) -> Result<T, OSStatus>) throws -> T {
        switch body(true) {
        case .success(let v): return v
        case .failure(let status) where status == errSecMissingEntitlement:
            switch body(false) {
            case .success(let v): return v
            case .failure(let s): throw MailKeychainError(status: s)
            }
        case .failure(let status): throw MailKeychainError(status: status)
        }
    }
}

struct MailKeychainError: Error, LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return "Keychain: \(text)"
    }
}

extension OSStatus: @retroactive Error {}

/// Tokens kept in memory: unit tests and the scripted fake-mail runs.
final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: OAuthTokens] = [:]
    private var secrets: [String: String] = [:]

    init() {}

    func tokens(for account: String) throws -> OAuthTokens? { lock.withLock { tokens[account] } }
    func save(_ t: OAuthTokens, for account: String) throws { lock.withLock { tokens[account] = t } }
    func deleteTokens(for account: String) throws { _ = lock.withLock { tokens.removeValue(forKey: account) } }
    func secret(named name: String) throws -> String? { lock.withLock { secrets[name] } }
    func saveSecret(_ value: String?, named name: String) throws { lock.withLock { secrets[name] = value } }
}
