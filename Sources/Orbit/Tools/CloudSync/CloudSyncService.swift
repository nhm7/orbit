import Foundation
import CoreServices
import CryptoKit
import Darwin
import os
import OrbitCore

enum SyncDirection: String, CaseIterable, Codable, Identifiable, Sendable {
    case bidirectional
    case googleToICloud
    case iCloudToGoogle

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bidirectional: return "Both ways"
        case .googleToICloud: return "Google Drive → iCloud Drive"
        case .iCloudToGoogle: return "iCloud Drive → Google Drive"
        }
    }

    var helperText: String {
        switch self {
        case .bidirectional: return "Changes on either side copy to the other."
        case .googleToICloud: return "Downloads changes from Google Drive into iCloud Drive."
        case .iCloudToGoogle: return "Uploads changes from iCloud Drive into Google Drive."
        }
    }

    var manifestDirection: SyncManifestDirection {
        switch self {
        case .bidirectional: return .bidirectional
        case .googleToICloud: return .googleToICloud
        case .iCloudToGoogle: return .iCloudToGoogle
        }
    }
}

struct CloudSyncConfig: Codable, Equatable, Sendable {
    var googleDriveFolderID: String
    var googleDriveFolderName: String
    var iCloudDrivePath: String
    var direction: SyncDirection
    var sweepIntervalMinutes: Int
    var debounceSeconds: Int
    var dryRun: Bool
    var moveConflictsAside: Bool
    var excludePatterns: [String]
    var lastChangePageToken: String?

    static let defaultExcludes: [String] = [
        ".DS_Store",
        "*.tmp",
        "*.partial",
        "*.icloud",
        "*.gdoc",
        "*.gsheet",
        "*.gslides",
        "*.gform",
        ".git",
        "node_modules"
    ]

    init(
        googleDriveFolderID: String = "root",
        googleDriveFolderName: String = "My Drive",
        iCloudDrivePath: String = "",
        direction: SyncDirection = .bidirectional,
        sweepIntervalMinutes: Int = 30,
        debounceSeconds: Int = 8,
        dryRun: Bool = true,
        moveConflictsAside: Bool = true,
        excludePatterns: [String] = defaultExcludes,
        lastChangePageToken: String? = nil
    ) {
        self.googleDriveFolderID = googleDriveFolderID
        self.googleDriveFolderName = googleDriveFolderName
        self.iCloudDrivePath = iCloudDrivePath
        self.direction = direction
        self.sweepIntervalMinutes = sweepIntervalMinutes
        self.debounceSeconds = debounceSeconds
        self.dryRun = dryRun
        self.moveConflictsAside = moveConflictsAside
        self.excludePatterns = excludePatterns
        self.lastChangePageToken = lastChangePageToken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        googleDriveFolderID = try c.decodeIfPresent(String.self, forKey: .googleDriveFolderID) ?? "root"
        googleDriveFolderName = try c.decodeIfPresent(String.self, forKey: .googleDriveFolderName) ?? "My Drive"
        iCloudDrivePath = try c.decodeIfPresent(String.self, forKey: .iCloudDrivePath) ?? ""
        direction = try c.decodeIfPresent(SyncDirection.self, forKey: .direction) ?? .bidirectional
        sweepIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .sweepIntervalMinutes) ?? 30
        debounceSeconds = try c.decodeIfPresent(Int.self, forKey: .debounceSeconds) ?? 8
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? true
        moveConflictsAside = try c.decodeIfPresent(Bool.self, forKey: .moveConflictsAside) ?? true
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? Self.defaultExcludes
        lastChangePageToken = try c.decodeIfPresent(String.self, forKey: .lastChangePageToken)
    }

    static var `default`: CloudSyncConfig {
        CloudSyncConfig()
    }
}

struct SyncSummary: Equatable, Sendable {
    var timestamp: Date = Date()
    var copiedToICloud: Int = 0
    var copiedToGoogle: Int = 0
    var conflictsPreserved: Int = 0
    var skippedCount: Int = 0
    var errors: Int = 0
    var wasDryRun: Bool = false
    var wasCancelled: Bool = false
    var abortedMessage: String?

    mutating func markCancelled() {
        wasCancelled = true
        abortedMessage = "Sync cancelled."
    }

    var totalChanges: Int {
        copiedToICloud + copiedToGoogle
    }

    var compactDescription: String {
        if let abortedMessage {
            return abortedMessage
        }
        let prefix = wasDryRun ? "Test: " : ""
        if totalChanges == 0 && errors == 0 && conflictsPreserved == 0 && skippedCount == 0 {
            return prefix + "Everything is in sync"
        }
        var parts: [String] = []
        if copiedToICloud > 0 {
            parts.append(wasDryRun ? "\(copiedToICloud) would download" : "\(copiedToICloud) downloaded to iCloud")
        }
        if copiedToGoogle > 0 {
            parts.append(wasDryRun ? "\(copiedToGoogle) would upload" : "\(copiedToGoogle) uploaded to Google Drive")
        }
        if conflictsPreserved > 0 {
            parts.append(conflictsPreserved == 1 ? "1 conflict saved" : "\(conflictsPreserved) conflicts saved")
        }
        if skippedCount > 0 {
            parts.append(skippedCount == 1 ? "1 item skipped" : "\(skippedCount) items skipped")
        }
        if errors > 0 {
            parts.append(errors == 1 ? "1 error" : "\(errors) errors")
        }
        return prefix + parts.joined(separator: " · ")
    }
}

/// Safe weak-reference box for FSEventStreamContext so queued callbacks never UAF during teardown.
private final class WeakCloudSyncBox: @unchecked Sendable {
    weak var service: CloudSyncService?
    let rootNoSlash: String
    let rootPrefix: String
    let excludes: [String]
    let watcherGeneration: UInt64
    init(_ service: CloudSyncService, rootPath: String, excludes: [String], watcherGeneration: UInt64) {
        self.service = service
        let resolved = URL(fileURLWithPath: rootPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
        self.rootPrefix = resolved.hasSuffix("/") ? resolved : resolved + "/"
        self.rootNoSlash = resolved.count > 1 && resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
        self.excludes = excludes
        self.watcherGeneration = watcherGeneration
    }

    func shouldIgnore(fullPath: String) -> Bool {
        let normalized: String
        if fullPath == rootNoSlash || fullPath.hasPrefix(rootPrefix) {
            normalized = fullPath
        } else {
            normalized = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath().standardizedFileURL.path
        }
        if normalized == rootNoSlash {
            return false
        }
        let relative: String
        if normalized.hasPrefix(rootPrefix) {
            relative = String(normalized.dropFirst(rootPrefix.count))
        } else {
            relative = URL(fileURLWithPath: normalized).lastPathComponent
        }
        guard !relative.isEmpty else { return false }
        let components = relative.split(separator: "/")
        for segment in components {
            if SyncRules.shouldExclude(name: String(segment), patterns: excludes) {
                return true
            }
        }
        if let last = components.last, SyncRules.isConflictCopy(name: String(last)) {
            return true
        }
        return false
    }
}

/// Syncs Google Drive directly via the Google Drive REST API v3 with a local iCloud Drive folder.
/// Protects non-current iCloud placeholders, keeps a persistent baseline manifest for 3-way conflict
/// protection, refreshes expired OAuth tokens on HTTP 401, and captures Drive Changes API cursors before listing.
@MainActor
final class CloudSyncService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var lastSummary: SyncSummary?
    @Published private(set) var isWatching = false
    @Published private(set) var iCloudFolderValid = false
    @Published private(set) var iCloudFolderChecked = false
    @Published private(set) var isEntireICloudDrive = false
    @Published private(set) var friendlyICloudDisplayName = ""

    let auth = GoogleDriveAuth()
    var onChangePageTokenUpdate: ((String?) -> Void)?

    nonisolated(unsafe) private var eventStream: FSEventStreamRef?
    private var debounceTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var isSyncing = false
    private let scheduler = EnergyScheduler()
    private let fsEventsQueue = DispatchQueue(label: "dev.nhm7.orbit.fsevents", qos: .utility)
    private var activeConfig: CloudSyncConfig = .default
    private var isEnabled = false
    private var pendingLocalChanges = false
    private var retryPending = false
    private var lastApplySkippedInitialSync = false
    private var configurationGeneration: UInt64 = 0
    private var watcherGeneration: UInt64 = 0
    private var lastKnownLoginGeneration: UInt64?
    private var suppressLocalEventsUntil: ContinuousClock.Instant?
    private var watchedPath: String?
    private var watchedExcludes: [String] = []
    private var scheduledIntervalSeconds: TimeInterval?
    private var lastCheckedICloudPath: String?
    private var lastKnownRootFolderID: String?
    private var lastKnownFolderIDs: Set<String> = []
    private var lastKnownFileIDs: Set<String> = []

    deinit {
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    nonisolated static func detectICloudDrivePath() -> String? {
        let fm = FileManager.default
        let path = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return fm.fileExists(atPath: path.path) ? path.path : nil
    }

    private nonisolated static func normalizedAccountKey(accountID: String?, accountEmail: String?) -> String? {
        if let accountID, !accountID.isEmpty { return accountID }
        if let email = accountEmail?.lowercased(), !email.isEmpty { return email }
        return nil
    }

    private nonisolated static func manifestURL(for config: CloudSyncConfig, accountKey: String?) -> URL {
        let resolvedLocal = URL(fileURLWithPath: config.iCloudDrivePath, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.path
        let folderID = config.googleDriveFolderID.isEmpty ? "root" : config.googleDriveFolderID
        let rawKey = (accountKey?.isEmpty == false)
            ? "\(accountKey!)\n\(folderID)\n\(resolvedLocal)"
            : "\(folderID)\n\(resolvedLocal)"
        let digest = SHA256.hash(data: Data(rawKey.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ConfigStore.supportDirectory
            .appendingPathComponent("manifests", isDirectory: true)
            .appendingPathComponent("\(hex).json", isDirectory: false)
    }

    nonisolated static func isValidDirectory(atPath path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func applyICloudMetadata(path: String, valid: Bool, isAll: Bool, displayName: String) {
        if iCloudFolderValid != valid { iCloudFolderValid = valid }
        if !iCloudFolderChecked { iCloudFolderChecked = true }
        if isEntireICloudDrive != isAll { isEntireICloudDrive = isAll }
        if friendlyICloudDisplayName != displayName { friendlyICloudDisplayName = displayName }
        lastCheckedICloudPath = path
    }

    func refreshICloudFolderValidity(path: String? = nil) {
        let targetPath = path ?? activeConfig.iCloudDrivePath
        lastCheckedICloudPath = targetPath
        guard !targetPath.isEmpty else {
            applyICloudMetadata(path: targetPath, valid: false, isAll: false, displayName: "")
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            let valid = CloudSyncService.isValidDirectory(atPath: targetPath)
            let isAll = valid && DriveHelpers.isEntireICloudDrive(path: targetPath)
            let displayName = DriveHelpers.friendlyICloudDisplayName(for: targetPath)
            await MainActor.run {
                guard let self, self.lastCheckedICloudPath == targetPath else { return }
                self.applyICloudMetadata(path: targetPath, valid: valid, isAll: isAll, displayName: displayName)
                if valid && targetPath == self.activeConfig.iCloudDrivePath && self.isEnabled && self.auth.isSignedIn && !self.isWatching {
                    self.startWatching(path: targetPath, excludes: self.activeConfig.excludePatterns)
                    if self.isWatching {
                        let safeMinutes = min(max(5, self.activeConfig.sweepIntervalMinutes), 10_080)
                        self.schedulePollTimerIfNeeded(interval: TimeInterval(safeMinutes) * 60.0)
                        self.retryPending = true
                        if !self.isSyncing {
                            self.health = .active(self.activeConfig.dryRun ? "Test mode" : "Watching")
                        }
                        self.scheduleDebouncedSync(bypassSuppression: true)
                    } else {
                        self.cancelPollTimer()
                        self.health = .warning("Watch failed")
                    }
                }
            }
        }
    }

    private func schedulePollTimerIfNeeded(interval: TimeInterval) {
        guard scheduledIntervalSeconds != interval else { return }
        scheduler.schedule(identifier: "cloudsync.poll", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            await self?.pollRemoteChangesAndSync()
        }
        scheduledIntervalSeconds = interval
    }

    private func cancelPollTimer() {
        scheduler.cancel(identifier: "cloudsync.poll")
        scheduledIntervalSeconds = nil
    }

    func handleSystemWake() {
        auth.reloadFromKeychainIfNeeded()
        if !isWatching && isEnabled && auth.isSignedIn {
            refreshICloudFolderValidity()
            return
        }
        guard isEnabled, auth.isSignedIn, iCloudFolderValid, !isSyncing else { return }
        Task { [weak self] in
            await self?.pollRemoteChangesAndSync()
        }
    }

    func apply(enabled: Bool, config: CloudSyncConfig, skipInitialSync: Bool = false) {
        auth.reloadFromKeychainIfNeeded()
        var nextConfig = config
        let authSessionChanged: Bool
        if let previousLogin = lastKnownLoginGeneration {
            authSessionChanged = previousLogin != auth.loginGeneration
        } else {
            authSessionChanged = false
        }
        lastKnownLoginGeneration = auth.loginGeneration
        if authSessionChanged {
            lastKnownRootFolderID = nil
            lastKnownFolderIDs = []
            lastKnownFileIDs = []
            if nextConfig.lastChangePageToken != nil {
                nextConfig.lastChangePageToken = nil
                onChangePageTokenUpdate?(nil)
            }
        }

        var previousSyncRules = activeConfig
        var nextSyncRules = nextConfig
        // The cursor and timing intervals are not part of the folder pair or its copy rules.
        previousSyncRules.lastChangePageToken = nil
        previousSyncRules.sweepIntervalMinutes = 0
        previousSyncRules.debounceSeconds = 0
        nextSyncRules.lastChangePageToken = nil
        nextSyncRules.sweepIntervalMinutes = 0
        nextSyncRules.debounceSeconds = 0
        let configurationChanged = previousSyncRules != nextSyncRules || authSessionChanged
        let starting = enabled && !isEnabled
        let wasWatching = isWatching
        let invalidateRun = configurationChanged || !enabled || !auth.isSignedIn
        if invalidateRun {
            lastApplySkippedInitialSync = skipInitialSync
            configurationGeneration &+= 1
            syncTask?.cancel()
        }
        if configurationChanged && activeConfig.googleDriveFolderID != nextConfig.googleDriveFolderID {
            lastKnownRootFolderID = nil
            lastKnownFolderIDs = []
            lastKnownFileIDs = []
            if nextConfig.lastChangePageToken != nil {
                nextConfig.lastChangePageToken = nil
                onChangePageTokenUpdate?(nil)
            }
        }
        if starting || configurationChanged || !auth.isSignedIn {
            // FSEvents cannot report edits made before this watcher started.
            retryPending = true
        }
        let pathChanged = activeConfig.iCloudDrivePath != nextConfig.iCloudDrivePath
        activeConfig = nextConfig
        isEnabled = enabled
        let dirValid: Bool
        if pathChanged || !iCloudFolderChecked {
            dirValid = Self.isValidDirectory(atPath: config.iCloudDrivePath)
            let isAll = dirValid && DriveHelpers.isEntireICloudDrive(path: config.iCloudDrivePath)
            let displayName = config.iCloudDrivePath.isEmpty ? "" : DriveHelpers.friendlyICloudDisplayName(for: config.iCloudDrivePath)
            applyICloudMetadata(path: config.iCloudDrivePath, valid: dirValid, isAll: isAll, displayName: displayName)
        } else {
            dirValid = iCloudFolderValid
        }

        guard enabled else {
            stopWatching()
            cancelSync()
            if !isSyncing { health = .off }
            return
        }

        guard auth.isSignedIn else {
            stopWatching()
            health = .warning("Sign in needed")
            return
        }

        guard dirValid else {
            stopWatching()
            health = .warning("Choose iCloud folder")
            return
        }

        let needWatcherRestart = !isWatching || watchedPath != config.iCloudDrivePath || watchedExcludes != config.excludePatterns
        let safeMinutes = min(max(5, config.sweepIntervalMinutes), 10_080)
        let interval = TimeInterval(safeMinutes) * 60.0
        let needSchedulerRestart = scheduledIntervalSeconds != interval

        // Fast path: leave active watcher, poll timer, and current health untouched when nothing relevant changed.
        if !needWatcherRestart && !needSchedulerRestart && !configurationChanged && !starting {
            return
        }

        if needWatcherRestart {
            stopEventStreamOnly()
            startWatching(path: config.iCloudDrivePath, excludes: config.excludePatterns)
        }
        if !isWatching {
            cancelPollTimer()
            health = .warning("Watch failed")
            return
        }
        if needSchedulerRestart {
            schedulePollTimerIfNeeded(interval: interval)
        }
        if !isSyncing {
            if case .warning("Sync errors") = health, !configurationChanged, !starting {
                // Preserve existing error badge until a sync clears it.
            } else {
                health = .active(config.dryRun ? "Test mode" : "Watching")
            }
        }
        if needWatcherRestart {
            OrbitLogger.shared.log(.info, category: "Cloud Sync", "Watching iCloud Drive and checking Google Drive API")
        }
        if !skipInitialSync && (starting || configurationChanged || (!wasWatching && isWatching)) {
            scheduleDebouncedSync(bypassSuppression: true)
        }
    }

    func stop() {
        configurationGeneration &+= 1
        isEnabled = false
        retryPending = false
        cancelSync()
        stopWatching()
        if !isSyncing {
            health = .off
        }
    }

    private func stopEventStreamOnly() {
        watcherGeneration &+= 1
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
        isWatching = false
        watchedPath = nil
        watchedExcludes = []
    }

    func stopWatching() {
        debounceTask?.cancel()
        debounceTask = nil
        scheduler.cancel(identifier: "cloudsync.poll")
        scheduledIntervalSeconds = nil
        stopEventStreamOnly()
    }

    func cancelSync() {
        syncTask?.cancel()
        syncTask = nil
    }

    func resetSyncState() {
        configurationGeneration &+= 1
        cancelSync()
        retryPending = false
        pendingLocalChanges = false
        suppressLocalEventsUntil = nil
        lastKnownRootFolderID = nil
        lastKnownFolderIDs = []
        lastKnownFileIDs = []
        if !activeConfig.iCloudDrivePath.isEmpty {
            let candidateKeys: Set<String?> = [auth.accountID, auth.accountEmail?.lowercased(), nil]
            for key in candidateKeys {
                let url = Self.manifestURL(for: activeConfig, accountKey: key)
                try? FileManager.default.removeItem(at: url)
            }
        }
        lastSummary = nil
        activeConfig.lastChangePageToken = nil
        onChangePageTokenUpdate?(nil)
    }

    private func pollRemoteChangesAndSync() async {
        guard isEnabled, auth.isSignedIn, !isSyncing else { return }
        if retryPending {
            await syncNow(overrideConfig: activeConfig)
            return
        }
        let generation = configurationGeneration
        let authGeneration = auth.sessionGeneration
        let originalFolderID = activeConfig.googleDriveFolderID
        let originalPageToken = activeConfig.lastChangePageToken
        let watchedFolders: Set<String>? = (originalFolderID != "root" && lastKnownRootFolderID == originalFolderID && !lastKnownFolderIDs.isEmpty)
            ? lastKnownFolderIDs
            : nil
        let trackedFiles: Set<String>? = (watchedFolders != nil) ? lastKnownFileIDs : nil
        do {
            let token = try await auth.validAccessToken()
            let tokenCtx = auth.makeTokenContext(initialToken: token)
            guard generation == configurationGeneration,
                  authGeneration == auth.sessionGeneration,
                  isEnabled,
                  auth.isSignedIn,
                  !isSyncing,
                  activeConfig.googleDriveFolderID == originalFolderID,
                  activeConfig.lastChangePageToken == originalPageToken else { return }
            if let pageToken = originalPageToken, !pageToken.isEmpty {
                let result = try await GoogleDriveClient.checkForChanges(
                    since: pageToken,
                    accessToken: tokenCtx.provider(),
                    watchedFolderIDs: watchedFolders,
                    trackedFileIDs: trackedFiles,
                    tokenProvider: tokenCtx.provider,
                    tokenRefresher: tokenCtx.refresher
                )
                guard generation == configurationGeneration,
                      authGeneration == auth.sessionGeneration,
                      isEnabled,
                      auth.isSignedIn,
                      !isSyncing,
                      activeConfig.googleDriveFolderID == originalFolderID,
                      activeConfig.lastChangePageToken == pageToken else { return }
                // Do not advance the stored token before sync succeeds!
                if result.hasChanges {
                    await syncNow(overrideConfig: activeConfig)
                } else {
                    if result.newPageToken != pageToken {
                        activeConfig.lastChangePageToken = result.newPageToken
                        onChangePageTokenUpdate?(result.newPageToken)
                    }
                    if case .warning("Check failed") = health, isWatching {
                        health = .active(activeConfig.dryRun ? "Test mode" : "Watching")
                    }
                }
            } else {
                await syncNow(overrideConfig: activeConfig)
            }
        } catch let GoogleDriveAPIError.httpError(code, message) where code == 410 || (code == 400 && (message.localizedCaseInsensitiveContains("pageToken") || message.localizedCaseInsensitiveContains("token"))) {
            guard generation == configurationGeneration,
                  authGeneration == auth.sessionGeneration,
                  isEnabled,
                  !isSyncing,
                  activeConfig.googleDriveFolderID == originalFolderID,
                  activeConfig.lastChangePageToken == originalPageToken else { return }
            activeConfig.lastChangePageToken = nil
            onChangePageTokenUpdate?(nil)
            OrbitLogger.shared.log(.info, category: "Cloud Sync", "Google Drive change cursor expired (HTTP \(code)); running a full scan now")
            await syncNow(overrideConfig: activeConfig)
        } catch {
            if GoogleDriveClient.isCancellationError(error) || generation != configurationGeneration || authGeneration != auth.sessionGeneration { return }
            if !auth.isSignedIn {
                stopWatching()
                retryPending = false
                health = .warning("Sign in needed")
            } else if case .warning("Watch failed") = health {
                // Keep the watcher failure visible until watching succeeds again.
            } else {
                health = .warning("Check failed")
            }
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Google Drive check failed: \(error.localizedDescription)")
        }
    }

    func syncNow(overrideConfig: CloudSyncConfig? = nil) async {
        let cfg = overrideConfig ?? activeConfig
        guard !isSyncing else {
            if !cfg.dryRun {
                pendingLocalChanges = true
            }
            return
        }

        auth.reloadFromKeychainIfNeeded()
        guard auth.isSignedIn else {
            lastSummary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Sign in to Google Drive first.")
            health = .warning("Sign in needed")
            return
        }

        let dirValid = Self.isValidDirectory(atPath: cfg.iCloudDrivePath)
        if cfg.iCloudDrivePath == activeConfig.iCloudDrivePath {
            let isAll = dirValid && DriveHelpers.isEntireICloudDrive(path: cfg.iCloudDrivePath)
            let displayName = cfg.iCloudDrivePath.isEmpty ? "" : DriveHelpers.friendlyICloudDisplayName(for: cfg.iCloudDrivePath)
            applyICloudMetadata(path: cfg.iCloudDrivePath, valid: dirValid, isAll: isAll, displayName: displayName)
        }
        guard dirValid else {
            lastSummary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Choose an iCloud Drive folder first.")
            health = .warning("Choose iCloud folder")
            return
        }

        isSyncing = true
        health = .working(cfg.dryRun ? "Checking…" : "Syncing…")
        let generation = configurationGeneration
        let authGeneration = auth.sessionGeneration
        let authRef = auth

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            let initialToken: String
            do {
                initialToken = try await authRef.validAccessToken()
            } catch {
                var aborted = SyncSummary(wasDryRun: cfg.dryRun)
                if GoogleDriveClient.isCancellationError(error) {
                    aborted.markCancelled()
                } else {
                    aborted.abortedMessage = error.localizedDescription
                }
                self.finishSync(
                    summary: aborted,
                    cfg: cfg,
                    accountKey: Self.normalizedAccountKey(accountID: authRef.accountID, accountEmail: authRef.accountEmail),
                    preSyncToken: nil,
                    updatedManifest: nil,
                    discoveredFolderIDs: nil,
                    migratedLegacyManifestURL: nil,
                    generation: generation,
                    authGeneration: authGeneration
                )
                return
            }

            await authRef.ensureAccountIdentityLoaded(accessToken: initialToken)
            let accountEmail = authRef.accountEmail
            let accountID = authRef.accountID
            let accountKey = Self.normalizedAccountKey(accountID: accountID, accountEmail: accountEmail)

            if Task.isCancelled {
                var aborted = SyncSummary(wasDryRun: cfg.dryRun)
                aborted.markCancelled()
                self.finishSync(
                    summary: aborted,
                    cfg: cfg,
                    accountKey: accountKey,
                    preSyncToken: nil,
                    updatedManifest: nil,
                    discoveredFolderIDs: nil,
                    migratedLegacyManifestURL: nil,
                    generation: generation,
                    authGeneration: authGeneration
                )
                return
            }

            let tokenCtx = authRef.makeTokenContext(initialToken: initialToken)

            // Capture Changes API token BEFORE listing so edits made during sync are never lost.
            let preSyncToken: String?
            do {
                preSyncToken = try await GoogleDriveClient.getStartPageToken(
                    accessToken: tokenCtx.provider(),
                    tokenRefresher: tokenCtx.refresher
                )
            } catch {
                if !authRef.isSignedIn || authGeneration != authRef.sessionGeneration || GoogleDriveClient.isCancellationError(error) {
                    var aborted = SyncSummary(wasDryRun: cfg.dryRun)
                    if GoogleDriveClient.isCancellationError(error) {
                        aborted.markCancelled()
                    } else {
                        aborted.abortedMessage = error.localizedDescription
                    }
                    self.finishSync(
                        summary: aborted,
                        cfg: cfg,
                        accountKey: accountKey,
                        preSyncToken: nil,
                        updatedManifest: nil,
                        discoveredFolderIDs: nil,
                        migratedLegacyManifestURL: nil,
                        generation: generation,
                        authGeneration: authGeneration
                    )
                    return
                }
                preSyncToken = nil
            }

            // Run directly inside syncTask (not Task.detached) so cancelSync() and stop() propagate cancellation.
            let (summary, failureLogs, updatedManifest, discoveredFolderIDs, migratedLegacyManifestURL) = await Self.performAPISync(
                config: cfg,
                accountEmail: accountEmail,
                accountID: accountID,
                tokenProvider: tokenCtx.provider,
                tokenRefresher: tokenCtx.refresher
            )

            // Suppress iCloud daemon (`bird`) follow-up metadata writes briefly after real writes, mtime alignments, or rolled-back conflict copies.
            if !cfg.dryRun,
               generation == self.configurationGeneration,
               authGeneration == self.auth.sessionGeneration,
               (summary.copiedToICloud > 0 || summary.copiedToGoogle > 0 || summary.conflictsPreserved > 0 || summary.errors > 0) {
                self.suppressLocalEventsUntil = ContinuousClock.now.advanced(by: .seconds(6))
            }

            for line in failureLogs {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", line)
            }

            self.finishSync(
                summary: summary,
                cfg: cfg,
                accountKey: accountKey,
                preSyncToken: preSyncToken,
                updatedManifest: updatedManifest,
                discoveredFolderIDs: discoveredFolderIDs,
                migratedLegacyManifestURL: migratedLegacyManifestURL,
                generation: generation,
                authGeneration: authGeneration
            )
        }
        syncTask = task
        await task.value
    }

    private func finishSync(
        summary result: SyncSummary,
        cfg: CloudSyncConfig,
        accountKey: String?,
        preSyncToken: String?,
        updatedManifest: SyncManifest?,
        discoveredFolderIDs: Set<String>?,
        migratedLegacyManifestURL: URL?,
        generation: UInt64,
        authGeneration: UInt64
    ) {
        isSyncing = false
        syncTask = nil
        // Never publish progress, manifest, or Drive cursor from an obsolete folder pair or account session.
        guard generation == configurationGeneration && authGeneration == auth.sessionGeneration else {
            pendingLocalChanges = false
            let skipFollowUp = lastApplySkippedInitialSync
            lastApplySkippedInitialSync = false
            if !isEnabled {
                health = .off
            } else if !auth.isSignedIn {
                stopWatching()
                lastSummary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Google Drive sign-in expired. Sign in again.")
                health = .warning("Sign in needed")
            } else if isWatching {
                retryPending = true
                health = .active(activeConfig.dryRun ? "Test mode" : "Watching")
                if !skipFollowUp {
                    scheduleDebouncedSync(bypassSuppression: true)
                }
            }
            return
        }
        var summary = result
        // URLSession can report cancellation as an error other than CancellationError.
        if Task.isCancelled {
            summary.markCancelled()
        }
        let wasCancelled = summary.wasCancelled
        let configMatches = activeConfig.googleDriveFolderID == cfg.googleDriveFolderID
            && activeConfig.iCloudDrivePath == cfg.iCloudDrivePath
        let rulesMatch = configMatches
            && activeConfig.direction == cfg.direction
            && activeConfig.excludePatterns == cfg.excludePatterns
            && activeConfig.moveConflictsAside == cfg.moveConflictsAside

        // Persist baseline manifest after any non-dry-run sync matching current config (including completed entries before cancel).
        var manifestSaved = true
        if !cfg.dryRun,
           (summary.abortedMessage == nil || wasCancelled),
           auth.isSignedIn,
           configMatches,
           let updatedManifest {
            do {
                let primaryURL = Self.manifestURL(for: cfg, accountKey: accountKey)
                try updatedManifest.save(
                    to: primaryURL,
                    writer: ConfigStore.writeFileAtomically
                )
                if !wasCancelled,
                   summary.abortedMessage == nil,
                   let legacyURL = migratedLegacyManifestURL,
                   legacyURL != primaryURL {
                    try? FileManager.default.removeItem(at: legacyURL)
                }
            } catch {
                manifestSaved = false
                if !wasCancelled {
                    summary.errors += 1
                }
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not save sync baseline manifest: \(error.localizedDescription)")
            }
        }
        // Cache watched Drive folder and tracked file IDs so Changes API polling skips unrelated Drive edits.
        if !cfg.dryRun,
           summary.abortedMessage == nil,
           manifestSaved,
           auth.isSignedIn,
           configMatches,
           let discoveredFolderIDs {
            lastKnownRootFolderID = cfg.googleDriveFolderID
            lastKnownFolderIDs = discoveredFolderIDs
            lastKnownFileIDs = Set(updatedManifest?.entries.values.map(\.remoteID) ?? [])
        }
        // Only persist the pre-sync token when a real (non-dry-run) sync completed cleanly (including manifest save) for the exact same config/rules.
        if !cfg.dryRun,
           summary.abortedMessage == nil,
           summary.errors == 0,
           manifestSaved,
           auth.isSignedIn,
           rulesMatch,
           let preSyncToken {
            activeConfig.lastChangePageToken = preSyncToken
            onChangePageTokenUpdate?(preSyncToken)
        }

        lastSummary = summary
        // A dry run or cancelled run never clears a pending real retry; failed real runs retry on the regular poll.
        if !cfg.dryRun && !wasCancelled {
            retryPending = (summary.abortedMessage != nil || summary.errors > 0)
        }

        if !auth.isSignedIn {
            stopWatching()
            health = .warning("Sign in needed")
        } else if !wasCancelled && (summary.abortedMessage != nil || summary.errors > 0) {
            health = .warning(summary.abortedMessage != nil ? "Needs attention" : "Sync errors")
        } else if isEnabled {
            health = isWatching ? .active(activeConfig.dryRun ? "Test mode" : "Watching") : .idle
        } else {
            health = .off
        }
        OrbitLogger.shared.log(summary.errors > 0 ? .warning : .info, category: "Cloud Sync", summary.compactDescription)
        let needsAnotherPass = pendingLocalChanges && isEnabled && isWatching && auth.isSignedIn && !wasCancelled
        if needsAnotherPass || wasCancelled || !isEnabled || !auth.isSignedIn {
            pendingLocalChanges = false
        }
        if needsAnotherPass { scheduleDebouncedSync(bypassSuppression: false) }
    }

    private func startWatching(path: String, excludes: [String]) {
        let resolvedPath = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path
        let currentWatcherGen = watcherGeneration
        let box = WeakCloudSyncBox(self, rootPath: resolvedPath, excludes: excludes, watcherGeneration: currentWatcherGen)
        let retainedPointer = Unmanaged.passRetained(box).toOpaque()
        var context = FSEventStreamContext(
            version: 0,
            info: retainedPointer,
            retain: nil,
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<WeakCloudSyncBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }
            let box = Unmanaged<WeakCloudSyncBox>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            var shouldSync = false
            var rootChanged = false
            let rescanFlags = FSEventStreamEventFlags(
                kFSEventStreamEventFlagMustScanSubDirs
                    | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped
                    | kFSEventStreamEventFlagEventIdsWrapped
            )
            let rootFlags = FSEventStreamEventFlags(
                kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount
            )
            let count = min(numEvents, paths.count)
            for i in 0..<count {
                let flag = eventFlags[i]
                if (flag & rootFlags) != 0 {
                    rootChanged = true
                    shouldSync = true
                    break
                }
                if !shouldSync {
                    if (flag & rescanFlags) != 0 || !box.shouldIgnore(fullPath: paths[i]) {
                        shouldSync = true
                    }
                }
            }
            guard shouldSync else { return }
            let eventWatcherGen = box.watcherGeneration
            Task { @MainActor in
                guard let service = box.service, service.watcherGeneration == eventWatcherGen else { return }
                if rootChanged {
                    OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Watched iCloud Drive folder moved or changed; reconnecting watcher")
                    service.stopEventStreamOnly()
                    if service.isEnabled && service.auth.isSignedIn && CloudSyncService.isValidDirectory(atPath: service.activeConfig.iCloudDrivePath) {
                        service.startWatching(path: service.activeConfig.iCloudDrivePath, excludes: service.activeConfig.excludePatterns)
                        if !service.isWatching {
                            service.cancelPollTimer()
                            service.health = .warning("Watch failed")
                            return
                        }
                    } else {
                        let invalidPath = service.activeConfig.iCloudDrivePath
                        let displayName = invalidPath.isEmpty ? "" : DriveHelpers.friendlyICloudDisplayName(for: invalidPath)
                        service.applyICloudMetadata(path: invalidPath, valid: false, isAll: false, displayName: displayName)
                        service.cancelPollTimer()
                        service.health = service.auth.isSignedIn ? .warning("Choose iCloud folder") : .warning("Sign in needed")
                        return
                    }
                }
                service.scheduleDebouncedSync()
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [resolvedPath] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            flags
        ) else {
            Unmanaged<WeakCloudSyncBox>.fromOpaque(retainedPointer).release()
            OrbitLogger.shared.log(.error, category: "Cloud Sync", "Could not watch iCloud Drive folder")
            return
        }

        FSEventStreamSetDispatchQueue(stream, fsEventsQueue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            OrbitLogger.shared.log(.error, category: "Cloud Sync", "Could not start watching iCloud Drive folder")
            return
        }
        eventStream = stream
        isWatching = true
        watchedPath = path
        watchedExcludes = excludes
    }

    private func scheduleDebouncedSync(bypassSuppression: Bool = false) {
        guard isWatching && isEnabled else { return }
        if isSyncing {
            pendingLocalChanges = true
            return
        }
        let baseDelay = Double(min(max(2, activeConfig.debounceSeconds), 300))
        let delay: Double
        if !bypassSuppression, let until = suppressLocalEventsUntil {
            let now = ContinuousClock.now
            if now < until {
                // Defer instead of dropping so genuine user edits arriving right after a sync are never lost.
                let components = now.duration(to: until).components
                let remaining = Double(components.seconds) + Double(components.attoseconds) / 1e18
                delay = max(baseDelay, remaining + 0.5)
            } else {
                delay = baseDelay
            }
        } else {
            delay = baseDelay
        }
        let generation = configurationGeneration
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            guard self.isWatching && self.isEnabled && self.configurationGeneration == generation else { return }
            await self.syncNow()
        }
    }

    // MARK: - API ↔ Local Delta Sync

    private struct LocalFileMeta {
        let relativePath: String
        let url: URL
        let modificationDate: Date
        let size: Int64
        let snapshot: SyncFileSnapshot
    }

    private struct ScanResult {
        let files: [String: LocalFileMeta]
        let directories: Set<String>
        let evictedPaths: Set<String>
        let hadError: Bool
        let cancelled: Bool
    }

    private nonisolated static func cloneOrCopyItem(
        from source: URL,
        to destination: URL,
        expectedSnapshot: SyncFileSnapshot
    ) throws {
        let srcFD = Darwin.open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard srcFD >= 0 else {
            if errno == ELOOP { throw GoogleDriveAPIError.unsafePath(source.lastPathComponent) }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { Darwin.close(srcFD) }
        var srcSt = stat()
        guard fstat(srcFD, &srcSt) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        guard (srcSt.st_mode & S_IFMT) == S_IFREG else {
            throw GoogleDriveAPIError.unsafePath(source.lastPathComponent)
        }
        guard (srcSt.st_flags & UInt32(SF_DATALESS)) == 0 else {
            throw GoogleDriveAPIError.localFileChanged
        }
        let srcModified = Date(timeIntervalSince1970: TimeInterval(srcSt.st_mtimespec.tv_sec) + TimeInterval(srcSt.st_mtimespec.tv_nsec) / 1_000_000_000.0)
        guard srcSt.st_size >= 0,
              UInt64(srcSt.st_size) == expectedSnapshot.size,
              srcSt.st_ino == expectedSnapshot.inode,
              UInt64(bitPattern: Int64(srcSt.st_dev)) == expectedSnapshot.device,
              abs(srcModified.timeIntervalSince(expectedSnapshot.modified)) < 0.001 else {
            throw GoogleDriveAPIError.localFileChanged
        }

        if Darwin.fclonefileat(srcFD, AT_FDCWD, destination.path, 0) == 0 {
            return
        }
        let cloneErr = errno
        if cloneErr == EEXIST {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(cloneErr))
        }

        let mode = mode_t(srcSt.st_mode & 0o777)
        let dstFD = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard dstFD >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var copyError: Int32?
        while true {
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(srcFD, raw.baseAddress, raw.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                copyError = errno
                break
            }
            if n == 0 { break }
            var written = 0
            while written < n {
                let w = buffer.withUnsafeBytes { raw in
                    Darwin.write(dstFD, raw.baseAddress!.advanced(by: written), n - written)
                }
                if w < 0 {
                    if errno == EINTR { continue }
                    copyError = errno
                    break
                }
                written += w
            }
            if copyError != nil { break }
        }
        let closeErr = Darwin.close(dstFD) == 0 ? nil : errno
        if let err = copyError ?? closeErr {
            _ = Darwin.unlink(destination.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
        try? FileManager.default.setAttributes([.modificationDate: expectedSnapshot.modified], ofItemAtPath: destination.path)
    }

    private nonisolated static func performAPISync(
        config: CloudSyncConfig,
        accountEmail: String?,
        accountID: String?,
        tokenProvider: @escaping GoogleDriveClient.TokenProvider,
        tokenRefresher: @escaping GoogleDriveClient.TokenRefresher
    ) async -> (SyncSummary, [String], SyncManifest?, Set<String>?, URL?) {
        var summary = SyncSummary(wasDryRun: config.dryRun)
        var logs: [String] = []
        let localRoot = URL(fileURLWithPath: config.iCloudDrivePath, isDirectory: true)
        let resolvedLocalPath = localRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let remoteRootID = config.googleDriveFolderID.isEmpty ? "root" : config.googleDriveFolderID
        let normalizedID = (accountID?.isEmpty == false) ? accountID : nil
        let normalizedEmail = (accountEmail?.isEmpty == false) ? accountEmail : nil
        let accountKey = normalizedAccountKey(accountID: normalizedID, accountEmail: normalizedEmail)
        if accountKey == nil {
            logs.append("Google Drive account identity was unavailable; sync baseline is scoped only to this folder pair until identity loads.")
        }

        let manifestPath = manifestURL(for: config, accountKey: accountKey)
        var migratedLegacyManifestURL: URL?
        let loadedManifestResult: SyncManifestLoadResult = {
            let primary = SyncManifest.load(
                from: manifestPath,
                expectedRootFolderID: remoteRootID,
                expectedLocalRootPath: resolvedLocalPath,
                expectedAccountID: normalizedID,
                expectedAccountEmail: normalizedEmail
            )
            if case .missing = primary,
               let normalizedID,
               let emailKey = normalizedEmail?.lowercased(), emailKey != normalizedID {
                let legacyURL = manifestURL(for: config, accountKey: emailKey)
                let legacy = SyncManifest.load(
                    from: legacyURL,
                    expectedRootFolderID: remoteRootID,
                    expectedLocalRootPath: resolvedLocalPath,
                    expectedAccountID: normalizedID,
                    expectedAccountEmail: normalizedEmail
                )
                switch legacy {
                case .loaded(let migrated):
                    migratedLegacyManifestURL = legacyURL
                    return .loaded(migrated)
                case .unsupportedVersion:
                    return legacy
                case .missing, .corrupt:
                    break
                }
            }
            return primary
        }()
        let baselineManifest: SyncManifest
        switch loadedManifestResult {
        case .loaded(let existing):
            baselineManifest = existing
        case .missing:
            baselineManifest = SyncManifest(rootFolderID: remoteRootID, localRootPath: resolvedLocalPath, accountEmail: normalizedEmail, accountID: normalizedID)
        case .unsupportedVersion(let ver):
            summary.abortedMessage = "Sync baseline manifest uses a newer format (version \(ver)); update Orbit before syncing."
            return (summary, logs, nil, nil, nil)
        case .corrupt(let error, let backupURL):
            let backupNote = backupURL.map { " (backed up to \($0.lastPathComponent))" } ?? ""
            logs.append("Sync baseline manifest could not be read\(backupNote); rebuilding safely: \(error.localizedDescription)")
            baselineManifest = SyncManifest(rootFolderID: remoteRootID, localRootPath: resolvedLocalPath, accountEmail: normalizedEmail, accountID: normalizedID)
        }
        var nextEntries: [String: SyncManifestEntry] = [:]

        func makePartialCancelManifest() -> SyncManifest? {
            guard !config.dryRun, !nextEntries.isEmpty else { return nil }
            var merged = baselineManifest.entries
            for (k, v) in nextEntries { merged[k] = v }
            return SyncManifest(
                rootFolderID: remoteRootID,
                localRootPath: resolvedLocalPath,
                accountEmail: normalizedEmail,
                accountID: normalizedID,
                updatedAt: Date(),
                entries: merged
            )
        }

        let localScan = scanLocalDirectory(root: localRoot, excludes: config.excludePatterns)
        if localScan.cancelled {
            summary.markCancelled()
            return (summary, logs, nil, nil, nil)
        }
        if localScan.hadError {
            summary.abortedMessage = "Skipped sync because the iCloud Drive folder couldn't be read. Check Files and Folders permission in System Settings."
            return (summary, logs, nil, nil, nil)
        }

        let remoteFiles: [String: RemoteDriveFile]
        let nativePaths: Set<String>
        let folderCache: [String: String]
        do {
            let tree = try await GoogleDriveClient.listTree(
                rootFolderID: remoteRootID,
                accessToken: tokenProvider(),
                tokenProvider: tokenProvider,
                tokenRefresher: tokenRefresher,
                shouldExclude: { name in
                    SyncRules.shouldExclude(name: name, patterns: config.excludePatterns) || SyncRules.isConflictCopy(name: name)
                }
            )
            remoteFiles = tree.files
            folderCache = tree.folderIDs
            nativePaths = tree.nativePaths
        } catch {
            if GoogleDriveClient.isCancellationError(error) {
                summary.markCancelled()
                return (summary, logs, nil, nil, nil)
            }
            summary.abortedMessage = error.localizedDescription
            return (summary, logs, nil, nil, nil)
        }
        let resolvedRemoteRootID = folderCache[""] ?? remoteRootID

        if Task.isCancelled {
            summary.markCancelled()
            return (summary, logs, nil, nil, nil)
        }

        var canonicalMemo: [String: String] = [:]
        func canonical(_ path: String) -> String {
            if let cached = canonicalMemo[path] { return cached }
            let computed = DriveHelpers.canonicalPath(path)
            canonicalMemo[path] = computed
            return computed
        }

        let localFiles = localScan.files
        let evictedPaths = localScan.evictedPaths
        let evictedCanonical = Set(evictedPaths.map(canonical))

        // Only intra-side collisions or file/folder/native-doc type clashes abort sync.
        // Cross-side NFC/NFD or case-only spelling differences reconcile cleanly via canonical keys.
        let nonRootRemoteFolders = folderCache.keys.filter { !$0.isEmpty }
        let localPaths = Set(localFiles.keys).union(localScan.directories).union(evictedPaths)
        let remotePaths = Set(remoteFiles.keys).union(nonRootRemoteFolders).union(nativePaths)
        let remoteFolderCanonical = Set(nonRootRemoteFolders.map(canonical))
        let remoteFileCanonical = Set(remoteFiles.keys.map(canonical))
        let nativeCanonical = Set(nativePaths.map(canonical))
        let localDirCanonical = Set(localScan.directories.map(canonical))
        let localFileCanonical = Set(localFiles.keys.map(canonical))
        let localAllCanonical = Set(localPaths.map(canonical))

        var remoteByCanonical: [String: String] = [:]
        var conflicts: [String] = []
        for path in remotePaths.sorted() {
            let key = canonical(path)
            if let existing = remoteByCanonical[key], existing != path {
                if !nativePaths.contains(existing) || !nativePaths.contains(path) {
                    conflicts.append(path)
                }
            } else {
                remoteByCanonical[key] = path
            }
        }
        var localByCanonical: [String: String] = [:]
        for path in localPaths.sorted() {
            let key = canonical(path)
            if let existing = localByCanonical[key], existing != path {
                conflicts.append(path)
            } else {
                localByCanonical[key] = path
            }
        }
        for key in localFileCanonical.intersection(remoteFolderCanonical).sorted() {
            conflicts.append(localByCanonical[key] ?? remoteByCanonical[key] ?? key)
        }
        for key in localDirCanonical.intersection(remoteFileCanonical).sorted() {
            conflicts.append(localByCanonical[key] ?? remoteByCanonical[key] ?? key)
        }
        for key in localAllCanonical.intersection(nativeCanonical).sorted() {
            conflicts.append(localByCanonical[key] ?? remoteByCanonical[key] ?? key)
        }
        if !conflicts.isEmpty {
            let uniqueConflicts = Array(Set(conflicts)).sorted()
            let preview = uniqueConflicts.prefix(3).joined(separator: ", ")
            let suffix = uniqueConflicts.count > 3 ? " (and \(uniqueConflicts.count - 3) more)" : ""
            summary.abortedMessage = "Conflicting names or file types: \(preview)\(suffix). Rename them before syncing."
            return (summary, logs, nil, nil, nil)
        }

        var canonicalFolderCache: [String: String] = [:]
        for (path, folderID) in folderCache {
            canonicalFolderCache[path.isEmpty ? "" : canonical(path)] = folderID
        }

        var localFilesByCanonical: [String: LocalFileMeta] = [:]
        for (path, meta) in localFiles {
            localFilesByCanonical[canonical(path)] = meta
        }
        var remoteFilesByCanonical: [String: RemoteDriveFile] = [:]
        for (path, file) in remoteFiles {
            remoteFilesByCanonical[canonical(path)] = file
        }

        let allCanonicalKeys = Set(localFilesByCanonical.keys).union(remoteFilesByCanonical.keys)
        let fm = FileManager.default

        func isUnderProtectedPath(_ path: String) -> Bool {
            var current = canonical(path)
            while !current.isEmpty {
                if evictedCanonical.contains(current) { return true }
                current = relativeParent(of: current)
            }
            return false
        }

        func isProvablyPreCommitUploadError(_ error: Error) -> Bool {
            let inner: Error
            if let uploadErr = error as? DriveUploadError {
                if !uploadErr.didAttemptBody { return true }
                inner = uploadErr.underlying
            } else {
                inner = error
            }
            guard let apiErr = inner as? GoogleDriveAPIError else { return false }
            switch apiErr {
            case .localFileChanged, .remoteFileChanged, .unsafePath:
                return true
            case .httpError(let code, _):
                // Exclude 403 rate limits, 408 timeout, 410 expired-after-commit, and 429 throttle.
                return code == 400 || code == 401 || code == 404 || code == 413 || code == 415 || code == 422
            default:
                return false
            }
        }

        // Keep baseline entries for protected (evicted/package) paths so they are never lost across passes.
        for (canonicalKey, entry) in baselineManifest.entries where isUnderProtectedPath(entry.relativePath) {
            nextEntries[canonicalKey] = entry
        }

        for canonicalKey in allCanonicalKeys.sorted() {
            if Task.isCancelled {
                summary.markCancelled()
                break
            }

            let local = localFilesByCanonical[canonicalKey]
            let remote = remoteFilesByCanonical[canonicalKey]
            let key = local?.relativePath ?? remote?.relativePath ?? canonicalKey
            let baseline = baselineManifest.entries[canonicalKey]

            // Never delete or overwrite evicted/outdated iCloud Drive placeholders or macOS package bundles.
            if isUnderProtectedPath(key) || (remote.map { isUnderProtectedPath($0.relativePath) } ?? false) {
                if let baseline { nextEntries[canonicalKey] = baseline }
                summary.skippedCount += 1
                continue
            }

            switch (remote, local) {
            case let (r?, nil):
                if config.direction == .iCloudToGoogle {
                    if let baseline { nextEntries[canonicalKey] = baseline }
                    summary.skippedCount += 1
                    continue
                }
                guard let dest = DriveHelpers.resolveSafeChildURL(root: localRoot, relativePath: key) else {
                    if let baseline { nextEntries[canonicalKey] = baseline }
                    summary.errors += 1
                    logs.append("Blocked unsafe destination path: \(key)")
                    continue
                }
                if let attrs = try? fm.attributesOfItem(atPath: dest.path),
                   attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                    if let baseline { nextEntries[canonicalKey] = baseline }
                    summary.skippedCount += 1
                    logs.append("Skipped download over local symlink: \(key)")
                    continue
                }
                if config.dryRun {
                    summary.copiedToICloud += 1
                } else {
                    do {
                        let actualLocalMod = try await GoogleDriveClient.downloadFile(
                            id: r.id,
                            to: dest,
                            rootURL: localRoot,
                            modifiedTime: r.modifiedTime,
                            accessToken: tokenProvider(),
                            tokenRefresher: tokenRefresher,
                            expectedSize: r.size,
                            expectedMD5: r.md5Checksum
                        )
                        summary.copiedToICloud += 1
                        nextEntries[canonicalKey] = SyncManifestEntry(
                            relativePath: key,
                            remoteID: r.id,
                            remoteModified: r.modifiedTime,
                            remoteSize: r.size,
                            remoteMD5: r.md5Checksum,
                            localModified: actualLocalMod,
                            localSize: r.size
                        )
                    } catch {
                        if GoogleDriveClient.isCancellationError(error) {
                            summary.markCancelled()
                            return (summary, logs, makePartialCancelManifest(), nil, nil)
                        }
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Download failed for \(key): \(error.localizedDescription)")
                    }
                }

            case let (nil, l?):
                if config.direction == .googleToICloud {
                    if let baseline { nextEntries[canonicalKey] = baseline }
                    summary.skippedCount += 1
                    continue
                }
                if config.dryRun {
                    summary.copiedToGoogle += 1
                } else {
                    do {
                        let parentID = try await GoogleDriveClient.ensureFolderPath(
                            relativeParent(of: key),
                            rootFolderID: resolvedRemoteRootID,
                            canonicalFolderCache: &canonicalFolderCache,
                            accessToken: tokenProvider(),
                            tokenProvider: tokenProvider,
                            tokenRefresher: tokenRefresher
                        )
                        let uploaded = try await uploadSafely(
                            local: l,
                            parentID: parentID,
                            existingFileID: nil,
                            expectedRemoteModified: nil,
                            tokenProvider: tokenProvider,
                            tokenRefresher: tokenRefresher,
                            logs: &logs
                        )
                        summary.copiedToGoogle += 1
                        if let remoteID = uploaded.id {
                            let mod = uploaded.modifiedTime ?? l.modificationDate
                            nextEntries[canonicalKey] = SyncManifestEntry(
                                relativePath: key,
                                remoteID: remoteID,
                                remoteModified: mod,
                                remoteSize: uploaded.size ?? l.size,
                                remoteMD5: uploaded.md5Checksum,
                                localModified: uploaded.alignedLocalModified ?? l.modificationDate,
                                localSize: l.size
                            )
                        }
                    } catch {
                        if GoogleDriveClient.isCancellationError(error) {
                            summary.markCancelled()
                            return (summary, logs, makePartialCancelManifest(), nil, nil)
                        }
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Upload failed for \(key): \(error.localizedDescription)")
                    }
                }

            case let (r?, l?):
                let localChanged = baseline.map { !SyncManifest.localMatchesBaseline(size: l.size, modified: l.modificationDate, baseline: $0) }
                let remoteChanged = baseline.map { !SyncManifest.remoteMatchesBaseline(id: r.id, size: r.size, modified: r.modifiedTime, md5: r.md5Checksum, baseline: $0) }

                // Skip MD5 disk reads completely when both sides still match the baseline manifest.
                if localChanged == false && remoteChanged == false {
                    if let baseline { nextEntries[canonicalKey] = baseline }
                    continue
                }

                let timeDelta = r.modifiedTime.timeIntervalSince(l.modificationDate)
                let computedLocalMD5: String?
                let md5Matches: Bool?
                if r.size == l.size, let remoteMD5 = r.md5Checksum, !remoteMD5.isEmpty {
                    if isDatalessItem(atPath: l.url.path) {
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.skippedCount += 1
                        logs.append("Skipped \(key) because iCloud Drive evicted it before checksum verification")
                        continue
                    }
                    let localMD5 = GoogleDriveClient.computeMD5(of: l.url)
                    if Task.isCancelled {
                        summary.markCancelled()
                        return (summary, logs, makePartialCancelManifest(), nil, nil)
                    }
                    if localMD5 == nil {
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Could not read checksum for \(key); skipped to avoid saving an unverified sync baseline")
                        continue
                    }
                    computedLocalMD5 = localMD5
                    md5Matches = localMD5.map { $0.caseInsensitiveCompare(remoteMD5) == .orderedSame }
                } else {
                    computedLocalMD5 = nil
                    md5Matches = nil
                }

                let action = SyncManifest.classify(
                    localChangedFromBaseline: localChanged,
                    remoteChangedFromBaseline: remoteChanged,
                    sameSize: r.size == l.size,
                    timeDelta: timeDelta,
                    md5Matches: md5Matches,
                    direction: config.direction.manifestDirection,
                    moveConflictsAside: config.moveConflictsAside
                )

                switch action {
                case .noChange:
                    if !config.dryRun {
                        nextEntries[canonicalKey] = SyncManifestEntry(
                            relativePath: key,
                            remoteID: r.id,
                            remoteModified: r.modifiedTime,
                            remoteSize: r.size,
                            remoteMD5: r.md5Checksum,
                            localModified: l.modificationDate,
                            localSize: l.size
                        )
                    }
                    continue

                case .conflict(let remoteWins):
                    if config.dryRun {
                        summary.conflictsPreserved += 1
                        if remoteWins { summary.copiedToICloud += 1 } else { summary.copiedToGoogle += 1 }
                        continue
                    }
                    let existingNames: Set<String>
                    do {
                        existingNames = Set(try fm.contentsOfDirectory(atPath: l.url.deletingLastPathComponent().path))
                    } catch {
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Could not list folder contents for conflict copy naming (\(key)): \(error.localizedDescription)")
                        continue
                    }
                    let conflictURL = SyncRules.conflictCopyURL(for: l.url, existingNames: existingNames)
                    do {
                        if remoteWins {
                            try GoogleDriveClient.verifyNoSymlinkAncestors(of: conflictURL, within: localRoot)
                            try cloneOrCopyItem(from: l.url, to: conflictURL, expectedSnapshot: l.snapshot)
                        } else {
                            _ = try await GoogleDriveClient.downloadFile(
                                id: r.id,
                                to: conflictURL,
                                rootURL: localRoot,
                                modifiedTime: r.modifiedTime,
                                accessToken: tokenProvider(),
                                tokenRefresher: tokenRefresher,
                                expectedSize: r.size,
                                expectedMD5: r.md5Checksum
                            )
                        }
                        summary.conflictsPreserved += 1
                    } catch {
                        if GoogleDriveClient.isCancellationError(error) {
                            summary.markCancelled()
                            return (summary, logs, makePartialCancelManifest(), nil, nil)
                        }
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Conflict backup failed for \(key): \(error.localizedDescription)")
                        continue
                    }
                    if remoteWins {
                        do {
                            let actualLocalMod = try await GoogleDriveClient.downloadFile(
                                id: r.id,
                                to: l.url,
                                rootURL: localRoot,
                                modifiedTime: r.modifiedTime,
                                accessToken: tokenProvider(),
                                tokenRefresher: tokenRefresher,
                                expectedLocal: l.snapshot,
                                expectedSize: r.size,
                                expectedMD5: r.md5Checksum
                            )
                            summary.copiedToICloud += 1
                            nextEntries[canonicalKey] = SyncManifestEntry(
                                relativePath: key,
                                remoteID: r.id,
                                remoteModified: r.modifiedTime,
                                remoteSize: r.size,
                                remoteMD5: r.md5Checksum,
                                localModified: actualLocalMod,
                                localSize: r.size
                            )
                        } catch {
                            // Remove the freshly created backup so persistent retries never accumulate duplicate conflict files.
                            if (try? fm.removeItem(at: conflictURL)) != nil {
                                summary.conflictsPreserved = max(0, summary.conflictsPreserved - 1)
                            }
                            if GoogleDriveClient.isCancellationError(error) {
                                summary.markCancelled()
                                return (summary, logs, makePartialCancelManifest(), nil, nil)
                            }
                            if let baseline { nextEntries[canonicalKey] = baseline }
                            summary.errors += 1
                            logs.append("Download failed for \(key): \(error.localizedDescription)")
                        }
                    } else {
                        do {
                            let uploaded = try await uploadSafely(
                                local: l,
                                parentID: r.parentID,
                                existingFileID: r.id,
                                existingRemoteName: r.name,
                                expectedRemoteModified: r.modifiedTime,
                                expectedRemoteSize: r.size,
                                expectedRemoteMD5: r.md5Checksum,
                                tokenProvider: tokenProvider,
                                tokenRefresher: tokenRefresher,
                                logs: &logs
                            )
                            summary.copiedToGoogle += 1
                            let mod = uploaded.modifiedTime ?? l.modificationDate
                            nextEntries[canonicalKey] = SyncManifestEntry(
                                relativePath: key,
                                remoteID: uploaded.id ?? r.id,
                                remoteModified: mod,
                                remoteSize: uploaded.size ?? l.size,
                                remoteMD5: uploaded.md5Checksum ?? computedLocalMD5,
                                localModified: uploaded.alignedLocalModified ?? l.modificationDate,
                                localSize: l.size
                            )
                        } catch {
                            // Preserve the remote conflict backup unless failure was provably before Drive committed.
                            if isProvablyPreCommitUploadError(error),
                               (try? fm.removeItem(at: conflictURL)) != nil {
                                summary.conflictsPreserved = max(0, summary.conflictsPreserved - 1)
                            }
                            if GoogleDriveClient.isCancellationError(error) {
                                summary.markCancelled()
                                return (summary, logs, makePartialCancelManifest(), nil, nil)
                            }
                            if let baseline { nextEntries[canonicalKey] = baseline }
                            summary.errors += 1
                            logs.append("Upload failed for \(key): \(error.localizedDescription)")
                        }
                    }

                case .download:
                    if config.dryRun {
                        summary.copiedToICloud += 1
                        continue
                    }
                    do {
                        let actualLocalMod = try await GoogleDriveClient.downloadFile(
                            id: r.id,
                            to: l.url,
                            rootURL: localRoot,
                            modifiedTime: r.modifiedTime,
                            accessToken: tokenProvider(),
                            tokenRefresher: tokenRefresher,
                            expectedLocal: l.snapshot,
                            expectedSize: r.size,
                            expectedMD5: r.md5Checksum
                        )
                        summary.copiedToICloud += 1
                        nextEntries[canonicalKey] = SyncManifestEntry(
                            relativePath: key,
                            remoteID: r.id,
                            remoteModified: r.modifiedTime,
                            remoteSize: r.size,
                            remoteMD5: r.md5Checksum,
                            localModified: actualLocalMod,
                            localSize: r.size
                        )
                    } catch {
                        if GoogleDriveClient.isCancellationError(error) {
                            summary.markCancelled()
                            return (summary, logs, makePartialCancelManifest(), nil, nil)
                        }
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Download failed for \(key): \(error.localizedDescription)")
                    }

                case .upload:
                    if config.dryRun {
                        summary.copiedToGoogle += 1
                        continue
                    }
                    do {
                        let uploaded = try await uploadSafely(
                            local: l,
                            parentID: r.parentID,
                            existingFileID: r.id,
                            existingRemoteName: r.name,
                            expectedRemoteModified: r.modifiedTime,
                            expectedRemoteSize: r.size,
                            expectedRemoteMD5: r.md5Checksum,
                            tokenProvider: tokenProvider,
                            tokenRefresher: tokenRefresher,
                            logs: &logs
                        )
                        summary.copiedToGoogle += 1
                        let mod = uploaded.modifiedTime ?? l.modificationDate
                        nextEntries[canonicalKey] = SyncManifestEntry(
                            relativePath: key,
                            remoteID: uploaded.id ?? r.id,
                            remoteModified: mod,
                            remoteSize: uploaded.size ?? l.size,
                            remoteMD5: uploaded.md5Checksum ?? computedLocalMD5,
                            localModified: uploaded.alignedLocalModified ?? l.modificationDate,
                            localSize: l.size
                        )
                    } catch {
                        if GoogleDriveClient.isCancellationError(error) {
                            summary.markCancelled()
                            return (summary, logs, makePartialCancelManifest(), nil, nil)
                        }
                        if let baseline { nextEntries[canonicalKey] = baseline }
                        summary.errors += 1
                        logs.append("Upload failed for \(key): \(error.localizedDescription)")
                    }
                }

            case (nil, nil):
                break
            }
        }

        let updatedManifest: SyncManifest?
        let outFolders: Set<String>?
        if !config.dryRun {
            if summary.abortedMessage == nil {
                updatedManifest = SyncManifest(
                    rootFolderID: remoteRootID,
                    localRootPath: resolvedLocalPath,
                    accountEmail: normalizedEmail,
                    accountID: normalizedID,
                    updatedAt: Date(),
                    entries: nextEntries
                )
                outFolders = Set(canonicalFolderCache.values)
            } else if summary.wasCancelled {
                updatedManifest = makePartialCancelManifest()
                outFolders = nil
            } else {
                updatedManifest = nil
                outFolders = nil
            }
        } else {
            updatedManifest = nil
            outFolders = nil
        }

        return (summary, logs, updatedManifest, outFolders, migratedLegacyManifestURL)
    }

    private nonisolated static func uploadSafely(
        local: LocalFileMeta,
        parentID: String,
        existingFileID: String?,
        existingRemoteName: String? = nil,
        expectedRemoteModified: Date?,
        expectedRemoteSize: Int64? = nil,
        expectedRemoteMD5: String? = nil,
        tokenProvider: @escaping GoogleDriveClient.TokenProvider,
        tokenRefresher: @escaping GoogleDriveClient.TokenRefresher,
        logs: inout [String]
    ) async throws -> (id: String?, modifiedTime: Date?, md5Checksum: String?, size: Int64?, alignedLocalModified: Date?) {
        let fm = FileManager.default
        let tempDirectory = fm.temporaryDirectory.appendingPathComponent("Orbit-" + UUID().uuidString, isDirectory: true)
        let staged = tempDirectory.appendingPathComponent("upload")
        var didCreateTemp = false
        defer {
            if didCreateTemp { try? fm.removeItem(at: tempDirectory) }
        }
        do {
            try Task.checkCancellation()
            try fm.createDirectory(at: tempDirectory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            didCreateTemp = true
            try cloneOrCopyItem(from: local.url, to: staged, expectedSnapshot: local.snapshot)
            try Task.checkCancellation()
        } catch let uploadErr as DriveUploadError {
            throw uploadErr
        } catch {
            throw DriveUploadError(underlying: error, didAttemptBody: false)
        }
        let uploaded = try await GoogleDriveClient.uploadFile(
            localURL: staged,
            name: local.url.lastPathComponent,
            parentID: parentID,
            existingFileID: existingFileID,
            expectedRemoteName: existingRemoteName,
            expectedRemoteModified: expectedRemoteModified,
            expectedRemoteSize: expectedRemoteSize,
            expectedRemoteMD5: expectedRemoteMD5,
            modifiedTime: local.modificationDate,
            accessToken: tokenProvider(),
            tokenProvider: tokenProvider,
            tokenRefresher: tokenRefresher
        )
        let localStillMatches = ((try? SyncFileSnapshot.capture(local.url)) ?? nil) == local.snapshot
        var alignedLocalModified: Date?
        if localStillMatches {
            if let serverMtime = uploaded.modifiedTime {
                do {
                    try fm.setAttributes([.modificationDate: serverMtime], ofItemAtPath: local.url.path)
                    alignedLocalModified = serverMtime
                } catch {
                    logs.append("Could not align timestamp for \(local.relativePath): \(error.localizedDescription)")
                }
            }
        } else {
            logs.append("\(local.relativePath) changed locally after upload finished; the newer local edit will upload next pass.")
        }
        return (uploaded.id, uploaded.modifiedTime, uploaded.md5Checksum, uploaded.size, alignedLocalModified)
    }

    private nonisolated static func relativeParent(of relativePath: String) -> String {
        guard let lastSlash = relativePath.lastIndex(of: "/") else { return "" }
        return String(relativePath[..<lastSlash])
    }

    private nonisolated static func isDatalessItem(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_flags & UInt32(SF_DATALESS)) != 0
    }

    private nonisolated static func scanLocalDirectory(root: URL, excludes: [String]) -> ScanResult {
        var result: [String: LocalFileMeta] = [:]
        var directories: Set<String> = []
        var evictedPaths: Set<String> = []
        var hadError = false
        let fm = FileManager.default
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = rootResolved.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemHasUnresolvedConflictsKey
        ]
        let keySet = Set(keys)
        guard let enumerator = fm.enumerator(
            at: rootResolved,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, error in
                if !DriveHelpers.isNotFoundError(error) {
                    hadError = true
                    return false
                }
                return true
            }
        ) else {
            return ScanResult(files: [:], directories: [], evictedPaths: [], hadError: true, cancelled: Task.isCancelled)
        }

        for case let fileURL as URL in enumerator {
            if Task.isCancelled {
                return ScanResult(files: [:], directories: [], evictedPaths: [], hadError: false, cancelled: true)
            }
            let name = fileURL.lastPathComponent
            // Protect evicted legacy `.name.icloud` targets from being downloaded alongside their placeholder.
            if name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > 8 {
                let placeholderPath = fileURL.standardizedFileURL.path
                if placeholderPath.hasPrefix(rootPrefix) {
                    let relPlaceholder = String(placeholderPath.dropFirst(rootPrefix.count))
                    let parent = relativeParent(of: relPlaceholder)
                    let baseName = String(name.dropFirst().dropLast(".icloud".count))
                    let targetRel = parent.isEmpty ? baseName : "\(parent)/\(baseName)"
                    evictedPaths.insert(targetRel)
                }
                continue
            }
            if SyncRules.shouldExclude(name: name, patterns: excludes) || SyncRules.isConflictCopy(name: name) {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            let values: URLResourceValues
            do {
                values = try fileURL.resourceValues(forKeys: keySet)
            } catch {
                if !DriveHelpers.isNotFoundError(error) {
                    hadError = true
                }
                continue
            }
            if values.isSymbolicLink == true { continue }
            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(rootPrefix) else { continue }
            let relative = String(fullPath.dropFirst(rootPrefix.count))
            guard !relative.isEmpty else { continue }
            // Never descend into or overwrite macOS package bundles (.pages, .numbers, .key, .rtfd, .app).
            if values.isPackage == true {
                evictedPaths.insert(relative)
                enumerator.skipDescendants()
                continue
            }
            // Protect BSD SF_DATALESS FileProvider placeholders even if isUbiquitousItem is false or stale.
            if isDatalessItem(atPath: fullPath) {
                evictedPaths.insert(relative)
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            // Skip cloud-only, outdated (.downloaded), actively downloading, or unresolved-conflict iCloud items.
            // FileProvider-backed iCloud Drive directories can report nil downloading status, so only require .current on files.
            if values.isUbiquitousItem == true {
                let status = values.ubiquitousItemDownloadingStatus
                let isDownloading = values.ubiquitousItemIsDownloading == true
                let hasConflicts = values.ubiquitousItemHasUnresolvedConflicts == true
                let unavailable = values.isDirectory == true
                    ? (status == .notDownloaded)
                    : (status != .current)
                if unavailable || isDownloading || hasConflicts {
                    evictedPaths.insert(relative)
                    if values.isDirectory == true { enumerator.skipDescendants() }
                    continue
                }
            }
            if values.isDirectory == true {
                directories.insert(relative)
                continue
            }
            guard values.isRegularFile == true else { continue }

            do {
                guard let snapshot = try SyncFileSnapshot.capture(fileURL) else {
                    continue // vanished mid-scan (e.g. atomic app save)
                }
                guard snapshot.size <= UInt64(Int64.max) else {
                    hadError = true
                    continue
                }
                result[relative] = LocalFileMeta(
                    relativePath: relative, url: fileURL, modificationDate: snapshot.modified,
                    size: Int64(snapshot.size), snapshot: snapshot
                )
            } catch SyncFileSnapshot.CaptureError.notRegularFile {
                continue // became symlink/directory mid-scan
            } catch {
                if !DriveHelpers.isNotFoundError(error) {
                    hadError = true
                }
            }
        }

        return ScanResult(files: result, directories: directories, evictedPaths: evictedPaths, hadError: hadError, cancelled: Task.isCancelled)
    }
}
