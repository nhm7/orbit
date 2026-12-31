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
        case .claudeCode: return "Claude Code Temp Files"
        case .pip: return "pip Cache"
        case .pnpm: return "pnpm Cache"
        case .cargo: return "Cargo Cache"
        case .xcodeDerivedData: return "Xcode Build Files"
        }
    }

    var description: String {
        switch self {
        case .uv: return "Downloaded Python packages you haven't used recently"
        case .npm: return "Old Node.js package downloads"
        case .homebrew: return "Old Homebrew installer downloads"
        case .claudeCode: return "Old debug logs & shell snapshots (never sign-ins or settings)"
        case .pip: return "Old Python package downloads"
        case .pnpm: return "Old pnpm downloaded package data"
        case .cargo: return "Old Rust crate downloads"
        case .xcodeDerivedData: return "Temporary Xcode build folders that can be rebuilt"
        }
    }

    var executableNames: [String] {
        switch self {
        case .uv: return ["uv"]
        case .npm: return ["npm"]
        case .homebrew: return ["brew"]
        case .claudeCode: return ["claude"]
        case .pip: return ["pip", "pip3"]
        case .pnpm: return ["pnpm"]
        case .cargo: return ["cargo"]
        case .xcodeDerivedData: return ["xcodebuild"]
        }
    }

    var processNamesToRespect: [String] {
        switch self {
        case .uv: return ["uv", "uvx"]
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

    /// True only if the owning tool is installed OR its cache folder already exists on this Mac.
    nonisolated func isAvailableOnThisMac() -> Bool {
        let fm = FileManager.default
        if paths.contains(where: { fm.fileExists(atPath: $0.path) }) {
            return true
        }
        return executableNames.contains { ProcessRunner.resolveExecutable($0) != nil }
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
            intervalHours: 24 * 7,
            onlyOnACPower: true,
            moveToTrash: true,
            enabledTargets: CacheTargetID.allCases.filter(\.defaultEnabled).map(\.rawValue)
        )
    }

    init(minUnusedDays: Int, intervalHours: Int, onlyOnACPower: Bool, moveToTrash: Bool, enabledTargets: [String]) {
        self.minUnusedDays = minUnusedDays
        self.intervalHours = intervalHours
        self.onlyOnACPower = onlyOnACPower
        self.moveToTrash = moveToTrash
        self.enabledTargets = enabledTargets
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        minUnusedDays = try c.decodeIfPresent(Int.self, forKey: .minUnusedDays) ?? 14
        intervalHours = try c.decodeIfPresent(Int.self, forKey: .intervalHours) ?? 168
        onlyOnACPower = try c.decodeIfPresent(Bool.self, forKey: .onlyOnACPower) ?? true
        moveToTrash = try c.decodeIfPresent(Bool.self, forKey: .moveToTrash) ?? true
        enabledTargets = try c.decodeIfPresent([String].self, forKey: .enabledTargets)
            ?? CacheTargetID.allCases.filter(\.defaultEnabled).map(\.rawValue)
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
    let errorCount: Int

    var remainingBytes: Int64 {
        max(0, eligibleBytes - cleanedBytes)
    }
}

/// Safe background cache cleaner that only shows tools detected on this Mac,
/// skips running apps, defaults to Trash, and reports accurate disk space freed.
@MainActor
final class CleanerService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var availableTargets: [CacheTargetID] = []
    @Published private(set) var reports: [CacheTargetReport] = []
    @Published private(set) var lastRunAt: Date?
    @Published private(set) var lastActionWasClean = false
    @Published private(set) var totalReclaimableBytes: Int64 = 0
    @Published private(set) var lastCleanedBytes: Int64 = 0

    private let scheduler = EnergyScheduler()
    private var isWorking = false
    private var isEnabled = false
    private var activeConfig: CleanerConfig = .default

    func detectAvailableTargets() async {
        let detected = await Task.detached(priority: .utility) {
            CacheTargetID.allCases.filter { $0.isAvailableOnThisMac() }
        }.value
        availableTargets = detected
    }

    func apply(enabled: Bool, config: CleanerConfig) {
        activeConfig = config
        isEnabled = enabled
        scheduler.cancel(identifier: "cleaner.sweep")
        guard enabled else {
            health = .off
            return
        }
        let interval = TimeInterval(max(6, config.intervalHours) * 3600)
        scheduler.schedule(identifier: "cleaner.sweep", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            guard let self else { return }
            let cfg = await MainActor.run { self.activeConfig }
            if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                OrbitLogger.shared.log(.info, category: "Cleaner", "Skipped scheduled cleanup while on battery")
                return
            }
            await self.cleanNow(config: cfg, dryRun: false)
        }
        health = .active("Scheduled")
    }

    func stop() {
        isEnabled = false
        scheduler.cancel(identifier: "cleaner.sweep")
        health = .off
    }

    func scan(config: CleanerConfig? = nil) async {
        await cleanNow(config: config ?? activeConfig, dryRun: true)
    }

    func cleanNow(config: CleanerConfig? = nil, dryRun: Bool = false) async {
        let cfg = config ?? activeConfig
        guard !isWorking else { return }
        isWorking = true
        health = .working(dryRun ? "Scanning…" : "Cleaning…")

        await detectAvailableTargets()
        let targetsToRun = availableTargets.filter { cfg.isTargetEnabled($0) }

        let results = await Task.detached(priority: .background) {
            Self.execute(targets: targetsToRun, config: cfg, dryRun: dryRun)
        }.value

        reports = results
        lastActionWasClean = !dryRun
        if dryRun {
            totalReclaimableBytes = results.reduce(0) { $0 + $1.eligibleBytes }
        } else {
            lastCleanedBytes = results.reduce(0) { $0 + $1.cleanedBytes }
            totalReclaimableBytes = results.reduce(0) { $0 + $1.remainingBytes }
        }
        lastRunAt = Date()
        isWorking = false

        let totalErrors = results.reduce(0) { $0 + $1.errorCount }
        let formatted = ByteCountFormatter.string(
            fromByteCount: dryRun ? totalReclaimableBytes : lastCleanedBytes,
            countStyle: .file
        )
        let actionLabel = dryRun ? "Ready to remove" : "Cleaned"
        OrbitLogger.shared.log(totalErrors > 0 ? .warning : .info, category: "Cleaner", "\(actionLabel): \(formatted)")
        health = totalErrors > 0 ? .warning("\(totalErrors) skipped") : (isEnabled ? .active("Scheduled") : .off)
    }

    private nonisolated static func execute(
        targets: [CacheTargetID],
        config: CleanerConfig,
        dryRun: Bool
    ) -> [CacheTargetReport] {
        let fm = FileManager.default
        var reports: [CacheTargetReport] = []

        for target in targets {
            let busy = target.processNamesToRespect.contains { ProcessRunner.isProcessRunning(named: $0) }
            if busy {
                reports.append(CacheTargetReport(
                    id: target,
                    eligibleBytes: 0,
                    eligibleFiles: 0,
                    skippedBecauseBusy: true,
                    cleanedBytes: 0,
                    errorCount: 0
                ))
                continue
            }

            var eligibleBytes: Int64 = 0
            var eligibleFiles = 0
            var cleanedBytes: Int64 = 0
            var errorCount = 0

            for root in target.paths where fm.fileExists(atPath: root.path) {
                let keys: [URLResourceKey] = [
                    .isRegularFileKey,
                    .contentAccessDateKey,
                    .contentModificationDateKey,
                    .totalFileAllocatedSizeKey,
                    .fileSizeKey
                ]
                guard let enumerator = fm.enumerator(
                    at: root,
                    includingPropertiesForKeys: keys,
                    options: [],
                    errorHandler: nil
                ) else {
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

                    guard CleanerPolicy.isEligibleForCleanup(lastUsed: lastUsed, minUnusedDays: config.minUnusedDays) else {
                        continue
                    }
                    let size = Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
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
                            errorCount += 1
                        }
                    }
                }
            }

            reports.append(CacheTargetReport(
                id: target,
                eligibleBytes: eligibleBytes,
                eligibleFiles: eligibleFiles,
                skippedBecauseBusy: false,
                cleanedBytes: cleanedBytes,
                errorCount: errorCount
            ))
        }
        return reports
    }
}
