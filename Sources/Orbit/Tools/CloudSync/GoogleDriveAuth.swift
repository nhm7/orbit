import Foundation
import CryptoKit
import Network
import AppKit
import os
import OrbitCore

enum GoogleAuthError: LocalizedError, Sendable {
    case missingClientID
    case listenerFailed(String)
    case browserOpenFailed
    case cancelled
    case timedOut
    case missingCode
    case tokenExchangeFailed(String)
    case keychainWriteFailed
    case keychainReadFailed(OSStatus)
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Enter your Google OAuth Client ID first."
        case .listenerFailed(let msg):
            return "Could not start local sign-in callback: \(msg)"
        case .browserOpenFailed:
            return "Couldn't open your browser to sign in to Google."
        case .cancelled:
            return "Sign-in was cancelled."
        case .timedOut:
            return "Google sign-in timed out. Try again."
        case .missingCode:
            return "Google didn't return a sign-in code."
        case .tokenExchangeFailed(let msg):
            return "Google sign-in failed: \(msg)"
        case .keychainWriteFailed:
            return "Couldn't save your Google sign-in token to macOS Keychain."
        case .keychainReadFailed(let status):
            return "Couldn't read your Google sign-in token from macOS Keychain (status \(status))."
        case .notSignedIn:
            return "Sign in to Google Drive first."
        }
    }
}

/// Zero-dependency Google OAuth 2.0 + PKCE (RFC 8252 loopback) manager.
/// Coalesces token refreshes, ignores non-callback requests (e.g. /favicon.ico),
/// escapes loopback HTML, and stores credentials/tokens exclusively in macOS Keychain.
@MainActor
final class GoogleDriveAuth: ObservableObject {
    @Published private(set) var isSignedIn = false
    @Published private(set) var accountEmail: String?
    @Published private(set) var accountID: String?
    @Published private(set) var isSigningIn = false

    private enum Keys {
        static let clientID = "oauth_client_id"
        static let clientSecret = "oauth_client_secret"
        static let accessToken = "access_token"
        static let refreshToken = "refresh_token"
        static let expiresAt = "expires_at"
        static let email = "account_email"
        static let accountID = "account_id"
    }

    private let scope = "https://www.googleapis.com/auth/drive"
    private var activeListener: NWListener?
    private var activeTimeoutWork: DispatchWorkItem?
    private var activeSignInCancel: (@Sendable () -> Void)?
    private var refreshTask: Task<String, Error>?
    private var activeRefreshWaiterIDs = Set<UUID>()
    private var refreshGeneration: UInt64 = 0
    private(set) var sessionGeneration: UInt64 = 0
    private(set) var loginGeneration: UInt64 = 0
    private var activeTokenOwnerGeneration: UInt64 = 0
    private var cachedAccessToken: String?
    private var cachedExpiresEpoch: TimeInterval?
    private var needsKeychainReload = false

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }()

    init() {
        loadFromKeychain()
    }

    func reloadFromKeychainIfNeeded() {
        guard needsKeychainReload, !isSigningIn else { return }
        let wasSignedIn = isSignedIn
        loadFromKeychain()
        if !wasSignedIn && isSignedIn {
            loginGeneration &+= 1
        }
    }

    private func loadFromKeychain() {
        var sawFailure = false
        switch KeychainStore.loadResult(account: Keys.email) {
        case .found(let email): accountEmail = email
        case .notFound: accountEmail = nil
        case .failure: sawFailure = true
        }
        switch KeychainStore.loadResult(account: Keys.accountID) {
        case .found(let id): accountID = id
        case .notFound: accountID = nil
        case .failure: sawFailure = true
        }
        let hasRefresh: Bool
        switch KeychainStore.loadResult(account: Keys.refreshToken) {
        case .found(let token):
            hasRefresh = !token.isEmpty
        case .notFound:
            hasRefresh = false
        case .failure(let status):
            sawFailure = true
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not read refresh token from Keychain (status \(status))")
            hasRefresh = false
        }
        let hasUnexpiredAccess: Bool = {
            let tokenResult = KeychainStore.loadResult(account: Keys.accessToken)
            let expiresResult = KeychainStore.loadResult(account: Keys.expiresAt)
            if case .failure = tokenResult { sawFailure = true }
            if case .failure = expiresResult { sawFailure = true }
            guard case .found(let token) = tokenResult,
                  !token.isEmpty,
                  case .found(let expiresStr) = expiresResult,
                  let expiresEpoch = TimeInterval(expiresStr) else { return false }
            cachedAccessToken = token
            cachedExpiresEpoch = expiresEpoch
            return Date().timeIntervalSince1970 < expiresEpoch - 60
        }()
        needsKeychainReload = sawFailure
        isSignedIn = hasRefresh || hasUnexpiredAccess
    }

    var savedClientID: String {
        KeychainStore.load(account: Keys.clientID) ?? ""
    }

    var savedClientSecret: String {
        KeychainStore.load(account: Keys.clientSecret) ?? ""
    }

    @discardableResult
    func saveClientCredentials(clientID: String, clientSecret: String) -> Bool {
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        var ok = true
        if trimmedID.isEmpty {
            if !KeychainStore.delete(account: Keys.clientID) {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not remove saved OAuth Client ID from Keychain")
                ok = false
            }
        } else {
            ok = KeychainStore.save(trimmedID, account: Keys.clientID) && ok
        }
        if trimmedSecret.isEmpty {
            if !KeychainStore.delete(account: Keys.clientSecret) {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not remove saved OAuth Client Secret from Keychain")
                ok = false
            }
        } else {
            ok = KeychainStore.save(trimmedSecret, account: Keys.clientSecret) && ok
        }
        return ok
    }

    /// Creates a thread-safe token provider/refresher pair for GoogleDriveClient calls.
    nonisolated func makeTokenContext(initialToken: String) -> (provider: GoogleDriveClient.TokenProvider, refresher: GoogleDriveClient.TokenRefresher) {
        let tokenBox = OSAllocatedUnfairLock(initialState: initialToken)
        let provider: GoogleDriveClient.TokenProvider = {
            tokenBox.withLock { $0 }
        }
        let refresher: GoogleDriveClient.TokenRefresher = { [weak self] failedToken in
            guard let self else { throw GoogleAuthError.cancelled }
            let failed = failedToken ?? tokenBox.withLock { $0 }
            let refreshed = try await self.validAccessToken(forceRefresh: true, failedToken: failed)
            tokenBox.withLock { $0 = refreshed }
            return refreshed
        }
        return (provider, refresher)
    }

    func cancelSignIn() {
        sessionGeneration &+= 1
        stopListener()
        isSigningIn = false
    }

    func signIn(clientID: String, clientSecret: String) async throws {
        guard !isSigningIn else { throw GoogleAuthError.cancelled }
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { throw GoogleAuthError.missingClientID }

        // Invalidate any in-flight refresh from a prior session so it cannot wipe or overwrite the new sign-in.
        sessionGeneration &+= 1
        refreshGeneration &+= 1
        activeRefreshWaiterIDs.removeAll()
        refreshTask?.cancel()
        refreshTask = nil

        let generation = sessionGeneration
        isSigningIn = true
        defer {
            if generation == sessionGeneration {
                stopListener()
                isSigningIn = false
            }
        }

        let verifier = try Self.generateCodeVerifier()
        let challenge = Self.generateCodeChallenge(from: verifier)
        let state = try Self.randomURLSafeString(byteCount: 24)

        let code = try await awaitLoopbackCode(expectedState: state, generation: generation) { port in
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
            guard let authURL = components.url, NSWorkspace.shared.open(authURL) else {
                return false
            }
            return true
        }
        if generation == sessionGeneration {
            stopListener()
        }

        guard generation == sessionGeneration else { throw GoogleAuthError.cancelled }

        // Clear prior account identity BEFORE storing new tokens so a crash or failure
        // can never pair the new account's tokens with the previous account's ID/email.
        let clearedEmail = KeychainStore.delete(account: Keys.email)
        let clearedAccountID = KeychainStore.delete(account: Keys.accountID)
        guard clearedEmail && clearedAccountID else {
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not clear previous Google account identity from Keychain before sign-in")
            throw GoogleAuthError.keychainWriteFailed
        }
        isSignedIn = false
        accountEmail = nil
        accountID = nil

        let token = try await requestToken(params: {
            var p: [String: String] = [
                "code": code.code,
                "client_id": trimmedID,
                "redirect_uri": "http://127.0.0.1:\(code.port)/callback",
                "grant_type": "authorization_code",
                "code_verifier": verifier
            ]
            if !trimmedSecret.isEmpty { p["client_secret"] = trimmedSecret }
            return p
        }(), generation: generation, clearOnInvalidGrant: false, clearRefreshIfOmitted: true)

        guard generation == sessionGeneration else {
            if activeTokenOwnerGeneration == generation { clearTokensOnly(bumpGeneration: false) }
            throw GoogleAuthError.cancelled
        }

        guard saveClientCredentials(clientID: trimmedID, clientSecret: trimmedSecret) else {
            clearTokensOnly()
            throw GoogleAuthError.keychainWriteFailed
        }

        if let identity = await Self.fetchUserIdentity(accessToken: token),
           generation == sessionGeneration {
            if let email = identity.email, !email.isEmpty {
                accountEmail = email
                if !KeychainStore.save(email, account: Keys.email) {
                    OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not save Google account email to Keychain")
                }
            }
            if let permissionID = identity.permissionID, !permissionID.isEmpty {
                accountID = permissionID
                if !KeychainStore.save(permissionID, account: Keys.accountID) {
                    OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not save Google account ID to Keychain")
                }
            }
            if let email = identity.email {
                OrbitLogger.shared.log(.info, category: "Cloud Sync", "Identified Google Drive account (\(email))")
            }
        }
        guard generation == sessionGeneration else {
            if activeTokenOwnerGeneration == generation { clearTokensOnly(bumpGeneration: false) }
            throw GoogleAuthError.cancelled
        }
        loginGeneration &+= 1
        isSignedIn = true
        OrbitLogger.shared.log(.info, category: "Cloud Sync", "Signed in to Google Drive")
    }

    func ensureAccountIdentityLoaded(accessToken: String) async {
        guard isSignedIn, (accountEmail == nil || accountID == nil) else { return }
        let generation = sessionGeneration
        guard let identity = await Self.fetchUserIdentity(accessToken: accessToken),
              generation == sessionGeneration,
              isSignedIn else { return }
        if let email = identity.email, !email.isEmpty {
            accountEmail = email
            if !KeychainStore.save(email, account: Keys.email) {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not save Google account email to Keychain")
            }
        }
        if let permissionID = identity.permissionID, !permissionID.isEmpty {
            accountID = permissionID
            if !KeychainStore.save(permissionID, account: Keys.accountID) {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not save Google account ID to Keychain")
            }
        }
    }

    func signOut() {
        sessionGeneration &+= 1
        refreshGeneration &+= 1
        activeRefreshWaiterIDs.removeAll()
        refreshTask?.cancel()
        refreshTask = nil
        stopListener()
        isSigningIn = false
        clearTokensOnly()
        OrbitLogger.shared.log(.info, category: "Cloud Sync", "Signed out of Google Drive")
    }

    func validAccessToken(forceRefresh: Bool = false, failedToken: String? = nil) async throws -> String {
        try Task.checkCancellation()
        if let token = cachedAccessToken,
           !token.isEmpty,
           let expiresEpoch = cachedExpiresEpoch,
           Date().timeIntervalSince1970 < expiresEpoch - 60 {
            // Reuse a freshly refreshed token if a concurrent caller already rotated past `failedToken`.
            if !forceRefresh || (failedToken != nil && token != failedToken) {
                return token
            }
        } else if case .found(let token) = KeychainStore.loadResult(account: Keys.accessToken),
                  !token.isEmpty,
                  case .found(let expiresStr) = KeychainStore.loadResult(account: Keys.expiresAt),
                  let expiresEpoch = TimeInterval(expiresStr) {
            cachedAccessToken = token
            cachedExpiresEpoch = expiresEpoch
            if Date().timeIntervalSince1970 < expiresEpoch - 60,
               (!forceRefresh || (failedToken != nil && token != failedToken)) {
                return token
            }
        }

        let task: Task<String, Error>
        let myRefreshGen: UInt64
        if let existing = refreshTask {
            task = existing
            myRefreshGen = refreshGeneration
        } else {
            let refreshToken: String
            switch KeychainStore.loadResult(account: Keys.refreshToken) {
            case .found(let token) where !token.isEmpty:
                refreshToken = token
            case .found, .notFound:
                clearTokensOnly()
                throw GoogleAuthError.notSignedIn
            case .failure(let status):
                throw GoogleAuthError.keychainReadFailed(status)
            }

            let clientID: String
            switch KeychainStore.loadResult(account: Keys.clientID) {
            case .found(let value) where !value.isEmpty:
                clientID = value
            case .found, .notFound:
                throw GoogleAuthError.missingClientID
            case .failure(let status):
                throw GoogleAuthError.keychainReadFailed(status)
            }
            let clientSecret: String
            switch KeychainStore.loadResult(account: Keys.clientSecret) {
            case .found(let value):
                clientSecret = value
            case .notFound:
                clientSecret = ""
            case .failure(let status):
                throw GoogleAuthError.keychainReadFailed(status)
            }
            let generation = sessionGeneration
            refreshGeneration &+= 1
            let capturedRefreshGen = refreshGeneration

            let created = Task<String, Error> { @MainActor [weak self] in
                defer {
                    if let self, self.refreshGeneration == capturedRefreshGen {
                        self.refreshTask = nil
                        self.activeRefreshWaiterIDs.removeAll()
                    }
                }
                guard let self else { throw GoogleAuthError.cancelled }
                var params: [String: String] = [
                    "client_id": clientID,
                    "refresh_token": refreshToken,
                    "grant_type": "refresh_token"
                ]
                if !clientSecret.isEmpty {
                    params["client_secret"] = clientSecret
                }
                return try await self.requestToken(params: params, generation: generation, clearOnInvalidGrant: true, clearRefreshIfOmitted: false)
            }
            refreshTask = created
            task = created
            myRefreshGen = capturedRefreshGen
        }

        let waiterID = UUID()
        activeRefreshWaiterIDs.insert(waiterID)
        defer {
            if refreshGeneration == myRefreshGen {
                activeRefreshWaiterIDs.remove(waiterID)
            }
        }
        let value = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.refreshGeneration == myRefreshGen else { return }
                self.activeRefreshWaiterIDs.remove(waiterID)
                if self.activeRefreshWaiterIDs.isEmpty {
                    self.refreshGeneration &+= 1
                    self.refreshTask?.cancel()
                    self.refreshTask = nil
                }
            }
        }
        try Task.checkCancellation()
        return value
    }

    // MARK: - Token Management

    private func clearTokensOnly(bumpGeneration: Bool = true) {
        let keys = [Keys.accessToken, Keys.refreshToken, Keys.expiresAt, Keys.email, Keys.accountID]
        for key in keys where !KeychainStore.delete(account: key) {
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not delete Keychain item '\(key)' while clearing sign-in")
        }
        if bumpGeneration {
            sessionGeneration &+= 1
        }
        activeTokenOwnerGeneration = 0
        cachedAccessToken = nil
        cachedExpiresEpoch = nil
        accountEmail = nil
        accountID = nil
        isSignedIn = false
    }

    private func requestToken(
        params: [String: String],
        generation: UInt64,
        clearOnInvalidGrant: Bool,
        clearRefreshIfOmitted: Bool
    ) async throws -> String {
        let url = URL(string: "https://oauth2.googleapis.com/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = DriveHelpers.encodeFormURLEncoded(params).data(using: .utf8)

        let (data, response) = try await Self.session.data(for: request)
        guard generation == sessionGeneration else { throw GoogleAuthError.cancelled }
        guard let http = response as? HTTPURLResponse else {
            throw GoogleAuthError.tokenExchangeFailed("No response from Google.")
        }

        if http.statusCode != 200 {
            let errBody = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let errorCode = errBody?["error"] as? String
            if clearOnInvalidGrant && errorCode == "invalid_grant" {
                clearTokensOnly()
            }
            let msg = (errBody?["error_description"] as? String) ?? errorCode ?? "HTTP \(http.statusCode)"
            throw GoogleAuthError.tokenExchangeFailed(msg)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty else {
            throw GoogleAuthError.tokenExchangeFailed("Malformed token response.")
        }

        activeTokenOwnerGeneration = generation
        guard KeychainStore.save(accessToken, account: Keys.accessToken) else {
            if clearRefreshIfOmitted {
                clearTokensOnly()
            }
            throw GoogleAuthError.keychainWriteFailed
        }
        if let refreshToken = json["refresh_token"] as? String, !refreshToken.isEmpty {
            guard KeychainStore.save(refreshToken, account: Keys.refreshToken) else {
                // Roll back so a new access_token is never paired with a previous account's refresh_token.
                clearTokensOnly()
                throw GoogleAuthError.keychainWriteFailed
            }
        } else if clearRefreshIfOmitted {
            // Never keep a prior account's refresh token if a new authorization exchange omitted one.
            guard KeychainStore.delete(account: Keys.refreshToken) else {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not clear previous refresh token from Keychain")
                clearTokensOnly()
                throw GoogleAuthError.keychainWriteFailed
            }
        }
        let parsedExpires: Double = {
            if let num = json["expires_in"] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                let value = num.doubleValue
                if value.isFinite && value > 0 { return value }
            }
            return 3600
        }()
        let expiresEpoch = Date().timeIntervalSince1970 + parsedExpires
        cachedAccessToken = accessToken
        cachedExpiresEpoch = expiresEpoch
        if !KeychainStore.save(String(expiresEpoch), account: Keys.expiresAt) {
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not save token expiry to Keychain")
        }
        return accessToken
    }

    private nonisolated static func fetchUserIdentity(accessToken: String) async -> (email: String?, permissionID: String?)? {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,permissionId)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not fetch Google Drive account identity (HTTP \(code))")
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let user = json["user"] as? [String: Any] else {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Google Drive account identity response was malformed")
                return nil
            }
            let rawEmail = user["emailAddress"] as? String
            let email = (rawEmail?.isEmpty == false) ? rawEmail : nil
            let rawPermissionID = user["permissionId"] as? String
            let permissionID = (rawPermissionID?.isEmpty == false) ? rawPermissionID : nil
            if email == nil && permissionID == nil {
                return nil
            }
            return (email, permissionID)
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not fetch Google Drive account identity: \(error.localizedDescription)")
            }
            return nil
        }
    }

    // MARK: - Loopback HTTP Listener (127.0.0.1 ephemeral port)

    private func awaitLoopbackCode(
        expectedState: String,
        generation: UInt64,
        onReady: @escaping @MainActor @Sendable (UInt16) -> Bool
    ) async throws -> (code: String, port: UInt16) {
        try Task.checkCancellation()
        stopListener()

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        activeListener = listener

        let queue = DispatchQueue(label: "dev.nhm7.orbit.oauth.loopback")
        let portBox = OSAllocatedUnfairLock<UInt16>(initialState: 0)
        let finishedBox = OSAllocatedUnfairLock<Bool>(initialState: false)
        let timeoutWork = OSAllocatedUnfairLock<DispatchWorkItem?>(initialState: nil)
        struct CallbackFinishState: Sendable {
            var cancelled = false
            var finish: (@Sendable (Result<(code: String, port: UInt16), Error>) -> Void)?
        }
        let finishState = OSAllocatedUnfairLock<CallbackFinishState>(initialState: CallbackFinishState())
        activeSignInCancel = {
            let pendingFinish = finishState.withLock { state -> (@Sendable (Result<(code: String, port: UInt16), Error>) -> Void)? in
                state.cancelled = true
                return state.finish
            }
            pendingFinish?(.failure(GoogleAuthError.cancelled))
        }
        defer {
            activeSignInCancel = nil
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let finish: @Sendable (Result<(code: String, port: UInt16), Error>) -> Void = { result in
                    let shouldFinish = finishedBox.withLock { flag -> Bool in
                        if flag { return false }
                        flag = true
                        return true
                    }
                    guard shouldFinish else { return }
                    timeoutWork.withLock { work in
                        work?.cancel()
                        work = nil
                    }
                    continuation.resume(with: result)
                }
                let alreadyCancelled = finishState.withLock { state -> Bool in
                    state.finish = finish
                    return state.cancelled
                }
                if alreadyCancelled {
                    listener.cancel()
                    finish(.failure(GoogleAuthError.cancelled))
                    return
                }

                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    switch state {
                    case .ready:
                        guard let port = listener?.port?.rawValue else {
                            finish(.failure(GoogleAuthError.listenerFailed("No local port assigned.")))
                            return
                        }
                        portBox.withLock { $0 = port }
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.sessionGeneration == generation,
                                  !finishedBox.withLock({ $0 }) else {
                                finish(.failure(GoogleAuthError.cancelled))
                                return
                            }
                            if !onReady(port) {
                                finish(.failure(GoogleAuthError.browserOpenFailed))
                            }
                        }
                    case .failed(let error):
                        finish(.failure(GoogleAuthError.listenerFailed(error.localizedDescription)))
                    case .cancelled:
                        finish(.failure(GoogleAuthError.cancelled))
                    default:
                        break
                    }
                }

                listener.newConnectionHandler = { connection in
                    connection.start(queue: queue)
                    queue.asyncAfter(deadline: .now() + 10) {
                        connection.cancel()
                    }
                    Self.receiveRequestLine(on: connection, buffer: Data()) { requestLine in
                        guard let requestLine,
                              let parsed = DriveHelpers.parseHTTPRequestLine(requestLine) else {
                            Self.sendHTTPResponse(connection: connection, status: "400 Bad Request", html: Self.callbackHTML(title: "Bad request", message: "Invalid callback request."))
                            return
                        }

                        // Ignore browser favicon/preflight requests without cancelling OAuth sign-in.
                        guard parsed.path == "/callback" else {
                            Self.sendHTTPResponse(connection: connection, status: "204 No Content", html: "")
                            return
                        }

                        let queryItems = parsed.queryItems
                        let errorValues = queryItems.filter { $0.name == "error" }
                        let stateValues = queryItems.filter { $0.name == "state" }
                        let codeValues = queryItems.filter { $0.name == "code" }
                        guard stateValues.count == 1, codeValues.count <= 1, errorValues.count <= 1 else {
                            let badHTML = Self.callbackHTML(title: "Sign-in ignored", message: "Ambiguous callback request. You can close this tab and finish signing in from the original browser tab.")
                            Self.sendHTTPResponse(connection: connection, status: "400 Bad Request", html: badHTML)
                            return
                        }

                        let returnedError = errorValues.first?.value
                        let returnedState = stateValues.first?.value
                        let code = codeValues.first?.value
                        let port = portBox.withLock { $0 }

                        // Do not let a stray or mismatched state request abort a legitimate in-progress sign-in.
                        guard let returnedState, Self.constantTimeEqual(returnedState, expectedState) else {
                            let badHTML = Self.callbackHTML(title: "Sign-in ignored", message: "Security check failed for this request. You can close this tab and finish signing in from the original browser tab.")
                            Self.sendHTTPResponse(connection: connection, status: "400 Bad Request", html: badHTML)
                            return
                        }

                        let status: String
                        let html: String
                        let result: Result<(code: String, port: UInt16), Error>
                        if let returnedError {
                            status = "400 Bad Request"
                            html = Self.callbackHTML(title: "Sign-in cancelled", message: "Google returned: \(returnedError). You can close this tab.")
                            result = .failure(GoogleAuthError.tokenExchangeFailed(returnedError))
                        } else if let code, !code.isEmpty {
                            status = "200 OK"
                            html = Self.callbackHTML(title: "Signed in to Orbit", message: "You can close this tab and return to Orbit.")
                            result = .success((code: code, port: port))
                        } else {
                            status = "400 Bad Request"
                            html = Self.callbackHTML(title: "Sign-in failed", message: "No sign-in code was received.")
                            result = .failure(GoogleAuthError.missingCode)
                        }

                        // Wait for the browser confirmation page to flush (or short fallback) before resuming signIn.
                        Self.sendHTTPResponse(connection: connection, status: status, html: html, queue: queue) {
                            finish(result)
                        }
                    }
                }

                let work = DispatchWorkItem {
                    finish(.failure(GoogleAuthError.timedOut))
                }
                timeoutWork.withLock { $0 = work }
                activeTimeoutWork = work
                queue.asyncAfter(deadline: .now() + 180, execute: work)

                listener.start(queue: queue)
            }
        } onCancel: {
            listener.cancel()
            let pendingFinish = finishState.withLock { state -> (@Sendable (Result<(code: String, port: UInt16), Error>) -> Void)? in
                state.cancelled = true
                return state.finish
            }
            pendingFinish?(.failure(GoogleAuthError.cancelled))
        }
    }

    private nonisolated static func receiveRequestLine(
        on connection: NWConnection,
        buffer: Data,
        completion: @escaping @Sendable (String?) -> Void
    ) {
        // Wait for the end of HTTP headers (\r\n\r\n) before responding to avoid TCP RST in browsers.
        if buffer.range(of: Data("\r\n\r\n".utf8)) != nil,
           let crlf = buffer.range(of: Data("\r\n".utf8)) {
            let lineData = buffer[..<crlf.lowerBound]
            completion(String(data: lineData, encoding: .utf8))
            return
        }
        guard buffer.count < 16_384 else {
            completion(nil)
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, _ in
            if let data, !data.isEmpty {
                var next = buffer
                next.append(data)
                receiveRequestLine(on: connection, buffer: next, completion: completion)
            } else if isComplete, let crlf = buffer.range(of: Data("\r\n".utf8)) {
                completion(String(data: buffer[..<crlf.lowerBound], encoding: .utf8))
            } else {
                completion(nil)
            }
        }
    }

    private nonisolated static func sendHTTPResponse(
        connection: NWConnection,
        status: String,
        html: String,
        queue: DispatchQueue? = nil,
        onComplete: (@Sendable () -> Void)? = nil
    ) {
        let didComplete = OSAllocatedUnfairLock(initialState: false)
        let fireComplete: @Sendable () -> Void = {
            let first = didComplete.withLock { flag -> Bool in
                if flag { return false }
                flag = true
                return true
            }
            if first { onComplete?() }
        }
        if let queue, onComplete != nil {
            queue.asyncAfter(deadline: .now() + 0.25) {
                fireComplete()
            }
        }
        if status.hasPrefix("204") {
            let header = "HTTP/1.1 \(status)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                connection.cancel()
                fireComplete()
            })
            return
        }
        let bodyData = Data(html.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\nContent-Length: \(bodyData.count)\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
            fireComplete()
        })
    }

    private func stopListener() {
        activeTimeoutWork?.cancel()
        activeTimeoutWork = nil
        let cancelCallback = activeSignInCancel
        activeSignInCancel = nil
        cancelCallback?()
        if let listener = activeListener {
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            activeListener = nil
        }
    }

    private nonisolated static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private nonisolated static func callbackHTML(title: String, message: String) -> String {
        let safeTitle = DriveHelpers.escapeHTML(title)
        let safeMessage = DriveHelpers.escapeHTML(message)
        return """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>\(safeTitle)</title>
        <style>body{font-family:-apple-system,system-ui,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#f5f5f7;color:#1d1d1f;}
        .card{background:#fff;padding:32px 40px;border-radius:16px;box-shadow:0 4px 24px rgba(0,0,0,.08);text-align:center;max-width:380px;}
        h1{font-size:20px;margin:0 0 8px;}p{font-size:14px;color:#6e6e73;margin:0;}</style></head>
        <body><div class="card"><h1>\(safeTitle)</h1><p>\(safeMessage)</p></div></body></html>
        """
    }

    // MARK: - PKCE Helpers

    private nonisolated static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private nonisolated static func randomURLSafeString(byteCount: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw GoogleAuthError.tokenExchangeFailed("Could not generate secure sign-in token (status \(status)).")
        }
        return base64URLEncode(Data(bytes))
    }

    private nonisolated static func generateCodeVerifier() throws -> String {
        try randomURLSafeString(byteCount: 32)
    }

    private nonisolated static func generateCodeChallenge(from verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(hash))
    }
}
