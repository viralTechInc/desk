import CryptoKit
import Foundation
import Network

/// Google sign-in for an installed app: the system browser shows Google's consent screen and
/// comes back to a one-shot listener on 127.0.0.1 (the only redirect a "Desktop app" client
/// allows), with PKCE so the code is useless to anyone else. No embedded web view, no
/// password ever passes through Desk.
enum GoogleOAuth {
    static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    static let revokeEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    struct SignIn: Hashable, Sendable {
        var email: String
        var tokens: OAuthTokens
    }

    /// Runs the whole flow. `openURL` shows the consent page (the app passes NSWorkspace).
    static func signIn(credentials: OAuthClientCredentials, scopes: [String], loginHint: String? = nil,
                       timeout: Duration = .seconds(300), session: URLSession = .shared,
                       openURL: @Sendable @escaping (URL) -> Void) async throws -> SignIn {
        guard credentials.isUsable else { throw GmailError.notConfigured }
        let verifier = PKCE.verifier()
        let state = PKCE.randomToken(bytes: 16)
        let server = LoopbackRedirectServer()
        let port = try await server.start()
        defer { server.stop() }
        let redirectURI = "http://127.0.0.1:\(port)"

        var items = [
            URLQueryItem(name: "client_id", value: credentials.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: (GmailScope.identity + scopes).joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            // Always ask, so Google hands back a refresh token even for a re-connected account.
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        if let loginHint, !loginHint.isEmpty { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = items
        openURL(components.url!)

        let query = try await server.waitForRedirect(timeout: timeout)
        if let code = query.first(where: { $0.name == "error" })?.value {
            throw OAuthError.from(googleCode: code, description: query.first { $0.name == "error_description" }?.value)
        }
        guard query.first(where: { $0.name == "state" })?.value == state else { throw OAuthError.stateMismatch }
        guard let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty else { throw OAuthError.accessDenied }

        var form = [
            "client_id": credentials.clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
        ]
        if let secret = credentials.clientSecret, !secret.isEmpty { form["client_secret"] = secret }
        let response = try await TokenRequest.post(form, session: session)
        guard let refresh = response.refresh_token, !refresh.isEmpty else { throw OAuthError.noRefreshToken }
        guard let idToken = response.id_token, let email = JWT.email(from: idToken) else { throw OAuthError.noEmail }
        let tokens = OAuthTokens(accessToken: response.access_token,
                                 refreshToken: refresh,
                                 expiresAt: Date().addingTimeInterval(TimeInterval(response.expires_in ?? 3600)),
                                 scopes: Set((response.scope ?? scopes.joined(separator: " ")).split(separator: " ").map(String.init)))
        return SignIn(email: email.lowercased(), tokens: tokens)
    }

    /// Trades a refresh token for a new access token. `invalid_grant` means the user revoked
    /// Desk (or the Testing-mode consent expired) and surfaces as `GmailError.unauthorized`.
    static func refresh(_ tokens: OAuthTokens, credentials: OAuthClientCredentials, session: URLSession = .shared,
                        now: Date = Date()) async throws -> OAuthTokens {
        guard credentials.isUsable else { throw GmailError.notConfigured }
        var form = [
            "client_id": credentials.clientID,
            "refresh_token": tokens.refreshToken,
            "grant_type": "refresh_token",
        ]
        if let secret = credentials.clientSecret, !secret.isEmpty { form["client_secret"] = secret }
        do {
            let response = try await TokenRequest.post(form, session: session)
            var fresh = tokens
            fresh.accessToken = response.access_token
            fresh.expiresAt = now.addingTimeInterval(TimeInterval(response.expires_in ?? 3600))
            if let scope = response.scope { fresh.scopes = Set(scope.split(separator: " ").map(String.init)) }
            return fresh
        } catch OAuthError.tokenExchange(let message) where message.contains("invalid_grant") {
            throw GmailError.unauthorized
        }
    }

    /// Tells Google to forget the grant (best effort; the Keychain item is removed regardless).
    static func revoke(_ tokens: OAuthTokens, session: URLSession = .shared) async {
        var request = URLRequest(url: revokeEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("token=\(tokens.refreshToken)".utf8)
        _ = try? await session.data(for: request)
    }

    // MARK: Token endpoint

    private struct TokenResponse: Decodable {
        var access_token: String
        var expires_in: Int?
        var refresh_token: String?
        var scope: String?
        var id_token: String?
    }

    private struct TokenErrorResponse: Decodable {
        var error: String
        var error_description: String?
    }

    private enum TokenRequest {
        static func post(_ form: [String: String], session: URLSession) async throws -> TokenResponse {
            var request = URLRequest(url: tokenEndpoint)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(formEncode(form).utf8)
            let (data, response): (Data, URLResponse)
            do { (data, response) = try await session.data(for: request) } catch { throw GmailError.network(error.localizedDescription) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                if let err = try? JSONDecoder().decode(TokenErrorResponse.self, from: data) {
                    if err.error == "invalid_client" { throw OAuthError.invalidClient }
                    throw OAuthError.tokenExchange("\(err.error)\(err.error_description.map { " — \($0)" } ?? "")")
                }
                throw OAuthError.tokenExchange("HTTP \(status)")
            }
            do { return try JSONDecoder().decode(TokenResponse.self, from: data) } catch {
                throw GmailError.decoding(error.localizedDescription)
            }
        }

        static func formEncode(_ form: [String: String]) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            return form.keys.sorted().map { key in
                "\(key)=\(form[key]!.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
            }.joined(separator: "&")
        }
    }
}

/// Proof Key for Code Exchange (RFC 7636).
enum PKCE {
    static func verifier() -> String { randomToken(bytes: 48) }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded()
    }

    static func randomToken(bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URLEncoded()
    }
}

/// Reads the `email` claim out of Google's ID token. The token arrived over TLS straight from
/// Google's token endpoint, so its signature isn't re-checked here.
enum JWT {
    static func email(from idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2, let data = Data(base64URLEncoded: String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["email"] as? String
    }
}

extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded string: String) {
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        self.init(base64Encoded: s)
    }
}

/// Accepts exactly one browser redirect on an ephemeral loopback port, answers it with a small
/// "you can close this tab" page and shuts down.
final class LoopbackRedirectServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ca.viraltech.desk.oauth-loopback")
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var ready: CheckedContinuation<UInt16, any Error>?
    private var redirect: CheckedContinuation<[URLQueryItem], any Error>?
    private var result: Result<[URLQueryItem], any Error>?

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = true
        let listener: NWListener
        do { listener = try NWListener(using: params) } catch { throw OAuthError.listenerFailed(error.localizedDescription) }
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                self.ready = continuation
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue { self.ready?.resume(returning: port) } else {
                            self.ready?.resume(throwing: OAuthError.listenerFailed("no port assigned"))
                        }
                        self.ready = nil
                    case .failed(let error):
                        self.ready?.resume(throwing: OAuthError.listenerFailed(error.localizedDescription))
                        self.ready = nil
                        self.finish(.failure(OAuthError.listenerFailed(error.localizedDescription)))
                    case .cancelled:
                        self.ready?.resume(throwing: OAuthError.cancelled)
                        self.ready = nil
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                listener.start(queue: self.queue)
            }
        }
    }

    /// Resolves with the redirect's query items (`code`/`state`, or `error`).
    func waitForRedirect(timeout: Duration) async throws -> [URLQueryItem] {
        try await withThrowingTaskGroup(of: [URLQueryItem].self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[URLQueryItem], any Error>) in
                    self.queue.async {
                        if let result = self.result { continuation.resume(with: result) } else { self.redirect = continuation }
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw OAuthError.timedOut
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for c in self.connections { c.cancel() }
            self.connections.removeAll()
        }
    }

    // Runs on `queue`.
    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, _, error in
            guard let self else { return }
            guard error == nil, let data, let request = String(data: data, encoding: .utf8) else { connection.cancel(); return }
            self.handle(request, on: connection)
        }
    }

    private func handle(_ request: String, on connection: NWConnection) {
        // "GET /?code=…&state=… HTTP/1.1"
        guard let line = request.split(separator: "\r\n", maxSplits: 1).first,
              let target = line.split(separator: " ").dropFirst().first,
              let components = URLComponents(string: "http://127.0.0.1\(target)") else {
            respond(on: connection, status: "400 Bad Request", html: "<p>Bad request</p>"); return
        }
        let items = components.queryItems ?? []
        let isRedirect = items.contains { $0.name == "code" || $0.name == "error" }
        guard isRedirect else {
            // Browsers also ask for /favicon.ico; that is not the redirect.
            respond(on: connection, status: "404 Not Found", html: ""); return
        }
        let failed = items.contains { $0.name == "error" }
        respond(on: connection, status: "200 OK", html: Self.page(success: !failed))
        finish(.success(items))
    }

    private func finish(_ result: Result<[URLQueryItem], any Error>) {
        guard self.result == nil else { return }
        self.result = result
        redirect?.resume(with: result)
        redirect = nil
    }

    private func respond(on connection: NWConnection, status: String, html: String) {
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func page(success: Bool) -> String {
        let title = success ? "Desk is connected" : "Sign-in didn't finish"
        let text = success ? "You can close this tab and go back to Desk." : "Go back to Desk to see what happened and try again."
        return """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title>
        <style>body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:#FAF8F4;color:#242424;font:16px -apple-system,system-ui,sans-serif}
        main{background:#fff;border:1px solid #E8E4DD;border-radius:8px;padding:32px 40px;max-width:420px;text-align:center}
        h1{font:400 26px Georgia,serif;margin:0 0 10px}p{margin:0;color:#737373}em{font-style:italic;font-family:Georgia,serif;color:#242424}</style></head>
        <body><main><h1>\(title)</h1><p>\(text)</p><p style="margin-top:22px"><em>desk.</em></p></main></body></html>
        """
    }
}
