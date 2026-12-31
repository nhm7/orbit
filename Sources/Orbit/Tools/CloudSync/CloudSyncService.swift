import Foundation
import CoreServices
import CryptoKit
import OrbitCore

enum SyncDirection: String, CaseIterable, Codable, Identifiable {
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
}

struct CloudSyncConfig: Codable, Equatable {
    var googleDriveFolderID: String
    var googleDriveFolderName: String
    var iCloudDrivePath: String
    var direction: SyncDirection
    var sweepIntervalMinutes: Int
    var debounceSeconds: Int
    var dryRun: Bool
    var moveConflictsAside: Bool
    var propagateDeletions: Bool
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
        dryRun: Bool = false,
        moveConflictsAside: Bool = true,
        propagateDeletions: Bool = false,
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
        self.propagateDeletions = propagateDeletions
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
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        moveConflictsAside = try c.decodeIfPresent(Bool.self, forKey: .moveConflictsAside) ?? true
        propagateDeletions = try c.decodeIfPresent(Bool.self, forKey: .propagateDeletions) ?? false
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? Self.defaultExcludes
        lastChangePageToken = try c.decodeIfPresent(String.self, forKey: .lastChangePageToken)
    }

    static var `default`: CloudSyncConfig {
        CloudSyncConfig()
    }
}

struct SyncSummary: Equatable {
    var timestamp: Date = Date()
    var copiedToICloud: Int = 0
    var copiedToGoogle: Int = 0
    var conflictsPreserved: Int = 0
    var deletedCount: Int = 0
    var skippedCount: Int = 0
    var errors: Int = 0
    var wasDryRun: Bool = false
    var abortedMessage: String?

    var totalChanges: Int {
        copiedToICloud + copiedToGoogle + deletedCount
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
        if deletedCount > 0 {
            parts.append(wasDryRun ? "\(deletedCount) would move to Trash" : "\(deletedCount) moved to Trash")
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
    init(_ service: CloudSyncService) {
        self.service = service
    }
}

/// Syncs Google Drive directly via the Google Drive REST API v3 with a local iCloud Drive folder.
/// Protects evicted iCloud placeholders and captures Drive Changes API tokens before listing.
@MainActor
final class CloudSyncService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var lastSummary: SyncSummary?
    @Published private(set) var isWatching = false

    let auth = GoogleDriveAuth()
    var onChangePageTokenUpdate: ((String?) -> Void)?

    nonisolated(unsafe) private var eventStream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?
    private var syncTask: Task<Void, Never>?
    private var isSyncing = false
    private let scheduler = EnergyScheduler()
    private var activeConfig: CloudSyncConfig = .default
    private var isEnabled = false
    private var pendingLocalChanges = false
    private var retryPending = false
    private var configurationGeneration: UInt64 = 0
    private var suppressLocalEventsUntil: Date = .distantPast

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

    func apply(enabled: Bool, config: CloudSyncConfig) {
        var previousConfig = activeConfig
        var nextConfig = config
        // The cursor is progress, not part of the folder pair or its sync rules.
        previousConfig.lastChangePageToken = nil
        nextConfig.lastChangePageToken = nil
        let configurationChanged = previousConfig != nextConfig
        let starting = enabled && !isEnabled
        let invalidateRun = configurationChanged || !enabled || !auth.isSignedIn
        if invalidateRun {
            configurationGeneration &+= 1
            syncTask?.cancel()
        }
        if starting || configurationChanged || !auth.isSignedIn {
            // FSEvents cannot report edits made before this watcher started.
            retryPending = true
        }
        activeConfig = config
        isEnabled = enabled
        stopWatching()

        guard enabled else {
            cancelSync()
            if !isSyncing { health = .off }
            return
        }

        guard auth.isSignedIn else {
            health = .warning("Sign in needed")
            return
        }

        let iValid = !config.iCloudDrivePath.isEmpty && FileManager.default.fileExists(atPath: config.iCloudDrivePath)
        guard iValid else {
            health = .warning("Choose iCloud folder")
            return
        }

        startWatching(path: config.iCloudDrivePath)
        let interval = TimeInterval(max(5, config.sweepIntervalMinutes) * 60)
        scheduler.schedule(identifier: "cloudsync.poll", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            await self?.pollRemoteChangesAndSync()
        }
        health = isWatching ? .active(config.dryRun ? "Test mode" : "Watching") : .warning("Watch failed")
        if isWatching {
            OrbitLogger.shared.log(.info, category: "Cloud Sync", "Watching iCloud Drive and checking Google Drive API")
            if starting || configurationChanged {
                scheduleDebouncedSync(bypassSuppression: true)
            }
        }
    }

    func stop() {
        configurationGeneration &+= 1
        isEnabled = false
        retryPending = false
        cancelSync()
        stopWatching()
        health = .off
    }

    func stopWatching() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        scheduler.cancel(identifier: "cloudsync.poll")

        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
        isWatching = false
    }

    func cancelSync() {
        syncTask?.cancel()
        syncTask = nil
    }

    func resetSyncState() {
        cancelSync()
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
        let originalFolderID = activeConfig.googleDriveFolderID
        do {
            let token = try await auth.validAccessToken()
            guard generation == configurationGeneration,
                  isEnabled,
                  auth.isSignedIn,
                  activeConfig.googleDriveFolderID == originalFolderID else { return }
            if let pageToken = activeConfig.lastChangePageToken, !pageToken.isEmpty {
                let result = try await GoogleDriveClient.checkForChanges(since: pageToken, accessToken: token)
                guard generation == configurationGeneration,
                      isEnabled,
                      auth.isSignedIn,
                      activeConfig.googleDriveFolderID == originalFolderID else { return }
                // Do not advance the stored token before sync succeeds!
                if result.hasChanges {
                    await syncNow(overrideConfig: activeConfig)
                } else {
                    if result.newPageToken != pageToken {
                        activeConfig.lastChangePageToken = result.newPageToken
                        onChangePageTokenUpdate?(result.newPageToken)
                    }
                    if case .warning("Check failed") = health {
                        health = isWatching ? .active(activeConfig.dryRun ? "Test mode" : "Watching") : .idle
                    }
                }
            } else {
                await syncNow(overrideConfig: activeConfig)
            }
        } catch let GoogleDriveAPIError.httpError(code, _) where code == 400 || code == 410 {
            guard generation == configurationGeneration,
                  isEnabled,
                  activeConfig.googleDriveFolderID == originalFolderID else { return }
            activeConfig.lastChangePageToken = nil
            onChangePageTokenUpdate?(nil)
            OrbitLogger.shared.log(.info, category: "Cloud Sync", "Google Drive change cursor expired (HTTP \(code)); running a full scan now")
            await syncNow(overrideConfig: activeConfig)
        } catch {
            if Task.isCancelled || generation != configurationGeneration { return }
            health = .warning("Check failed")
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Google Drive check failed: \(error.localizedDescription)")
        }
    }

    func syncNow(overrideConfig: CloudSyncConfig? = nil) async {
        let cfg = overrideConfig ?? activeConfig
        guard !isSyncing else {
            pendingLocalChanges = true
            return
        }

        guard auth.isSignedIn else {
            lastSummary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Sign in to Google Drive first.")
            health = .warning("Sign in needed")
            return
        }

        let iExists = !cfg.iCloudDrivePath.isEmpty && FileManager.default.fileExists(atPath: cfg.iCloudDrivePath)
        guard iExists else {
            lastSummary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Choose an iCloud Drive folder first.")
            health = .warning("Choose iCloud folder")
            return
        }

        isSyncing = true
        health = .working(cfg.dryRun ? "Checking…" : "Syncing…")
        let generation = configurationGeneration

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            let token: String
            do {
                token = try await self.auth.validAccessToken()
            } catch {
                self.finishSync(summary: SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: error.localizedDescription), cfg: cfg, preSyncToken: nil, generation: generation)
                return
            }

            if Task.isCancelled {
                self.finishSync(summary: SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Sync cancelled."), cfg: cfg, preSyncToken: nil, generation: generation)
                return
            }

            // Capture Changes API token BEFORE listing so edits made during sync are never lost.
            let preSyncToken = try? await GoogleDriveClient.getStartPageToken(accessToken: token)

            // Run directly inside syncTask (not Task.detached) so cancelSync() and stop() propagate cancellation.
            let (summary, failureLogs) = await Self.performAPISync(config: cfg, accessToken: token)

            // Suppress iCloud daemon (`bird`) follow-up metadata writes briefly after real downloads.
            if !cfg.dryRun,
               generation == self.configurationGeneration,
               (summary.copiedToICloud > 0 || summary.conflictsPreserved > 0) {
                self.suppressLocalEventsUntil = Date().addingTimeInterval(6)
            }

            for line in failureLogs {
                OrbitLogger.shared.log(.warning, category: "Cloud Sync", line)
            }

            self.finishSync(summary: summary, cfg: cfg, preSyncToken: preSyncToken, generation: generation)
        }
        syncTask = task
        await task.value
    }

    private func finishSync(summary result: SyncSummary, cfg: CloudSyncConfig, preSyncToken: String?, generation: UInt64) {
        isSyncing = false
        syncTask = nil
        // Never publish progress or a Drive cursor from an obsolete folder pair or account.
        guard generation == configurationGeneration else {
            pendingLocalChanges = false
            if !isEnabled {
                health = .off
            } else if isWatching && auth.isSignedIn {
                retryPending = true
                health = .active(activeConfig.dryRun ? "Test mode" : "Watching")
                scheduleDebouncedSync(bypassSuppression: true)
            }
            return
        }
        var summary = result
        // URLSession can report cancellation as an error other than CancellationError.
        if Task.isCancelled {
            summary.abortedMessage = "Sync cancelled."
        }
        // Only persist the pre-sync token when a real (non-dry-run) sync completed cleanly for the same config.
        if !cfg.dryRun,
           summary.abortedMessage == nil,
           summary.errors == 0,
           auth.isSignedIn,
           activeConfig.googleDriveFolderID == cfg.googleDriveFolderID,
           activeConfig.iCloudDrivePath == cfg.iCloudDrivePath,
           activeConfig.direction == cfg.direction,
           let preSyncToken {
            activeConfig.lastChangePageToken = preSyncToken
            onChangePageTokenUpdate?(preSyncToken)
        }

        lastSummary = summary
        // A failed local-triggered run may have no further file event or Drive change to wake it.
        // Retry on the regular scheduled poll, not in a tight loop.
        retryPending = summary.abortedMessage != "Sync cancelled." && (summary.abortedMessage != nil || summary.errors > 0)

        if summary.abortedMessage != nil || summary.errors > 0 {
            health = .warning(summary.abortedMessage != nil ? "Paused" : "Sync errors")
        } else if isEnabled {
            health = isWatching ? .active(cfg.dryRun ? "Test mode" : "Watching") : .idle
        } else {
            health = .off
        }
        OrbitLogger.shared.log(summary.errors > 0 ? .warning : .info, category: "Cloud Sync", summary.compactDescription)
        let needsAnotherPass = pendingLocalChanges && isEnabled && isWatching && summary.abortedMessage != "Sync cancelled."
        pendingLocalChanges = false
        if needsAnotherPass { scheduleDebouncedSync(bypassSuppression: true) }
    }

    private func startWatching(path: String) {
        let box = WeakCloudSyncBox(self)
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

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let box = Unmanaged<WeakCloudSyncBox>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in
                box.service?.scheduleDebouncedSync()
            }
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            flags
        ) else {
            Unmanaged<WeakCloudSyncBox>.fromOpaque(retainedPointer).release()
            OrbitLogger.shared.log(.error, category: "Cloud Sync", "Could not watch iCloud Drive folder")
            return
        }

        let queue = DispatchQueue(label: "dev.nhm7.orbit.fsevents", qos: .utility)
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            OrbitLogger.shared.log(.error, category: "Cloud Sync", "Could not start watching iCloud Drive folder")
            return
        }
        eventStream = stream
        isWatching = true
    }

    private func scheduleDebouncedSync(bypassSuppression: Bool = false) {
        guard isWatching && isEnabled else { return }
        if !bypassSuppression && Date() < suppressLocalEventsUntil { return }
        if isSyncing {
            pendingLocalChanges = true
            return
        }
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                guard self.isWatching && self.isEnabled else { return }
                await self.syncNow()
            }
        }
        debounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(max(2, activeConfig.debounceSeconds)), execute: work)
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

    private nonisolated static func performAPISync(config: CloudSyncConfig, accessToken: String) async -> (SyncSummary, [String]) {
        var summary = SyncSummary(wasDryRun: config.dryRun)
        var logs: [String] = []
        let localRoot = URL(fileURLWithPath: config.iCloudDrivePath, isDirectory: true)
        let remoteRootID = config.googleDriveFolderID.isEmpty ? "root" : config.googleDriveFolderID

        let localScan = scanLocalDirectory(root: localRoot, excludes: config.excludePatterns)
        if localScan.cancelled {
            summary.abortedMessage = "Sync cancelled."
            return (summary, logs)
        }
        if localScan.hadError {
            summary.abortedMessage = "Skipped sync because the iCloud Drive folder couldn't be read."
            return (summary, logs)
        }

        let remoteFiles: [String: RemoteDriveFile]
        let nativePaths: Set<String>
        var folderCache: [String: String]
        do {
            let tree = try await GoogleDriveClient.listTree(
                rootFolderID: remoteRootID,
                accessToken: accessToken,
                shouldExclude: { name in
                    SyncRules.shouldExclude(name: name, patterns: config.excludePatterns) || SyncRules.isConflictCopy(name: name)
                }
            )
            remoteFiles = tree.files
            folderCache = tree.folderIDs
            nativePaths = tree.nativePaths
        } catch is CancellationError {
            summary.abortedMessage = "Sync cancelled."
            return (summary, logs)
        } catch {
            summary.abortedMessage = error.localizedDescription
            return (summary, logs)
        }

        if Task.isCancelled {
            summary.abortedMessage = "Sync cancelled."
            return (summary, logs)
        }

        let localFiles = localScan.files
        let localDirs = localScan.directories
        let evictedPaths = localScan.evictedPaths

        // A path that is ambiguous on a typical Mac must never be treated as missing.
        let localPaths = Set(localFiles.keys).union(localScan.directories).union(evictedPaths)
        let remotePaths = Set(remoteFiles.keys).union(folderCache.keys.filter { !$0.isEmpty }).union(nativePaths)
        var remoteByCanonical: [String: String] = [:]
        var conflicts: [String] = []
        for path in remotePaths.sorted() {
            let key = DriveHelpers.canonicalPath(path)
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
            let key = DriveHelpers.canonicalPath(path)
            if let existing = localByCanonical[key], existing != path {
                conflicts.append(path)
            } else {
                localByCanonical[key] = path
            }
            if let remotePath = remoteByCanonical[key], remotePath != path {
                conflicts.append(path)
            }
        }
        for path in Set(localFiles.keys).intersection(Set(folderCache.keys)).sorted() {
            conflicts.append(path)
        }
        for path in localScan.directories.intersection(Set(remoteFiles.keys)).sorted() {
            conflicts.append(path)
        }
        for path in localPaths.intersection(nativePaths).sorted() {
            conflicts.append(path)
        }
        if !conflicts.isEmpty {
            let uniqueConflicts = Array(Set(conflicts)).sorted()
            let preview = uniqueConflicts.prefix(3).joined(separator: ", ")
            let suffix = uniqueConflicts.count > 3 ? " (and \(uniqueConflicts.count - 3) more)" : ""
            summary.abortedMessage = "Conflicting names or file types: \(preview)\(suffix). Rename them before syncing."
            return (summary, logs)
        }

        let allKeys = Set(localFiles.keys).union(remoteFiles.keys)
        let fm = FileManager.default

        func isUnderProtectedPath(_ path: String) -> Bool {
            var current = path
            while !current.isEmpty {
                if evictedPaths.contains(current) { return true }
                current = relativeParent(of: current)
            }
            return false
        }

        for key in allKeys.sorted() {
            if Task.isCancelled {
                summary.abortedMessage = "Sync cancelled."
                break
            }

            // Never delete or overwrite evicted iCloud Drive placeholders or macOS package bundles.
            if isUnderProtectedPath(key) {
                summary.skippedCount += 1
                continue
            }

            let local = localFiles[key]
            let remote = remoteFiles[key]

            switch (remote, local) {
            case let (r?, nil):
                if config.direction == .iCloudToGoogle {
                    summary.skippedCount += 1
                    continue
                }
                if localDirs.contains(key) {
                    summary.skippedCount += 1
                    logs.append("Skipped Drive file colliding with local folder: \(key)")
                    continue
                }
                guard let dest = DriveHelpers.resolveSafeChildURL(root: localRoot, relativePath: key) else {
                    summary.errors += 1
                    logs.append("Blocked unsafe destination path: \(key)")
                    continue
                }
                if (try? dest.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    summary.skippedCount += 1
                    logs.append("Skipped download over local symlink: \(key)")
                    continue
                }
                if config.dryRun {
                    summary.copiedToICloud += 1
                } else {
                    do {
                        try await GoogleDriveClient.downloadFile(
                            id: r.id,
                            to: dest,
                            modifiedTime: r.modifiedTime,
                            accessToken: accessToken,
                            expectedSize: r.size
                        )
                        summary.copiedToICloud += 1
                    } catch is CancellationError {
                        summary.abortedMessage = "Sync cancelled."
                        return (summary, logs)
                    } catch {
                        summary.errors += 1
                        logs.append("Download failed for \(key): \(error.localizedDescription)")
                    }
                }

            case let (nil, l?):
                if config.direction == .googleToICloud {
                    summary.skippedCount += 1
                    continue
                }
                if folderCache[key] != nil {
                    summary.skippedCount += 1
                    logs.append("Skipped local file colliding with Drive folder: \(key)")
                    continue
                }
                if config.dryRun {
                    summary.copiedToGoogle += 1
                } else {
                    do {
                        let parentDir = relativeParent(of: key)
                        let parentID = try await GoogleDriveClient.ensureFolderPath(
                            parentDir,
                            rootFolderID: remoteRootID,
                            folderCache: &folderCache,
                            accessToken: accessToken
                        )
                        try await uploadSafely(local: l, parentID: parentID, existingFileID: nil, accessToken: accessToken, logs: &logs)
                        summary.copiedToGoogle += 1
                    } catch is CancellationError {
                        summary.abortedMessage = "Sync cancelled."
                        return (summary, logs)
                    } catch {
                        summary.errors += 1
                        logs.append("Upload failed for \(key): \(error.localizedDescription)")
                    }
                }

            case let (r?, l?):
                let timeDelta = r.modifiedTime.timeIntervalSince(l.modificationDate)
                let md5Matches: Bool?
                if r.size == l.size, let remoteMD5 = r.md5Checksum, !remoteMD5.isEmpty,
                   let localMD5 = computeMD5(of: l.url) {
                    md5Matches = localMD5.caseInsensitiveCompare(remoteMD5) == .orderedSame
                } else {
                    md5Matches = nil
                }

                let sameContent: Bool
                if let md5Matches {
                    sameContent = md5Matches
                } else {
                    sameContent = r.size == l.size && abs(timeDelta) < 2.0
                }
                if sameContent { continue }

                let remoteWins: Bool
                switch config.direction {
                case .bidirectional: remoteWins = timeDelta >= 0
                case .googleToICloud: remoteWins = true
                case .iCloudToGoogle: remoteWins = false
                }

                // Conflict protection: if both sides changed within 2 minutes and content differs, save a collision-safe backup.
                let contentDiffers = (r.size != l.size) || (md5Matches == false)
                if config.direction == .bidirectional && config.moveConflictsAside && abs(timeDelta) < 120 && contentDiffers {
                    if config.dryRun {
                        summary.conflictsPreserved += 1
                    } else {
                        let existingNames = Set((try? fm.contentsOfDirectory(atPath: l.url.deletingLastPathComponent().path)) ?? [])
                        let conflictURL = SyncRules.conflictCopyURL(for: l.url, existingNames: existingNames)
                        do {
                            if remoteWins {
                                try fm.copyItem(at: l.url, to: conflictURL)
                            } else {
                                try await GoogleDriveClient.downloadFile(
                                    id: r.id,
                                    to: conflictURL,
                                    modifiedTime: r.modifiedTime,
                                    accessToken: accessToken,
                                    expectedSize: r.size
                                )
                            }
                            summary.conflictsPreserved += 1
                        } catch is CancellationError {
                            summary.abortedMessage = "Sync cancelled."
                            return (summary, logs)
                        } catch {
                            summary.errors += 1
                            logs.append("Conflict backup failed for \(key): \(error.localizedDescription)")
                            continue
                        }
                    }
                }

                if config.dryRun {
                    if remoteWins { summary.copiedToICloud += 1 } else { summary.copiedToGoogle += 1 }
                    continue
                }

                if remoteWins {
                    do {
                        try await GoogleDriveClient.downloadFile(
                            id: r.id,
                            to: l.url,
                            modifiedTime: r.modifiedTime,
                            accessToken: accessToken,
                            expectedLocal: l.snapshot,
                            expectedSize: r.size
                        )
                        summary.copiedToICloud += 1
                    } catch is CancellationError {
                        summary.abortedMessage = "Sync cancelled."
                        return (summary, logs)
                    } catch {
                        summary.errors += 1
                        logs.append("Download failed for \(key): \(error.localizedDescription)")
                    }
                } else {
                    do {
                        try await uploadSafely(local: l, parentID: r.parentID, existingFileID: r.id, accessToken: accessToken, logs: &logs)
                        summary.copiedToGoogle += 1
                    } catch is CancellationError {
                        summary.abortedMessage = "Sync cancelled."
                        return (summary, logs)
                    } catch {
                        summary.errors += 1
                        logs.append("Upload failed for \(key): \(error.localizedDescription)")
                    }
                }

            case (nil, nil):
                break
            }
        }

        return (summary, logs)
    }

    private nonisolated static func computeMD5(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            guard let chunk = try? handle.read(upToCount: 65_536) else { return nil }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func uploadSafely(
        local: LocalFileMeta, parentID: String, existingFileID: String?, accessToken: String, logs: inout [String]
    ) async throws {
        let fm = FileManager.default
        try Task.checkCancellation()
        guard try SyncFileSnapshot.capture(local.url) == local.snapshot else {
            throw GoogleDriveAPIError.localFileChanged
        }
        let tempDirectory = fm.temporaryDirectory.appendingPathComponent("Orbit-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tempDirectory, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempDirectory) }
        let staged = tempDirectory.appendingPathComponent("upload")
        try fm.copyItem(at: local.url, to: staged)
        guard try SyncFileSnapshot.capture(local.url) == local.snapshot else {
            throw GoogleDriveAPIError.localFileChanged
        }
        try Task.checkCancellation()
        let serverMtime = try await GoogleDriveClient.uploadFile(
            localURL: staged, name: local.url.lastPathComponent, parentID: parentID,
            existingFileID: existingFileID, modifiedTime: local.modificationDate, accessToken: accessToken
        )
        guard try SyncFileSnapshot.capture(local.url) == local.snapshot else {
            throw GoogleDriveAPIError.localFileChanged
        }
        if let serverMtime {
            do {
                try fm.setAttributes([.modificationDate: serverMtime], ofItemAtPath: local.url.path)
            } catch {
                logs.append("Could not align timestamp for \(local.relativePath): \(error.localizedDescription)")
            }
        }
    }

    private nonisolated static func relativeParent(of relativePath: String) -> String {
        guard let lastSlash = relativePath.lastIndex(of: "/") else { return "" }
        return String(relativePath[..<lastSlash])
    }

    private nonisolated static func scanLocalDirectory(root: URL, excludes: [String]) -> ScanResult {
        var result: [String: LocalFileMeta] = [:]
        var directories: Set<String> = []
        var evictedPaths: Set<String> = []
        var hadError = false
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .contentModificationDateKey,
            .fileSizeKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in
                hadError = true
                return true
            }
        ) else {
            return ScanResult(files: [:], directories: [], evictedPaths: [], hadError: true, cancelled: Task.isCancelled)
        }

        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        for case let fileURL as URL in enumerator {
            if Task.isCancelled {
                return ScanResult(files: [:], directories: [], evictedPaths: [], hadError: false, cancelled: true)
            }
            let name = fileURL.lastPathComponent
            if SyncRules.shouldExclude(name: name, patterns: excludes) || SyncRules.isConflictCopy(name: name) {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)) else {
                hadError = true
                continue
            }
            if values.isSymbolicLink == true { continue }
            let fullPath = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard fullPath.hasPrefix(rootPrefix) else { continue }
            let relative = String(fullPath.dropFirst(rootPrefix.count))
            guard !relative.isEmpty else { continue }
            // Never descend into or overwrite macOS package bundles (.pages, .numbers, .key, .rtfd, .app).
            if values.isPackage == true {
                evictedPaths.insert(relative)
                enumerator.skipDescendants()
                continue
            }
            // Cloud-only files/directories (or unknown download state) aren't absent; never replace their contents.
            if values.isUbiquitousItem == true {
                let status = values.ubiquitousItemDownloadingStatus
                if status == nil || status == .notDownloaded {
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
                guard let snapshot = try SyncFileSnapshot.capture(fileURL), snapshot.size <= UInt64(Int64.max) else {
                    hadError = true
                    continue
                }
                result[relative] = LocalFileMeta(
                    relativePath: relative, url: fileURL, modificationDate: snapshot.modified,
                    size: Int64(snapshot.size), snapshot: snapshot
                )
            } catch {
                hadError = true
            }
        }

        return ScanResult(files: result, directories: directories, evictedPaths: evictedPaths, hadError: hadError, cancelled: Task.isCancelled)
    }
}
