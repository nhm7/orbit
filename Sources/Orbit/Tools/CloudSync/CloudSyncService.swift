import Foundation
import CoreServices
import AppKit
import OrbitCore

enum SyncDirection: String, CaseIterable, Codable, Identifiable {
    case bidirectional
    case googleToICloud
    case iCloudToGoogle

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bidirectional: return "Two-Way"
        case .googleToICloud: return "Google Drive → iCloud Drive"
        case .iCloudToGoogle: return "iCloud Drive → Google Drive"
        }
    }

    var helperText: String {
        switch self {
        case .bidirectional: return "Changes on either side copy to the other."
        case .googleToICloud: return "Google Drive is the source; changes copy to iCloud Drive."
        case .iCloudToGoogle: return "iCloud Drive is the source; changes copy to Google Drive."
        }
    }
}

struct CloudSyncConfig: Codable, Equatable {
    var googleDrivePath: String
    var iCloudDrivePath: String
    var direction: SyncDirection
    var sweepIntervalMinutes: Int
    var debounceSeconds: Int
    var dryRun: Bool
    var moveConflictsAside: Bool
    var propagateDeletions: Bool
    var autoRelaunchGoogleDrive: Bool = false
    var excludePatterns: [String]

    init(
        googleDrivePath: String,
        iCloudDrivePath: String,
        direction: SyncDirection,
        sweepIntervalMinutes: Int,
        debounceSeconds: Int,
        dryRun: Bool,
        moveConflictsAside: Bool,
        propagateDeletions: Bool,
        autoRelaunchGoogleDrive: Bool = false,
        excludePatterns: [String]
    ) {
        self.googleDrivePath = googleDrivePath
        self.iCloudDrivePath = iCloudDrivePath
        self.direction = direction
        self.sweepIntervalMinutes = sweepIntervalMinutes
        self.debounceSeconds = debounceSeconds
        self.dryRun = dryRun
        self.moveConflictsAside = moveConflictsAside
        self.propagateDeletions = propagateDeletions
        self.autoRelaunchGoogleDrive = autoRelaunchGoogleDrive
        self.excludePatterns = excludePatterns
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        googleDrivePath = try c.decodeIfPresent(String.self, forKey: .googleDrivePath) ?? ""
        iCloudDrivePath = try c.decodeIfPresent(String.self, forKey: .iCloudDrivePath) ?? ""
        direction = try c.decodeIfPresent(SyncDirection.self, forKey: .direction) ?? .bidirectional
        sweepIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .sweepIntervalMinutes) ?? 30
        debounceSeconds = try c.decodeIfPresent(Int.self, forKey: .debounceSeconds) ?? 8
        dryRun = try c.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        moveConflictsAside = try c.decodeIfPresent(Bool.self, forKey: .moveConflictsAside) ?? true
        propagateDeletions = try c.decodeIfPresent(Bool.self, forKey: .propagateDeletions) ?? false
        autoRelaunchGoogleDrive = try c.decodeIfPresent(Bool.self, forKey: .autoRelaunchGoogleDrive) ?? false
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? Self.defaultExcludes
    }

    static let defaultExcludes: [String] = [
        ".DS_Store",
        "*.tmp",
        "*.partial",
        "*.gdoc",
        "*.gsheet",
        "*.gslides",
        "*.gform",
        ".git",
        "node_modules"
    ]

    static var `default`: CloudSyncConfig {
        CloudSyncConfig(
            googleDrivePath: "",
            iCloudDrivePath: "",
            direction: .bidirectional,
            sweepIntervalMinutes: 30,
            debounceSeconds: 8,
            dryRun: false,
            moveConflictsAside: true,
            propagateDeletions: false,
            autoRelaunchGoogleDrive: false,
            excludePatterns: defaultExcludes
        )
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
        let prefix = wasDryRun ? "Preview: " : ""
        if totalChanges == 0 && errors == 0 {
            return prefix + "Everything is in sync"
        }
        var parts: [String] = []
        if copiedToICloud > 0 {
            parts.append("\(copiedToICloud) copied to iCloud")
        }
        if copiedToGoogle > 0 {
            parts.append("\(copiedToGoogle) copied to Google Drive")
        }
        if conflictsPreserved > 0 {
            parts.append(conflictsPreserved == 1 ? "1 conflict saved" : "\(conflictsPreserved) conflicts saved")
        }
        if deletedCount > 0 {
            parts.append("\(deletedCount) moved to Trash")
        }
        if errors > 0 {
            parts.append(errors == 1 ? "1 error" : "\(errors) errors")
        }
        return prefix + parts.joined(separator: " · ")
    }
}

/// Low-energy Google Drive ↔ iCloud Drive sync engine using native macOS FSEvents
/// with self-event suppression, debounce coalescing, and periodic full checks.
@MainActor
final class CloudSyncService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var lastSummary: SyncSummary?
    @Published private(set) var isWatching = false

    private var eventStream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?
    private var isSyncing = false
    private let scheduler = EnergyScheduler()
    private var activeConfig: CloudSyncConfig = .default
    private var isEnabled = false

    deinit {
        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    nonisolated static func detectGoogleDrivePath() -> String? {
        let fm = FileManager.default
        let cloudStorage = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
        if let contents = try? fm.contentsOfDirectory(at: cloudStorage, includingPropertiesForKeys: nil) {
            if let match = contents.first(where: { $0.lastPathComponent.hasPrefix("GoogleDrive-") }) {
                let myDrive = match.appendingPathComponent("My Drive")
                if fm.fileExists(atPath: myDrive.path) {
                    return myDrive.path
                }
                return match.path
            }
        }
        let legacy = fm.homeDirectoryForCurrentUser.appendingPathComponent("Google Drive")
        return fm.fileExists(atPath: legacy.path) ? legacy.path : nil
    }

    nonisolated static func detectICloudDrivePath() -> String? {
        let fm = FileManager.default
        let path = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return fm.fileExists(atPath: path.path) ? path.path : nil
    }

    nonisolated static func isGoogleDriveAppInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/Google Drive.app")
    }

    func apply(enabled: Bool, config: CloudSyncConfig) {
        activeConfig = config
        isEnabled = enabled
        stopWatching()

        guard enabled else {
            health = .off
            return
        }

        let gValid = !config.googleDrivePath.isEmpty && FileManager.default.fileExists(atPath: config.googleDrivePath)
        let iValid = !config.iCloudDrivePath.isEmpty && FileManager.default.fileExists(atPath: config.iCloudDrivePath)
        guard gValid && iValid else {
            health = .warning("Folder missing")
            return
        }
        guard SyncRules.areFoldersSafeToSync(first: config.googleDrivePath, second: config.iCloudDrivePath) else {
            health = .warning("Folders cannot overlap")
            return
        }

        startWatching(paths: [config.googleDrivePath, config.iCloudDrivePath])
        let interval = TimeInterval(max(5, config.sweepIntervalMinutes) * 60)
        scheduler.schedule(identifier: "cloudsync.sweep", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            await self?.syncNow()
        }
        health = .active(config.dryRun ? "Previewing" : "Watching")
        OrbitLogger.shared.log(.info, category: "Cloud Sync", "Watching Google Drive and iCloud Drive")
    }

    func stop() {
        isEnabled = false
        stopWatching()
        health = .off
    }

    func stopWatching() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        scheduler.cancel(identifier: "cloudsync.sweep")

        if let stream = eventStream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            eventStream = nil
        }
        isWatching = false
    }

    func syncNow(overrideConfig: CloudSyncConfig? = nil) async {
        let cfg = overrideConfig ?? activeConfig
        guard !isSyncing else { return }

        let gExists = !cfg.googleDrivePath.isEmpty && FileManager.default.fileExists(atPath: cfg.googleDrivePath)
        let iExists = !cfg.iCloudDrivePath.isEmpty && FileManager.default.fileExists(atPath: cfg.iCloudDrivePath)

        // Optionally open Google Drive if it isn't running, then give it a short moment to mount
        if cfg.autoRelaunchGoogleDrive && !isGoogleDriveRunning() {
            let appURL = URL(fileURLWithPath: "/Applications/Google Drive.app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
                OrbitLogger.shared.log(.info, category: "Cloud Sync", "Opened Google Drive before syncing")
                if !gExists {
                    try? await Task.sleep(for: .seconds(4))
                }
            }
        }

        let gReady = !cfg.googleDrivePath.isEmpty && FileManager.default.fileExists(atPath: cfg.googleDrivePath)
        guard gReady && iExists else {
            let summary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Can't find one of the selected folders.")
            lastSummary = summary
            health = .warning("Folder missing")
            return
        }
        guard SyncRules.areFoldersSafeToSync(first: cfg.googleDrivePath, second: cfg.iCloudDrivePath) else {
            let summary = SyncSummary(wasDryRun: cfg.dryRun, abortedMessage: "Choose two separate, non-nested folders.")
            lastSummary = summary
            health = .warning("Folders overlap")
            return
        }

        isSyncing = true
        health = .working(cfg.dryRun ? "Checking…" : "Syncing…")

        let summary = await Task.detached(priority: .utility) {
            Self.performDeltaSync(config: cfg)
        }.value

        isSyncing = false
        lastSummary = summary

        if summary.abortedMessage != nil || summary.errors > 0 {
            health = .warning(summary.abortedMessage != nil ? "Paused" : "Sync errors")
        } else {
            health = isEnabled && isWatching ? .active(cfg.dryRun ? "Previewing" : "Watching") : (isEnabled ? .idle : .off)
        }
        OrbitLogger.shared.log(summary.errors > 0 ? .warning : .info, category: "Cloud Sync", summary.compactDescription)
    }

    private func isGoogleDriveRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.drivefs").isEmpty
    }

    private func startWatching(paths: [String]) {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let service = Unmanaged<CloudSyncService>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in
                service.scheduleDebouncedSync()
            }
        }

        // IgnoreSelf avoids echo loops from Orbit's own file copies; short kernel latency + single debounce timer.
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf)
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            flags
        ) else {
            OrbitLogger.shared.log(.error, category: "Cloud Sync", "Could not start folder watcher")
            return
        }

        let queue = DispatchQueue(label: "dev.nhm7.orbit.fsevents", qos: .utility)
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        eventStream = stream
        isWatching = true
    }

    private func scheduleDebouncedSync() {
        guard isWatching && isEnabled else { return }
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

    // MARK: - Incremental Delta Engine (Non-Isolated)

    private struct FileMeta {
        let relativePath: String
        let url: URL
        let modificationDate: Date
        let size: Int64
    }

    private struct ScanResult {
        let files: [String: FileMeta]
        let hadError: Bool
    }

    private nonisolated static func performDeltaSync(config: CloudSyncConfig) -> SyncSummary {
        var summary = SyncSummary(wasDryRun: config.dryRun)
        let gRoot = URL(fileURLWithPath: config.googleDrivePath, isDirectory: true)
        let iRoot = URL(fileURLWithPath: config.iCloudDrivePath, isDirectory: true)

        let gScan = scanDirectory(root: gRoot, excludes: config.excludePatterns)
        let iScan = scanDirectory(root: iRoot, excludes: config.excludePatterns)

        // Never delete files if either folder failed to enumerate.
        if gScan.hadError || iScan.hadError {
            summary.abortedMessage = "Skipped sync because a folder couldn't be read completely."
            return summary
        }

        let gFiles = gScan.files
        let iFiles = iScan.files
        let allKeys = Set(gFiles.keys).union(iFiles.keys)
        let fm = FileManager.default

        for key in allKeys.sorted() {
            let gMeta = gFiles[key]
            let iMeta = iFiles[key]

            switch (gMeta, iMeta) {
            case let (g?, nil):
                if config.direction == .iCloudToGoogle {
                    if config.propagateDeletions && !SyncRules.isConflictCopy(name: g.url.lastPathComponent) {
                        deleteSafely(g.url, dryRun: config.dryRun, summary: &summary)
                    } else {
                        summary.skippedCount += 1
                    }
                    continue
                }
                let dest = iRoot.appendingPathComponent(key)
                if copyFile(from: g.url, to: dest, mtime: g.modificationDate, dryRun: config.dryRun) {
                    summary.copiedToICloud += 1
                } else {
                    summary.errors += 1
                }

            case let (nil, i?):
                if config.direction == .googleToICloud {
                    if config.propagateDeletions && !SyncRules.isConflictCopy(name: i.url.lastPathComponent) {
                        deleteSafely(i.url, dryRun: config.dryRun, summary: &summary)
                    } else {
                        summary.skippedCount += 1
                    }
                    continue
                }
                let dest = gRoot.appendingPathComponent(key)
                if copyFile(from: i.url, to: dest, mtime: i.modificationDate, dryRun: config.dryRun) {
                    summary.copiedToGoogle += 1
                } else {
                    summary.errors += 1
                }

            case let (g?, i?):
                let timeDelta = g.modificationDate.timeIntervalSince(i.modificationDate)
                let sameContent = g.size == i.size && abs(timeDelta) < 2.0
                if sameContent {
                    continue
                }

                // Determine winner and loser consistently so we ALWAYS back up the file being overwritten.
                let googleWins: Bool
                switch config.direction {
                case .bidirectional: googleWins = timeDelta >= 0
                case .googleToICloud: googleWins = true
                case .iCloudToGoogle: googleWins = false
                }
                let winner = googleWins ? g : i
                let loser = googleWins ? i : g

                // Preserve losing copy when both changed within 2 minutes and differ in size
                if config.direction == .bidirectional && config.moveConflictsAside && abs(timeDelta) < 120 && g.size != i.size {
                    if !config.dryRun {
                        let conflictURL = SyncRules.conflictCopyURL(for: loser.url)
                        do {
                            try fm.copyItem(at: loser.url, to: conflictURL)
                            summary.conflictsPreserved += 1
                        } catch {
                            // Abort overwriting if the backup copy could not be saved
                            summary.errors += 1
                            continue
                        }
                    } else {
                        summary.conflictsPreserved += 1
                    }
                }

                if copyFile(from: winner.url, to: loser.url, mtime: winner.modificationDate, dryRun: config.dryRun) {
                    if googleWins {
                        summary.copiedToICloud += 1
                    } else {
                        summary.copiedToGoogle += 1
                    }
                } else {
                    summary.errors += 1
                }

            case (nil, nil):
                break
            }
        }
        return summary
    }

    private nonisolated static func scanDirectory(root: URL, excludes: [String]) -> ScanResult {
        var result: [String: FileMeta] = [:]
        var hadError = false
        let fm = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isDirectoryKey,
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
            return ScanResult(files: [:], hadError: true)
        }

        let rootPath = root.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if SyncRules.shouldExclude(name: name, patterns: excludes) || SyncRules.isConflictCopy(name: name) {
                if (try? fileURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let mtime = values.contentModificationDate else {
                continue
            }

            // Skip evicted iCloud placeholders to avoid triggering huge surprise downloads
            if values.isUbiquitousItem == true,
               let status = values.ubiquitousItemDownloadingStatus,
               status == .notDownloaded {
                continue
            }

            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(rootPrefix) else { continue }
            let relative = String(fullPath.dropFirst(rootPrefix.count))
            guard !relative.isEmpty else { continue }

            result[relative] = FileMeta(
                relativePath: relative,
                url: fileURL,
                modificationDate: mtime,
                size: Int64(values.fileSize ?? 0)
            )
        }
        return ScanResult(files: result, hadError: hadError)
    }

    private nonisolated static func copyFile(from src: URL, to dst: URL, mtime: Date, dryRun: Bool) -> Bool {
        if dryRun { return true }
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).orbit-tmp")
        defer { try? fm.removeItem(at: tmp) }
        do {
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dst.path) {
                _ = try fm.replaceItemAt(dst, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: dst)
            }
            try? fm.setAttributes([.modificationDate: mtime], ofItemAtPath: dst.path)
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func deleteSafely(_ url: URL, dryRun: Bool, summary: inout SyncSummary) {
        if dryRun {
            summary.deletedCount += 1
            return
        }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            summary.deletedCount += 1
        } catch {
            summary.errors += 1
        }
    }
}
