import Foundation

// Value types shared by the Gmail client, the local cache, the store and the views. Everything
// here is plain data: the Gmail API's JSON lands in `Gmail*` resources, which are turned into
// `MailMessage` / `MailBody` for the rest of the app.

/// A Gmail account the user connected. The address is its identity: the cache keys rows by it
/// and the Keychain holds its tokens under it.
struct MailAccount: Codable, Hashable, Identifiable, Sendable {
    var email: String
    /// True when `gmail.modify` was granted (Desk may mark messages read and add labels);
    /// false for read-only accounts.
    var canModify: Bool
    var addedAt: Date
    /// Picks the account's chip colour in the inbox list (stable per account).
    var colorIndex: Int

    var id: String { email.lowercased() }

    enum CodingKeys: String, CodingKey { case email, canModify, addedAt, colorIndex }
}

/// One mailbox (From, To…) as Gmail wrote it: optional display name plus the address.
struct MailAddress: Codable, Hashable, Sendable {
    var name: String?
    var address: String

    /// The name when there is one, else the address.
    var display: String {
        if let name, !name.isEmpty { return name }
        return address
    }

    /// Parses `"Jane Doe" <jane@example.com>`, `Jane Doe <jane@example.com>`, `<jane@example.com>`
    /// or a bare address. Encoded words (RFC 2047) in the name are decoded.
    static func parse(_ header: String) -> MailAddress {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = trimmed.lastIndex(of: "<"), let close = trimmed[open...].firstIndex(of: ">") else {
            return MailAddress(name: nil, address: trimmed)
        }
        let address = String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
        var name = String(trimmed[..<open]).trimmingCharacters(in: .whitespaces)
        if name.count >= 2, name.first == "\"", name.last == "\"" {
            name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
        }
        name = MIMEParser.decodeEncodedWords(name).trimmingCharacters(in: .whitespaces)
        return MailAddress(name: name.isEmpty ? nil : name, address: address)
    }

    /// Splits a comma-separated list, respecting quotes and angle brackets.
    static func parseList(_ header: String) -> [MailAddress] {
        var items: [String] = []
        var current = ""
        var inQuotes = false
        var depth = 0
        for ch in header {
            switch ch {
            case "\"": inQuotes.toggle(); current.append(ch)
            case "<" where !inQuotes: depth += 1; current.append(ch)
            case ">" where !inQuotes: depth = max(0, depth - 1); current.append(ch)
            case "," where !inQuotes && depth == 0:
                items.append(current); current = ""
            default: current.append(ch)
            }
        }
        items.append(current)
        return items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map(parse)
    }
}

/// Identifies one message across accounts (Gmail message IDs are only unique per mailbox).
struct MessageKey: Codable, Hashable, Sendable {
    var account: String
    var id: String
}

/// A message as the inbox list shows it: headers and snippet, no body.
struct MailMessage: Hashable, Identifiable, Sendable {
    var key: MessageKey
    var threadID: String
    var from: MailAddress
    /// The To header as written (names and addresses), for the reader's byline.
    var to: String
    var subject: String
    var snippet: String
    /// Gmail's `internalDate` (when the message reached the mailbox).
    var date: Date
    var labels: Set<String>

    var id: String { "\(key.account)/\(key.id)" }
    var account: String { key.account }
    var isUnread: Bool { labels.contains(GmailLabelID.unread) }
    var inInbox: Bool { labels.contains(GmailLabelID.inbox) }
    /// What the unread list shows: unread, in the inbox, and not junk.
    var belongsInInbox: Bool { isUnread && inInbox && !labels.contains(GmailLabelID.spam) && !labels.contains(GmailLabelID.trash) }
    var displaySubject: String {
        let s = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "(No subject)" : s
    }
}

/// The readable part of a message, fetched when it is opened and kept in the cache.
struct MailBody: Codable, Hashable, Sendable {
    var text: String?
    var html: String?
    var attachments: [MailAttachment] = []

    var isEmpty: Bool { (text ?? "").isEmpty && (html ?? "").isEmpty }
}

struct MailAttachment: Codable, Hashable, Sendable {
    var filename: String
    var mimeType: String
    var size: Int
}

/// A message filed into a project.
struct MailFiling: Hashable, Identifiable, Sendable {
    var key: MessageKey
    var projectID: UUID
    var filedAt: Date

    var id: String { "\(key.account)/\(key.id)/\(projectID.uuidString)" }
}

/// Per-account sync state for Settings and the inbox heading.
struct MailAccountStatus: Hashable, Sendable {
    var isSyncing = false
    var lastSync: Date?
    var error: String?
    var unreadCount = 0
}

enum GmailLabelID {
    static let unread = "UNREAD"
    static let inbox = "INBOX"
    static let spam = "SPAM"
    static let trash = "TRASH"
}

enum GmailScope {
    static let readOnly = "https://www.googleapis.com/auth/gmail.readonly"
    static let modify = "https://www.googleapis.com/auth/gmail.modify"
    /// Lets the sign-in return the address without a second request (`id_token`).
    static let identity = ["openid", "email"]
}

/// The OAuth client the owner created in Google Cloud ("Desktop app"). Pasted into Settings,
/// never shipped in the repo. Desktop secrets are not confidential by Google's own definition;
/// Desk still keeps the secret in the Keychain.
struct OAuthClientCredentials: Hashable, Sendable {
    var clientID: String
    var clientSecret: String?

    var isUsable: Bool { !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Tokens for one account, stored in the Keychain as JSON.
struct OAuthTokens: Codable, Hashable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var scopes: Set<String>

    var grantsModify: Bool { scopes.contains(GmailScope.modify) }
    func isExpired(at now: Date, leeway: TimeInterval = 60) -> Bool { expiresAt.timeIntervalSince(now) < leeway }
}

/// Where tokens (and the client secret) live. The app uses the Keychain; tests and scripted
/// runs use memory.
protocol TokenStore: Sendable {
    func tokens(for account: String) throws -> OAuthTokens?
    func save(_ tokens: OAuthTokens, for account: String) throws
    func deleteTokens(for account: String) throws
    func secret(named name: String) throws -> String?
    func saveSecret(_ value: String?, named name: String) throws
}

/// Errors from the Gmail API client and the sync.
enum GmailError: Error, LocalizedError, Hashable, Sendable {
    /// No OAuth client ID in Settings.
    case notConfigured
    /// Nothing in the Keychain for this account: it has to be connected again.
    case noTokens
    /// The refresh token was revoked or expired (`invalid_grant`): connect the account again.
    case unauthorized
    /// A message that no longer exists.
    case notFound
    /// `history.list` no longer has the start point; a full sync is needed.
    case historyExpired
    /// The account was connected read-only but a change was attempted.
    case insufficientScope
    case rateLimited
    case http(status: Int, message: String)
    case network(String)
    case decoding(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Add your Google OAuth client ID under Settings → Accounts first."
        case .noTokens: "This account's sign-in is missing. Connect it again."
        case .unauthorized: "Google no longer accepts this account's sign-in. Connect it again."
        case .notFound: "That message is no longer in the mailbox."
        case .historyExpired: "Gmail's change log ran out; reloading everything."
        case .insufficientScope: "This account was connected read-only. Reconnect it to let Desk mark messages read and add labels."
        case .rateLimited: "Gmail asked Desk to slow down. It will try again shortly."
        case .http(let status, let message): "Gmail answered \(status): \(message)"
        case .network(let message): "Couldn't reach Gmail: \(message)"
        case .decoding(let message): "Gmail's answer couldn't be read: \(message)"
        case .cancelled: "Cancelled."
        }
    }
}

/// Errors from the Google sign-in. The Workspace cases carry the guidance Settings shows.
enum OAuthError: Error, LocalizedError, Hashable, Sendable {
    /// `admin_policy_enforced`: the Google Workspace admin has to trust this OAuth client.
    case adminPolicy
    /// The user declined, or Google blocked an unlisted test user / unverified app.
    case accessDenied
    /// `org_internal`: the Cloud project's consent screen only admits its own organisation.
    case orgInternal
    case invalidClient
    case redirectMismatch
    case stateMismatch
    case noRefreshToken
    case noEmail
    case timedOut
    case listenerFailed(String)
    case tokenExchange(String)
    case google(code: String, description: String?)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .adminPolicy:
            "Your Google Workspace admin has to allow Desk first. In the Admin console open Security → Access and data control → API controls → Manage third-party app access, add this client ID and mark it Trusted. Then connect again."
        case .accessDenied:
            "Google blocked the sign-in (“has not completed the Google verification process”). While the OAuth client is in Testing, only its Test users may connect: in Google Cloud Console open the OAuth consent screen → Audience → Test users, add this address, then connect again. (Cancelling the sign-in gives the same answer.)"
        case .orgInternal:
            "This OAuth client only admits accounts from its own Google Workspace organisation. Set the consent screen's user type to External, or use an account from that organisation."
        case .invalidClient:
            "Google doesn't recognise this client ID / secret. Check what you pasted under Settings → Accounts (it must be a “Desktop app” client)."
        case .redirectMismatch:
            "Google rejected the sign-in return address. The OAuth client must be of type “Desktop app”, which allows loopback redirects."
        case .stateMismatch: "The sign-in reply didn't match the request. Try again."
        case .noRefreshToken: "Google didn't return a refresh token. Try again and accept the consent screen."
        case .noEmail: "Google didn't say which account was signed in. Try again."
        case .timedOut: "The sign-in in your browser wasn't finished in time. Try again."
        case .listenerFailed(let m): "Desk couldn't open the local port the sign-in returns to: \(m)"
        case .tokenExchange(let m): "Google rejected the sign-in code: \(m)"
        case .google(let code, let description): description.map { "\(code): \($0)" } ?? "Google answered \(code)."
        case .cancelled: "Sign-in cancelled."
        }
    }

    /// The Google page where this failure is fixed, when there is one.
    var fixURL: (title: String, url: URL)? {
        switch self {
        case .accessDenied:
            ("Open Test Users", URL(string: "https://console.cloud.google.com/auth/audience")!)
        case .adminPolicy:
            ("Open Admin Console", URL(string: "https://admin.google.com/ac/owl/list?tab=configuredApps")!)
        case .invalidClient, .redirectMismatch, .orgInternal:
            ("Open Credentials", URL(string: "https://console.cloud.google.com/apis/credentials")!)
        default:
            nil
        }
    }

    /// Maps the `error` query parameter of the redirect.
    static func from(googleCode code: String, description: String?) -> OAuthError {
        switch code {
        case "admin_policy_enforced": .adminPolicy
        case "access_denied", "consent_required", "interaction_required": .accessDenied
        case "org_internal": .orgInternal
        case "invalid_client", "unauthorized_client": .invalidClient
        case "redirect_uri_mismatch": .redirectMismatch
        default: .google(code: code, description: description)
        }
    }
}
