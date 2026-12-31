import Foundation
import CryptoKit
import Network
import AppKit
import os

enum GoogleAuthError: LocalizedError {
    case missingClientID
    case listenerFailed(String)
    case cancelled
    case missingCode
    case tokenExchangeFailed(String)
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Enter your Google OAuth Client ID first."
        case .listenerFailed(let msg):
            return "Could not start local sign-in callback: \(msg)"
        case .cancelled:
            return "Sign-in was cancelled or timed out."
        case .missingCode:
            return "Google didn't return an authorization code."
        case .tokenExchangeFailed(let msg):
            return "Google sign-in failed: \(msg)"
        case .notSignedIn:
            return "Sign in to Google Drive first."
        }
    }
}

/// Zero-dependency Google OAuth 2.0 + PKCE (RFC 8252 loopback) manager.
/// Stores all credentials and tokens exclusively in macOS Keychain.
@MainActor
final class GoogleDriveAuth: ObservableObject {
    @Published private(set) var isSignedIn = false
    @Published private(set) var accountEmail: String?
    @Published private(set) var isSigningIn = false

    private enum Keys {
        static let clientID = "oauth_client_id"
        static let clientSecret = "oauth_client_secret"
        static let accessToken = "access_token"
        static let refreshToken = "refresh_token"
        static let expiresAt = "expires_at"
        static let email = "account_email"
    }

    private let scope = "https://www.googleapis.com/auth/drive"
    private var activeListener: NWListener?

    init() {
        accountEmail = KeychainStore.load(account: Keys.email)
        isSignedIn = KeychainStore.load(account: Keys.refreshToken) != nil
            || KeychainStore.load(account: Keys.accessToken) != nil
    }

    var savedClientID: String {
        KeychainStore.load(account: Keys.clientID) ?? ""
    }

    var savedClientSecret: String {
        KeychainStore.load(account: Keys.clientSecret) ?? ""
    }

    func saveClientCredentials(clientID: String, clientSecret: String) {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedID.isEmpty {
            KeychainStore.delete(account: Keys.clientID)
        } else {
            KeychainStore.save(trimmedID, account: Keys.clientID)
        }
        if trimmedSecret.isEmpty {
            KeychainStore.delete(account: Keys.clientSecret)
        } else {
            KeychainStore.save(trimmedSecret, account: Keys.clientSecret)
        }
    }

    func signIn(clientID: String, clientSecret: String) async throws {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { throw GoogleAuthError.missingClientID }

        saveClientCredentials(clientID: trimmedID, clientSecret: trimmedSecret)
        isSigningIn = true
        defer {
            stopListener()
            isSigningIn = false
        }

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.generateCodeChallenge(from: verifier)
        let state = Self.randomURLSafeString(byteCount: 24)

        let code = try await awaitLoopbackCode(expectedState: state) { port in
            let redirectURI = "http://127.0.0.1:\(port)/callback"
            var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: trimmedID),
                URLQueryItem(name: "redirect_uri", value: redirectURI),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: self.scope),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent"),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "state", value: state)
            ]
            if let authURL = components.url {
                NSWorkspace.shared.open(authURL)
            }
        }

        try await exchangeCode(
            code.code,
            redirectURI: "http://127.0.0.1:\(code.port)/callback",
            verifier: verifier,
            clientID: trimmedID,
            clientSecret: trimmedSecret
        )

        isSignedIn = true
        if let token = try? await validAccessToken(),
           let email = await Self.fetchUserEmail(accessToken: token) {
            accountEmail = email
            KeychainStore.save(email, account: Keys.email)
        }
        OrbitLogger.shared.log(.info, category: "Cloud Sync", "Signed in to Google Drive\(accountEmail.map { " (\($0))" } ?? "")")
    }

    func signOut() {
        stopListener()
        KeychainStore.delete(account: Keys.accessToken)
        KeychainStore.delete(account: Keys.refreshToken)
        KeychainStore.delete(account: Keys.expiresAt)
        KeychainStore.delete(account: Keys.email)
        accountEmail = nil
        isSignedIn = false
        OrbitLogger.shared.log(.info, category: "Cloud Sync", "Signed out of Google Drive")
    }

    func validAccessToken() async throws -> String {
        if let token = KeychainStore.load(account: Keys.accessToken),
           let expiresStr = KeychainStore.load(account: Keys.expiresAt),
           let expiresEpoch = TimeInterval(expiresStr),
           Date().timeIntervalSince1970 < expiresEpoch - 60 {
            return token
        }

        guard let refreshToken = KeychainStore.load(account: Keys.refreshToken),
              !refreshToken.isEmpty else {
            throw GoogleAuthError.notSignedIn
        }

        let clientID = savedClientID
        guard !clientID.isEmpty else { throw GoogleAuthError.missingClientID }
        let clientSecret = savedClientSecret

        var params: [String: String] = [
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        if !clientSecret.isEmpty {
            params["client_secret"] = clientSecret
        }
        return try await requestToken(params: params)
    }

    // MARK: - Token Exchange

    private func exchangeCode(
        _ code: String,
        redirectURI: String,
        verifier: String,
        clientID: String,
        clientSecret: String
    ) async throws {
        var params: [String: String] = [
            "code": code,
            "client_id": clientID,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
            "code_verifier": verifier
        ]
        if !clientSecret.isEmpty {
            params["client_secret"] = clientSecret
        }
        _ = try await requestToken(params: params)
    }

    private func requestToken(params: [String: String]) async throws -> String {
        let url = URL(string: "https://oauth2.googleapis.com/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var comps = URLComponents()
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleAuthError.tokenExchangeFailed("No response from Google.")
        }
        guard http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            let errBody = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            let msg = (errBody?["error_description"] as? String) ?? (errBody?["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw GoogleAuthError.tokenExchangeFailed(msg)
        }

        KeychainStore.save(accessToken, account: Keys.accessToken)
        if let refreshToken = json["refresh_token"] as? String, !refreshToken.isEmpty {
            KeychainStore.save(refreshToken, account: Keys.refreshToken)
        }
        let expiresIn = (json["expires_in"] as? TimeInterval) ?? 3600
        KeychainStore.save(String(Date().timeIntervalSince1970 + expiresIn), account: Keys.expiresAt)
        return accessToken
    }

    private nonisolated static func fetchUserEmail(accessToken: String) async -> String? {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = json["user"] as? [String: Any],
              let email = user["emailAddress"] as? String else {
            return nil
        }
        return email
    }

    // MARK: - Loopback HTTP Listener (127.0.0.1 ephemeral port)

    private func awaitLoopbackCode(
        expectedState: String,
        onReady: @escaping @MainActor (UInt16) -> Void
    ) async throws -> (code: String, port: UInt16) {
        stopListener()

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        activeListener = listener

        let queue = DispatchQueue(label: "dev.nhm7.orbit.oauth.loopback")
        let portBox = OSAllocatedUnfairLock<UInt16>(initialState: 0)
        let finishedBox = OSAllocatedUnfairLock<Bool>(initialState: false)

        return try await withCheckedThrowingContinuation { continuation in
            let finish: (Result<(code: String, port: UInt16), Error>) -> Void = { result in
                let shouldFinish = finishedBox.withLock { flag -> Bool in
                    if flag { return false }
                    flag = true
                    return true
                }
                guard shouldFinish else { return }
                continuation.resume(with: result)
            }

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue {
                        portBox.withLock { $0 = port }
                        Task { @MainActor in onReady(port) }
                    }
                case .failed(let error):
                    finish(.failure(GoogleAuthError.listenerFailed(error.localizedDescription)))
                default:
                    break
                }
            }

            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    guard let data, let raw = String(data: data, encoding: .utf8),
                          let firstLine = raw.split(separator: "\r\n").first else {
                        connection.cancel()
                        return
                    }
                    let parts = firstLine.split(separator: " ")
                    guard parts.count >= 2 else {
                        connection.cancel()
                        return
                    }
                    let target = String(parts[1])
                    let url = URL(string: "http://127.0.0.1\(target)")
                    let queryItems = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []

                    let returnedError = queryItems.first(where: { $0.name == "error" })?.value
                    let returnedState = queryItems.first(where: { $0.name == "state" })?.value
                    let code = queryItems.first(where: { $0.name == "code" })?.value
                    let port = portBox.withLock { $0 }

                    let html: String
                    if let returnedError {
                        html = Self.callbackHTML(title: "Sign-in cancelled", message: "Google returned: \(returnedError). You can close this tab.")
                        finish(.failure(GoogleAuthError.tokenExchangeFailed(returnedError)))
                    } else if returnedState != expectedState {
                        html = Self.callbackHTML(title: "Sign-in failed", message: "Security check failed. Please try again in Orbit.")
                        finish(.failure(GoogleAuthError.tokenExchangeFailed("State mismatch")))
                    } else if let code, !code.isEmpty {
                        html = Self.callbackHTML(title: "Signed in to Orbit", message: "You can close this tab and return to Orbit.")
                        finish(.success((code: code, port: port)))
                    } else {
                        html = Self.callbackHTML(title: "Sign-in failed", message: "No sign-in code was received.")
                        finish(.failure(GoogleAuthError.missingCode))
                    }

                    let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\nContent-Length: \(html.utf8.count)\r\n\r\n\(html)"
                    connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
            }

            listener.start(queue: queue)

            // Timeout after 3 minutes so a forgotten browser tab never waits forever
            queue.asyncAfter(deadline: .now() + 180) {
                finish(.failure(GoogleAuthError.cancelled))
            }
        }
    }

    private func stopListener() {
        activeListener?.cancel()
        activeListener = nil
    }

    private nonisolated static func callbackHTML(title: String, message: String) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>\(title)</title>
        <style>body{font-family:-apple-system,system-ui,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#f5f5f7;color:#1d1d1f;}
        .card{background:#fff;padding:32px 40px;border-radius:16px;box-shadow:0 4px 24px rgba(0,0,0,.08);text-align:center;max-width:380px;}
        h1{font-size:20px;margin:0 0 8px;}p{font-size:14px;color:#6e6e73;margin:0;}</style></head>
        <body><div class="card"><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
    }

    // MARK: - PKCE Helpers

    private nonisolated static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private nonisolated static func generateCodeVerifier() -> String {
        randomURLSafeString(byteCount: 32)
    }

    private nonisolated static func generateCodeChallenge(from verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
