import Foundation
import OrbitCore

enum CacheTargetID: String, CaseIterable, Codable, Identifiable {
    case uv
    case npm
    case homebrew
    case claudeCode
    case pip
    case pnpm
    case cargo
    case xcodeDerivedData

    var id: String { rawValue }

    var title: String {
        switch self {
        case .uv: return "uv Cache"
        case .npm: return "npm Cache"
        case .homebrew: return "Homebrew Downloads"
        case .claudeCode: return "Claude Code Temp & Debug"
        case .pip: return "pip Cache"
        case .pnpm: return "pnpm Store Cache"
        case .cargo: return "Cargo Registry Cache"
        case .xcodeDerivedData: return "Xcode DerivedData"
        }
    }

    var description: String {
        switch self {
        case .uv: return "Python wheels and archives unused beyond retention"
        case .npm: return "Old tarball caches in ~/.npm/_cacache"
        case .homebrew: return "Cached bottle downloads and old installers"
        case .claudeCode: return "Old debug logs and shell snapshots (never credentials)"
        case .pip: return "Downloaded Python packages in ~/Library/Caches/pip"
        case .pnpm: return "Old pnpm HTTP metadata and download cache"
        case .cargo: return "Downloaded crate tarballs in ~/.cargo/registry/cache"
        case .xcodeDerivedData: return "Stale Xcode build intermediates"
        }
    }

    var processNamesToRespect: [String] {
        switch self {
        case .uv: return ["uv"]
        case .npm: return ["npm"]
        case .homebrew: return ["brew"]
        case .claudeCode: return ["claude"]
        case .pip: return ["pip", "pip3"]
        case .pnpm: return ["pnpm"]
        case .cargo: return ["cargo", "rustc"]
        case .xcodeDerivedData: return ["Xcode", "xcodebuild"]
        }
    }

    var paths: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .uv:
            return [home.appendingPathComponent(".cache/uv")]
        case .npm:
            return [home.appendingPathComponent(".npm/_cacache")]
        case .homebrew:
            return [home.appendingPathComponent("Library/Caches/Homebrew")]
        case .claudeCode:
            return [
                home.appendingPathComponent(".claude/debug"),
                home.appendingPathComponent(".claude/shell-snapshots")
            ]
        case .pip:
            return [home.appendingPathComponent("Library/Caches/pip")]
        case .pnpm:
            return [home.appendingPathComponent("Library/Caches/pnpm")]
        case .cargo:
            return [home.appendingPathComponent(".cargo/registry/cache")]
        case .xcodeDerivedData:
            return [home.appendingPathComponent("Library/Developer/Xcode/DerivedData")]
        }
    }

    var defaultEnabled: Bool {
        switch self {
        case .uv, .npm, .homebrew, .claudeCode: return true
        case .pip, .pnpm, .cargo, .xcodeDerivedData: return false
        }
    }
}

struct CleanerConfig: Codable, Equatable {
    var minUnusedDays: Int
    var intervalHours: Int
    var onlyOnACPower: Bool
    var moveToTrash: Bool
    var enabledTargets: [String]

    static var `default`: CleanerConfig {
        CleanerConfig(
            minUnusedDays: 14,
            intervalHours: 24 * 7, // Weekly
            onlyOnACPower: true,
            moveToTrash: false,
            enabledTargets: CacheTargetID.allCases.filter(\.defaultEnabled).map(\.rawValue)
        )
    }

    func isTargetEnabled(_ id: CacheTargetID) -> Bool {
        enabledTargets.contains(id.rawValue)
    }

    mutating func setTarget(_ id: CacheTargetID, enabled: Bool) {
        if enabled {
            if !enabledTargets.contains(id.rawValue) {
                enabledTargets.append(id.rawValue)
            }
        } else {
            enabledTargets.removeAll { $0 == id.rawValue }
        }
    }
}

struct CacheTargetReport: Identifiable, Equatable {
    let id: CacheTargetID
    let eligibleBytes: Int64
    let eligibleFiles: Int
    let skippedBecauseBusy: Bool
    let cleanedBytes: Int64
}

/// Safe background cache cleaner that only touches stale, unused cache files
/// and automatically skips any target whose owning tool is currently running.
@MainActor
final class CleanerService: ObservableObject {
    @Published private(set) var health: ToolHealth = .idle
    @Published private(set) var reports: [CacheTargetReport] = []
    @Published private(set) var lastRunAt: Date?
    @Published private(set) var totalReclaimableBytes: Int64 = 0
    @Published private(set) var lastCleanedBytes: Int64 = 0

    private let scheduler = EnergyScheduler()
    private var isWorking = false
    private var activeConfig: CleanerConfig = .default

    func apply(enabled: Bool, config: CleanerConfig) {
        activeConfig = config
        scheduler.cancel(identifier: "cleaner.sweep")
        guard enabled else {
            health = .idle
            return
        }
        let interval = TimeInterval(max(6, config.intervalHours) * 3600)
        scheduler.schedule(identifier: "cleaner.sweep", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            guard let self else { return }
            let cfg = await MainActor.run { self.activeConfig }
            if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                OrbitLogger.shared.log(.info, category: "Cleaner", "Skipping background clean while on battery")
                return
            }
            await self.cleanNow(config: cfg, dryRun: false)
        }
        health = .active
    }

    func scan(config: CleanerConfig? = nil) async {
        await cleanNow(config: config ?? activeConfig, dryRun: true)
    }

    func cleanNow(config: CleanerConfig? = nil, dryRun: Bool = false) async {
        let cfg = config ?? activeConfig
        guard !isWorking else { return }
        isWorking = true
        health = .working(dryRun ? "Scanning caches…" : "Cleaning unused caches…")

        let results = await Task.detached(priority: .background) {
            Self.execute(config: cfg, dryRun: dryRun)
        }.value

        reports = results
        totalReclaimableBytes = results.reduce(0) { $0 + $1.eligibleBytes }
        lastCleanedBytes = results.reduce(0) { $0 + $1.cleanedBytes }
        lastRunAt = Date()
        isWorking = false

        let formatted = ByteCountFormatter.string(fromByteCount: dryRun ? totalReclaimableBytes : lastCleanedBytes, countStyle: .file)
        let actionLabel = dryRun ? "Reclaimable" : "Cleaned"
        OrbitLogger.shared.log(.info, category: "Cleaner", "\(actionLabel): \(formatted) (retention \(cfg.minUnusedDays)d)")
        health = .active
    }

    private nonisolated static func execute(config: CleanerConfig, dryRun: Bool) -> [CacheTargetReport] {
        let fm = FileManager.default
        var reports: [CacheTargetReport] = []

        for target in CacheTargetID.allCases where config.isTargetEnabled(target) {
            let busy = target.processNamesToRespect.contains { ProcessRunner.isProcessRunning(named: $0) }
            if busy {
                reports.append(CacheTargetReport(id: target, eligibleBytes: 0, eligibleFiles: 0, skippedBecauseBusy: true, cleanedBytes: 0))
                continue
            }

            var eligibleBytes: Int64 = 0
            var eligibleFiles = 0
            var cleanedBytes: Int64 = 0

            for root in target.paths where fm.fileExists(atPath: root.path) {
                let keys: [URLResourceKey] = [.isRegularFileKey, .contentAccessDateKey, .contentModificationDateKey, .fileSizeKey]
                guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: nil) else {
                    continue
                }

                for case let url as URL in enumerator {
                    guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                          vals.isRegularFile == true else {
                        continue
                    }

                    let access = vals.contentAccessDate ?? vals.contentModificationDate ?? Date()
                    let modified = vals.contentModificationDate ?? access
                    let lastUsed = max(access, modified)

                    guard CleanerPolicy.isEligibleForCleanup(lastUsed: lastUsed, minUnusedDays: config.minUnusedDays) else { continue }
                    let size = Int64(vals.fileSize ?? 0)
                    eligibleBytes += size
                    eligibleFiles += 1

                    if !dryRun {
                        do {
                            if config.moveToTrash {
                                try fm.trashItem(at: url, resultingItemURL: nil)
                            } else {
                                try fm.removeItem(at: url)
                            }
                            cleanedBytes += size
                        } catch {
                            continue
                        }
                    }
                }
            }

            reports.append(CacheTargetReport(
                id: target,
                eligibleBytes: eligibleBytes,
                eligibleFiles: eligibleFiles,
                skippedBecauseBusy: false,
                cleanedBytes: cleanedBytes
            ))
        }
        return reports
    }
}
