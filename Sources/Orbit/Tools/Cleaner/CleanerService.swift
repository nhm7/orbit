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
        case .uv: return "Prunes unused Python cache entries safely using uv"
        case .npm: return "Verifies and clears stale Node.js cache entries using npm"
        case .homebrew: return "Removes old Homebrew downloads using brew cleanup"
        case .claudeCode: return "Removes old debug logs & shell snapshots (never sign-ins or settings)"
        case .pip: return "Clears downloaded Python package cache via pip"
        case .pnpm: return "Prunes unreferenced pnpm store packages safely"
        case .cargo: return "Removes old Rust crate downloads (whole archive files only)"
        case .xcodeDerivedData: return "Removes whole inactive Xcode build folders"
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
        case .uv: return [home.appendingPathComponent(".cache/uv")]
        case .npm: return [home.appendingPathComponent(".npm/_cacache")]
        case .homebrew: return [home.appendingPathComponent("Library/Caches/Homebrew")]
        case .claudeCode:
            return [
                home.appendingPathComponent(".claude/debug"),
                home.appendingPathComponent(".claude/shell-snapshots")
            ]
        case .pip: return [home.appendingPathComponent("Library/Caches/pip")]
        case .pnpm: return [home.appendingPathComponent("Library/Caches/pnpm")]
        case .cargo: return [home.appendingPathComponent(".cargo/registry/cache")]
        case .xcodeDerivedData: return [home.appendingPathComponent("Library/Developer/Xcode/DerivedData")]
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
        CleanerConfig()
    }

    init(
        minUnusedDays: Int = 14,
        intervalHours: Int = 24 * 7,
        onlyOnACPower: Bool = true,
        moveToTrash: Bool = true,
        enabledTargets: [String] = CacheTargetID.allCases.filter(\.defaultEnabled).map(\.rawValue)
    ) {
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

/// Safe background cache cleaner:
/// - Uses native tool prune commands for structured caches (`uv`, `brew`, `npm`, `pnpm`, `pip`) so internal indices stay intact.
/// - Removes only whole inactive project folders for Xcode `DerivedData`.
/// - Uses age-based deletion/Trash only for flat temp folders (`~/.claude/debug`, `~/.claude/shell-snapshots`).
@MainActor
final class CleanerService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var availableTargets: [CacheTargetID] = []
    @Published private(set) var reports: [CacheTargetReport] = []
    @Published private(set) var lastRunAt: Date?
    @Published private(set) var lastActionWasClean = false
    @Published private(set) var lastScannedMinDays: Int?
    @Published private(set) var totalReclaimableBytes: Int64 = 0
    @Published private(set) var lastCleanedBytes: Int64 = 0

    private let scheduler = EnergyScheduler()
    private var activeTask: Task<Void, Never>?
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
            if !isWorking { health = .off }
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
        if !isWorking { health = .active("Scheduled") }
    }

    func stop() {
        isEnabled = false
        activeTask?.cancel()
        activeTask = nil
        scheduler.cancel(identifier: "cleaner.sweep")
        health = .off
    }

    func cancelActiveRun() {
        activeTask?.cancel()
        activeTask = nil
    }

    func scan(config: CleanerConfig? = nil) async {
        await cleanNow(config: config ?? activeConfig, dryRun: true)
    }

    func cleanNow(config: CleanerConfig? = nil, dryRun: Bool = false) async {
        let cfg = config ?? activeConfig
        guard !isWorking else { return }
        isWorking = true
        health = .working(dryRun ? "Scanning…" : "Cleaning…")

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            await self.detectAvailableTargets()
            let targetsToRun = self.availableTargets.filter { cfg.isTargetEnabled($0) }

            let results = await Self.execute(targets: targetsToRun, config: cfg, dryRun: dryRun)

            self.reports = results
            self.lastActionWasClean = !dryRun
            self.lastScannedMinDays = cfg.minUnusedDays
            if dryRun {
                self.totalReclaimableBytes = results.reduce(0) { $0 + $1.eligibleBytes }
            } else {
                self.lastCleanedBytes = results.reduce(0) { $0 + $1.cleanedBytes }
                self.totalReclaimableBytes = results.reduce(0) { $0 + $1.remainingBytes }
            }
            self.lastRunAt = Date()
            self.isWorking = false
            self.activeTask = nil

            let totalErrors = results.reduce(0) { $0 + $1.errorCount }
            let formatted = ByteCountFormatter.string(
                fromByteCount: dryRun ? self.totalReclaimableBytes : self.lastCleanedBytes,
                countStyle: .file
            )
            let actionLabel = dryRun ? "Ready to remove" : "Cleaned"
            OrbitLogger.shared.log(totalErrors > 0 ? .warning : .info, category: "Cleaner", "\(actionLabel): \(formatted)")
            if totalErrors > 0 {
                self.health = .warning("\(totalErrors) skipped")
            } else {
                self.health = self.isEnabled ? .active("Scheduled") : .off
            }
        }
        activeTask = task
        await task.value
    }

    private nonisolated static func execute(
        targets: [CacheTargetID],
        config: CleanerConfig,
        dryRun: Bool
    ) async -> [CacheTargetReport] {
        let now = Date()
        var reports: [CacheTargetReport] = []

        for target in targets {
            if Task.isCancelled { break }
            let busy = target.processNamesToRespect.contains { ProcessRunner.isProcessRunning(named: $0) }
            if busy {
                reports.append(CacheTargetReport(id: target, eligibleBytes: 0, eligibleFiles: 0, skippedBecauseBusy: true, cleanedBytes: 0, errorCount: 0))
                continue
            }

            switch target {
            case .uv:
                reports.append(await runNativeCacheCleaner(target: target, command: "uv", args: ["cache", "prune"], dryRun: dryRun))
            case .homebrew:
                let days = max(1, config.minUnusedDays)
                let args = dryRun ? ["cleanup", "--dry-run", "--prune=\(days)"] : ["cleanup", "--prune=\(days)"]
                reports.append(await runNativeCacheCleaner(target: target, command: "brew", args: args, dryRun: dryRun))
            case .npm:
                let args = dryRun ? ["cache", "ls"] : ["cache", "verify"]
                reports.append(await runNativeCacheCleaner(target: target, command: "npm", args: args, dryRun: dryRun))
            case .pnpm:
                reports.append(await runNativeCacheCleaner(target: target, command: "pnpm", args: ["store", "prune"], dryRun: dryRun))
            case .pip:
                let args = dryRun ? ["cache", "info"] : ["cache", "purge"]
                reports.append(await runNativeCacheCleaner(target: target, command: "pip3", args: args, dryRun: dryRun))
            case .xcodeDerivedData:
                reports.append(cleanWholeSubdirectories(target: target, minUnusedDays: config.minUnusedDays, moveToTrash: config.moveToTrash, dryRun: dryRun, now: now))
            case .cargo:
                reports.append(cleanFlatFiles(target: target, minUnusedDays: config.minUnusedDays, moveToTrash: config.moveToTrash, dryRun: dryRun, now: now))
            case .claudeCode:
                reports.append(cleanFlatFiles(target: target, minUnusedDays: config.minUnusedDays, moveToTrash: config.moveToTrash, dryRun: dryRun, now: now))
            }
        }
        return reports
    }

    private nonisolated static func runNativeCacheCleaner(
        target: CacheTargetID,
        command: String,
        args: [String],
        dryRun: Bool
    ) async -> CacheTargetReport {
        let beforeBytes = directoryAllocatedBytes(for: target.paths)
        if dryRun {
            return CacheTargetReport(id: target, eligibleBytes: beforeBytes, eligibleFiles: 0, skippedBecauseBusy: false, cleanedBytes: 0, errorCount: 0)
        }
        guard ProcessRunner.resolveExecutable(command) != nil else {
            return CacheTargetReport(id: target, eligibleBytes: 0, eligibleFiles: 0, skippedBecauseBusy: false, cleanedBytes: 0, errorCount: 0)
        }
        let result = await ProcessRunner.run(command, arguments: args, timeout: 180)
        let afterBytes = directoryAllocatedBytes(for: target.paths)
        let freed = max(0, beforeBytes - afterBytes)
        return CacheTargetReport(
            id: target,
            eligibleBytes: beforeBytes,
            eligibleFiles: 0,
            skippedBecauseBusy: false,
            cleanedBytes: freed,
            errorCount: result.succeeded ? 0 : 1
        )
    }

    private nonisolated static func cleanWholeSubdirectories(
        target: CacheTargetID,
        minUnusedDays: Int,
        moveToTrash: Bool,
        dryRun: Bool,
        now: Date
    ) -> CacheTargetReport {
        let fm = FileManager.default
        var eligibleBytes: Int64 = 0
        var eligibleDirs = 0
        var cleanedBytes: Int64 = 0
        var errorCount = 0

        for root in target.paths where fm.fileExists(atPath: root.path) {
            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for dir in children {
                if Task.isCancelled { break }
                guard let vals = try? dir.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                      vals.isDirectory == true,
                      let mod = vals.contentModificationDate,
                      CleanerPolicy.isEligibleForCleanup(lastUsed: mod, minUnusedDays: minUnusedDays, now: now) else {
                    continue
                }
                let size = directoryAllocatedBytes(for: [dir])
                eligibleBytes += size
                eligibleDirs += 1
                if !dryRun {
                    do {
                        if moveToTrash {
                            try fm.trashItem(at: dir, resultingItemURL: nil)
                        } else {
                            try fm.removeItem(at: dir)
                        }
                        cleanedBytes += size
                    } catch {
                        errorCount += 1
                    }
                }
            }
        }
        return CacheTargetReport(id: target, eligibleBytes: eligibleBytes, eligibleFiles: eligibleDirs, skippedBecauseBusy: false, cleanedBytes: cleanedBytes, errorCount: errorCount)
    }

    private nonisolated static func cleanFlatFiles(
        target: CacheTargetID,
        minUnusedDays: Int,
        moveToTrash: Bool,
        dryRun: Bool,
        now: Date
    ) -> CacheTargetReport {
        let fm = FileManager.default
        var eligibleBytes: Int64 = 0
        var eligibleFiles = 0
        var cleanedBytes: Int64 = 0
        var errorCount = 0

        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        for root in target.paths where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: nil) else {
                continue
            }
            for case let url as URL in enumerator {
                if Task.isCancelled { break }
                guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                      vals.isRegularFile == true,
                      let modified = vals.contentModificationDate,
                      CleanerPolicy.isEligibleForCleanup(lastUsed: modified, minUnusedDays: minUnusedDays, now: now) else {
                    continue
                }
                let size = Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
                eligibleBytes += size
                eligibleFiles += 1
                if !dryRun {
                    do {
                        if moveToTrash {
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
        return CacheTargetReport(id: target, eligibleBytes: eligibleBytes, eligibleFiles: eligibleFiles, skippedBecauseBusy: false, cleanedBytes: cleanedBytes, errorCount: errorCount)
    }

    private nonisolated static func directoryAllocatedBytes(for roots: [URL]) -> Int64 {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        var total: Int64 = 0
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: nil) else {
                continue
            }
            for case let url as URL in enumerator {
                guard let vals = try? url.resourceValues(forKeys: Set(keys)), vals.isRegularFile == true else { continue }
                total += Int64(vals.totalFileAllocatedSize ?? vals.fileSize ?? 0)
            }
        }
        return total
    }
}
