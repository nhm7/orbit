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
        case .googleToICloud: return "Google Drive → iCloud"
        case .iCloudToGoogle: return "iCloud → Google Drive"
        }
    }

    var symbolName: String {
        switch self {
        case .bidirectional: return "arrow.left.arrow.right"
        case .googleToICloud: return "arrow.right"
        case .iCloudToGoogle: return "arrow.left"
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
        googleDrivePath = try c.decode(String.self, forKey: .googleDrivePath)
        iCloudDrivePath = try c.decode(String.self, forKey: .iCloudDrivePath)
        direction = try c.decode(SyncDirection.self, forKey: .direction)
        sweepIntervalMinutes = try c.decode(Int.self, forKey: .sweepIntervalMinutes)
        debounceSeconds = try c.decode(Int.self, forKey: .debounceSeconds)
        dryRun = try c.decode(Bool.self, forKey: .dryRun)
        moveConflictsAside = try c.decode(Bool.self, forKey: .moveConflictsAside)
        propagateDeletions = try c.decode(Bool.self, forKey: .propagateDeletions)
        autoRelaunchGoogleDrive = try c.decodeIfPresent(Bool.self, forKey: .autoRelaunchGoogleDrive) ?? false
        excludePatterns = try c.decode([String].self, forKey: .excludePatterns)
    }

    static var `default`: CloudSyncConfig {
        CloudSyncConfig(
            googleDrivePath: CloudSyncService.detectGoogleDrivePath() ?? "",
            iCloudDrivePath: CloudSyncService.detectICloudDrivePath() ?? "",
            direction: .bidirectional,
            sweepIntervalMinutes: 30,
            debounceSeconds: 8,
            dryRun: false,
            moveConflictsAside: true,
            propagateDeletions: false,
            autoRelaunchGoogleDrive: false,
            excludePatterns: [
                ".DS_Store",
                "Icon\r",
                "*.tmp",
                "*.partial",
                "*.gdoc",
                "*.gsheet",
                "*.gslides",
                "*.gform",
                ".git",
                "node_modules"
            ]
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

    var totalChanges: Int {
        copiedToICloud + copiedToGoogle + deletedCount
    }

    var compactDescription: String {
        if totalChanges == 0 && errors == 0 {
            return "Everything in sync"
        }
        var parts: [String] = []
        if copiedToICloud > 0 { parts.append("↑\(copiedToICloud) iCloud") }
        if copiedToGoogle > 0 { parts.append("↑\(copiedToGoogle) GDrive") }
        if conflictsPreserved > 0 { parts.append("\(conflictsPreserved) conflicts saved") }
        if errors > 0 { parts.append("\(errors) errors") }
        return (wasDryRun ? "Dry run: " : "") + parts.joined(separator: " · ")
    }
}

/// Low-energy Google Drive ↔ iCloud Drive sync engine using native macOS FSEvents
/// with debounce coalescing and periodic safety sweeps (no busy polling).
@MainActor
final class CloudSyncService: ObservableObject {
    @Published private(set) var health: ToolHealth = .idle
    @Published private(set) var lastSummary: SyncSummary?
    @Published private(set) var isWatching = false

    private var eventStream: FSEventStreamRef?
    private var debounceWorkItem: DispatchWorkItem?
    private var isSyncing = false
    private let scheduler = EnergyScheduler()
    private var activeConfig: CloudSyncConfig = .default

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

    func apply(enabled: Bool, config: CloudSyncConfig) {
        activeConfig = config
        stopWatching()

        guard enabled else {
            health = .idle
            return
        }

        let gValid = !config.googleDrivePath.isEmpty && FileManager.default.fileExists(atPath: config.googleDrivePath)
        let iValid = !config.iCloudDrivePath.isEmpty && FileManager.default.fileExists(atPath: config.iCloudDrivePath)
        guard gValid && iValid else {
            health = .warning("Select both Google Drive and iCloud folders")
            return
        }

        startWatching(paths: [config.googleDrivePath, config.iCloudDrivePath])
        let interval = TimeInterval(max(5, config.sweepIntervalMinutes) * 60)
        scheduler.schedule(identifier: "cloudsync.sweep", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            await self?.syncNow()
        }
        health = .active
        OrbitLogger.shared.log(.info, category: "CloudSync", "Watching Google Drive ↔ iCloud Drive")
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

        if cfg.autoRelaunchGoogleDrive && !ProcessRunner.isProcessRunning(named: "Google Drive") {
            let appURL = URL(fileURLWithPath: "/Applications/Google Drive.app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
                OrbitLogger.shared.log(.info, category: "CloudSync", "Auto-relaunched Google Drive")
            }
        }

        let fm = FileManager.default
        guard !cfg.googleDrivePath.isEmpty, fm.fileExists(atPath: cfg.googleDrivePath),
              !cfg.iCloudDrivePath.isEmpty, fm.fileExists(atPath: cfg.iCloudDrivePath) else {
            health = .warning("Cloud folder missing or unmounted")
            return
        }

        isSyncing = true
        health = .working("Syncing…")

        let summary = await Task.detached(priority: .utility) {
            Self.performDeltaSync(config: cfg)
        }.value

        isSyncing = false
        lastSummary = summary

        if summary.errors > 0 {
            health = .warning(summary.compactDescription)
        } else {
            health = isWatching ? .active : .idle
        }
        OrbitLogger.shared.log(.info, category: "CloudSync", summary.compactDescription)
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

        let latency = CFTimeInterval(max(2, activeConfig.debounceSeconds))
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        ) else {
            OrbitLogger.shared.log(.error, category: "CloudSync", "Could not create FSEventStream")
            return
        }

        let queue = DispatchQueue(label: "dev.nhm7.orbit.fsevents", qos: .utility)
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        eventStream = stream
        isWatching = true
    }

    private func scheduleDebouncedSync() {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Task { @MainActor in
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

    private nonisolated static func performDeltaSync(config: CloudSyncConfig) -> SyncSummary {
        var summary = SyncSummary(wasDryRun: config.dryRun)
        let gRoot = URL(fileURLWithPath: config.googleDrivePath, isDirectory: true)
        let iRoot = URL(fileURLWithPath: config.iCloudDrivePath, isDirectory: true)

        let gFiles = scanDirectory(root: gRoot, excludes: config.excludePatterns)
        let iFiles = scanDirectory(root: iRoot, excludes: config.excludePatterns)
        let allKeys = Set(gFiles.keys).union(iFiles.keys)

        let fm = FileManager.default

        for key in allKeys.sorted() {
            let gMeta = gFiles[key]
            let iMeta = iFiles[key]

            switch (gMeta, iMeta) {
            case let (g?, nil):
                if config.direction == .iCloudToGoogle {
                    if config.propagateDeletions {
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
                    if config.propagateDeletions {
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

                // Preserve losing copy when timestamps are close & sizes differ in bidirectional mode
                if config.direction == .bidirectional && config.moveConflictsAside && abs(timeDelta) < 120 && g.size != i.size {
                    let olderURL = timeDelta >= 0 ? i.url : g.url
                    let conflictURL = conflictCopyURL(for: olderURL)
                    if !config.dryRun {
                        try? fm.copyItem(at: olderURL, to: conflictURL)
                    }
                    summary.conflictsPreserved += 1
                }

                switch config.direction {
                case .bidirectional:
                    if timeDelta > 0 {
                        if copyFile(from: g.url, to: i.url, mtime: g.modificationDate, dryRun: config.dryRun) {
                            summary.copiedToICloud += 1
                        } else {
                            summary.errors += 1
                        }
                    } else {
                        if copyFile(from: i.url, to: g.url, mtime: i.modificationDate, dryRun: config.dryRun) {
                            summary.copiedToGoogle += 1
                        } else {
                            summary.errors += 1
                        }
                    }
                case .googleToICloud:
                    if copyFile(from: g.url, to: i.url, mtime: g.modificationDate, dryRun: config.dryRun) {
                        summary.copiedToICloud += 1
                    } else {
                        summary.errors += 1
                    }
                case .iCloudToGoogle:
                    if copyFile(from: i.url, to: g.url, mtime: i.modificationDate, dryRun: config.dryRun) {
                        summary.copiedToGoogle += 1
                    } else {
                        summary.errors += 1
                    }
                }

            case (nil, nil):
                break
            }
        }
        return summary
    }

    private nonisolated static func scanDirectory(root: URL, excludes: [String]) -> [String: FileMeta] {
        var result: [String: FileMeta] = [:]
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: nil
        ) else {
            return result
        }

        let rootPath = root.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            if shouldExclude(name: name, patterns: excludes) {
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

            let fullPath = fileURL.standardizedFileURL.path
            guard fullPath.hasPrefix(rootPath) else { continue }
            var relative = String(fullPath.dropFirst(rootPath.count))
            if relative.hasPrefix("/") { relative.removeFirst() }
            guard !relative.isEmpty else { continue }

            result[relative] = FileMeta(
                relativePath: relative,
                url: fileURL,
                modificationDate: mtime,
                size: Int64(values.fileSize ?? 0)
            )
        }
        return result
    }

    private nonisolated static func shouldExclude(name: String, patterns: [String]) -> Bool {
        SyncRules.shouldExclude(name: name, patterns: patterns)
    }

    private nonisolated static func copyFile(from src: URL, to dst: URL, mtime: Date, dryRun: Bool) -> Bool {
        if dryRun { return true }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).orbit-tmp")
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

    private nonisolated static func conflictCopyURL(for original: URL) -> URL {
        SyncRules.conflictCopyURL(for: original)
    }
}
