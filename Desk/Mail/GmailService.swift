import Foundation

// The Gmail REST API as Desk uses it. `GmailService` is the seam: the app talks to
// `GmailAPIClient`; tests and scripted screenshots talk to `FakeGmailService`.

protocol GmailService: Sendable {
    func profile(account: String) async throws -> GmailProfile
    func listMessageIDs(account: String, query: String, pageToken: String?) async throws -> GmailIDPage
    func message(account: String, id: String, format: GmailMessageFormat) async throws -> GmailMessageResource
    func history(account: String, since historyID: String, pageToken: String?) async throws -> GmailHistoryPage
    func modify(account: String, id: String, add: [String], remove: [String]) async throws -> GmailMessageResource
    func labels(account: String) async throws -> [GmailLabel]
    func createLabel(account: String, name: String) async throws -> GmailLabel
}

enum GmailMessageFormat: String, Sendable {
    /// Headers, labels, snippet, dates — what the list needs.
    case metadata
    /// The whole MIME tree with bodies — fetched when a message is opened.
    case full
}

// MARK: - Resources (JSON shapes)

struct GmailProfile: Codable, Hashable, Sendable {
    var emailAddress: String
    var messagesTotal: Int?
    var threadsTotal: Int?
    var historyId: String
}

struct GmailMessageRef: Codable, Hashable, Sendable {
    var id: String
    var threadId: String?
}

struct GmailIDPage: Codable, Hashable, Sendable {
    var messages: [GmailMessageRef]?
    var nextPageToken: String?
    var resultSizeEstimate: Int?
}

struct GmailHeader: Codable, Hashable, Sendable {
    var name: String
    var value: String
}

struct GmailBodyData: Codable, Hashable, Sendable {
    var attachmentId: String?
    var size: Int?
    /// base64url of the part's bytes (absent for attachments, fetched separately).
    var data: String?
}

struct GmailPart: Codable, Hashable, Sendable {
    var partId: String?
    var mimeType: String?
    var filename: String?
    var headers: [GmailHeader]?
    var body: GmailBodyData?
    var parts: [GmailPart]?
}

struct GmailMessageResource: Codable, Hashable, Sendable {
    var id: String
    var threadId: String
    var labelIds: [String]?
    var snippet: String?
    var historyId: String?
    /// Milliseconds since the epoch, as a string.
    var internalDate: String?
    var payload: GmailPart?
    var sizeEstimate: Int?
}

struct GmailHistoryMessage: Codable, Hashable, Sendable {
    var message: GmailMessageResource
}

struct GmailHistoryLabelChange: Codable, Hashable, Sendable {
    var message: GmailMessageResource
    var labelIds: [String]?
}

struct GmailHistoryRecord: Codable, Hashable, Sendable {
    var id: String
    var messages: [GmailMessageRef]?
    var messagesAdded: [GmailHistoryMessage]?
    var messagesDeleted: [GmailHistoryMessage]?
    var labelsAdded: [GmailHistoryLabelChange]?
    var labelsRemoved: [GmailHistoryLabelChange]?

    /// Messages that were removed outright (no point fetching them).
    var deletedIDs: [String] { (messagesDeleted ?? []).map(\.message.id) }
    /// Every message this record touches in a way that may change its place in the list.
    var touchedIDs: [String] {
        (messagesAdded ?? []).map(\.message.id) + (labelsAdded ?? []).map(\.message.id) + (labelsRemoved ?? []).map(\.message.id)
    }
}

struct GmailHistoryPage: Codable, Hashable, Sendable {
    var history: [GmailHistoryRecord]?
    var nextPageToken: String?
    var historyId: String?
}

struct GmailLabel: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var type: String?
}

private struct GmailLabelList: Decodable {
    var labels: [GmailLabel]?
}

private struct GmailErrorEnvelope: Decodable {
    struct Inner: Decodable {
        struct Item: Decodable { var reason: String?; var message: String? }
        var code: Int?
        var message: String?
        var status: String?
        var errors: [Item]?
    }
    var error: Inner
}

// MARK: - Resource → app types

extension MailMessage {
    /// The list form of a message. Needs the metadata (or full) format: history entries only
    /// carry IDs and labels and are refetched instead.
    init?(resource r: GmailMessageResource, account: String) {
        guard let ms = r.internalDate.flatMap(Int64.init) else { return nil }
        let headers = r.payload?.headers ?? []
        func header(_ name: String) -> String? {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        self.init(key: MessageKey(account: account, id: r.id),
                  threadID: r.threadId,
                  from: MailAddress.parse(header("From") ?? ""),
                  to: MIMEParser.decodeEncodedWords(header("To") ?? ""),
                  subject: MIMEParser.decodeEncodedWords(header("Subject") ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                  snippet: MIMEParser.decodeEntities(r.snippet ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " "),
                  date: Date(timeIntervalSince1970: TimeInterval(ms) / 1000),
                  labels: Set(r.labelIds ?? []))
    }
}

// MARK: - Live client

/// Talks to `gmail.googleapis.com` with the account's bearer token, refreshing it when it
/// expires (once per account at a time), retrying once on 401 and backing off on rate limits.
actor GmailAPIClient: GmailService {
    static let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!
    /// Headers asked for with `format=metadata`.
    static let metadataHeaders = ["From", "To", "Subject", "Date"]

    private let session: URLSession
    private let tokenStore: any TokenStore
    private let credentials: @Sendable () -> OAuthClientCredentials?
    private let now: @Sendable () -> Date
    private var refreshing: [String: Task<OAuthTokens, any Error>] = [:]

    init(session: URLSession = .shared, tokenStore: any TokenStore,
         credentials: @escaping @Sendable () -> OAuthClientCredentials?,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.tokenStore = tokenStore
        self.credentials = credentials
        self.now = now
    }

    func profile(account: String) async throws -> GmailProfile {
        try await request(account, path: "profile")
    }

    func listMessageIDs(account: String, query: String, pageToken: String?) async throws -> GmailIDPage {
        var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "maxResults", value: "100")]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        return try await request(account, path: "messages", query: items)
    }

    func message(account: String, id: String, format: GmailMessageFormat) async throws -> GmailMessageResource {
        var items = [URLQueryItem(name: "format", value: format.rawValue)]
        if format == .metadata {
            items += Self.metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
        }
        return try await request(account, path: "messages/\(id)", query: items)
    }

    func history(account: String, since historyID: String, pageToken: String?) async throws -> GmailHistoryPage {
        var items = [URLQueryItem(name: "startHistoryId", value: historyID), URLQueryItem(name: "maxResults", value: "500")]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        do {
            return try await request(account, path: "history", query: items)
        } catch GmailError.notFound {
            throw GmailError.historyExpired
        }
    }

    private struct ModifyBody: Encodable { var addLabelIds: [String]; var removeLabelIds: [String] }
    private struct NewLabelBody: Encodable { var name: String; var labelListVisibility = "labelShow"; var messageListVisibility = "show" }

    func modify(account: String, id: String, add: [String], remove: [String]) async throws -> GmailMessageResource {
        try await request(account, method: "POST", path: "messages/\(id)/modify",
                          body: try JSONEncoder().encode(ModifyBody(addLabelIds: add, removeLabelIds: remove)))
    }

    func labels(account: String) async throws -> [GmailLabel] {
        let list: GmailLabelList = try await request(account, path: "labels")
        return list.labels ?? []
    }

    func createLabel(account: String, name: String) async throws -> GmailLabel {
        try await request(account, method: "POST", path: "labels", body: try JSONEncoder().encode(NewLabelBody(name: name)))
    }

    // MARK: Plumbing

    private func request<T: Decodable>(_ account: String, method: String = "GET", path: String,
                                       query: [URLQueryItem] = [], body: Data? = nil, attempt: Int = 0) async throws -> T {
        let token = try await accessToken(for: account, forceRefresh: false)
        var components = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw GmailError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw GmailError.cancelled
        } catch {
            throw GmailError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            if T.self == EmptyResponse.self, let empty = EmptyResponse() as? T { return empty }
            do { return try JSONDecoder().decode(T.self, from: data) } catch { throw GmailError.decoding(error.localizedDescription) }
        case 401:
            guard attempt == 0 else { throw GmailError.unauthorized }
            _ = try await accessToken(for: account, forceRefresh: true)
            return try await self.request(account, method: method, path: path, query: query, body: body, attempt: 1)
        case 404:
            throw GmailError.notFound
        case 403, 429:
            let envelope = try? JSONDecoder().decode(GmailErrorEnvelope.self, from: data)
            let reason = envelope?.error.errors?.first?.reason ?? ""
            let message = envelope?.error.message ?? ""
            if reason == "insufficientPermissions" || message.localizedCaseInsensitiveContains("insufficient permission") {
                throw GmailError.insufficientScope
            }
            if status == 429 || reason.localizedCaseInsensitiveContains("rateLimit") || reason == "quotaExceeded" {
                guard attempt < 3 else { throw GmailError.rateLimited }
                try await Task.sleep(for: .seconds(Double(1 << attempt)))
                return try await self.request(account, method: method, path: path, query: query, body: body, attempt: attempt + 1)
            }
            throw GmailError.http(status: status, message: message.isEmpty ? "forbidden" : message)
        case 500..<600 where attempt < 2:
            try await Task.sleep(for: .seconds(Double(1 << attempt)))
            return try await self.request(account, method: method, path: path, query: query, body: body, attempt: attempt + 1)
        default:
            let envelope = try? JSONDecoder().decode(GmailErrorEnvelope.self, from: data)
            throw GmailError.http(status: status, message: envelope?.error.message ?? String(decoding: data.prefix(200), as: UTF8.self))
        }
    }

    private struct EmptyResponse: Decodable {}

    /// The account's access token, refreshed when expired. Concurrent callers share one refresh.
    private func accessToken(for account: String, forceRefresh: Bool) async throws -> String {
        guard let tokens = try tokenStore.tokens(for: account) else { throw GmailError.noTokens }
        if !forceRefresh, !tokens.isExpired(at: now()) { return tokens.accessToken }
        if let inFlight = refreshing[account] { return try await inFlight.value.accessToken }
        guard let credentials = credentials(), credentials.isUsable else { throw GmailError.notConfigured }
        let task = Task { [tokenStore, session, now] in
            let fresh = try await GoogleOAuth.refresh(tokens, credentials: credentials, session: session, now: now())
            try tokenStore.save(fresh, for: account)
            return fresh
        }
        refreshing[account] = task
        defer { refreshing[account] = nil }
        return try await task.value.accessToken
    }
}
