import Foundation
import Darwin
import os
import OrbitCore

enum CacheTargetID: String, CaseIterable, Codable, Identifiable, Sendable {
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

    private static func envDirectory(named name: String, fallback: URL) -> URL {
        if let raw = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
           raw.hasPrefix("/"),
           raw != "/",
           !raw.split(separator: "/").contains("..") {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        return fallback
    }

    var paths: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .uv: return [home.appendingPathComponent(".cache/uv")]
        case .npm: return [home.appendingPathComponent(".npm/_cacache")]
        case .homebrew: return [home.appendingPathComponent("Library/Caches/Homebrew")]
        case .claudeCode:
            let claudeDir = Self.envDirectory(named: "CLAUDE_CONFIG_DIR", fallback: home.appendingPathComponent(".claude"))
            return [
                claudeDir.appendingPathComponent("debug"),
                claudeDir.appendingPathComponent("shell-snapshots")
            ]
        case .pip: return [home.appendingPathComponent("Library/Caches/pip")]
        case .pnpm: return [home.appendingPathComponent("Library/Caches/pnpm")]
        case .cargo:
            let cargoHome = Self.envDirectory(named: "CARGO_HOME", fallback: home.appendingPathComponent(".cargo"))
            return [cargoHome.appendingPathComponent("registry/cache")]
        case .xcodeDerivedData: return [home.appendingPathComponent("Library/Developer/Xcode/DerivedData")]
        }
    }

    var defaultEnabled: Bool {
        switch self {
        case .claudeCode: return true
        case .uv, .npm, .homebrew, .pip, .pnpm, .cargo, .xcodeDerivedData: return false
        }
    }

    /// True only if the owning tool is installed OR its cache folder already exists on this Mac.
    nonisolated func isAvailableOnThisMac() -> Bool {
        guard CleanerPolicy.supportsDirectCleanup(targetID: rawValue) else { return false }
        if paths.contains(where: { url in
            guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return vals.isDirectory == true && vals.isSymbolicLink == false
        }) {
            return true
        }
        return executableNames.contains { ProcessRunner.resolveExecutable($0) != nil }
    }
}

struct CleanerConfig: Codable, Equatable, Sendable {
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

struct CacheTargetReport: Identifiable, Equatable, Sendable {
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

/// Cleans only selected files for which the age and Trash settings can be honored.
/// Legacy cache targets remain decodable but are not run.
@MainActor
final class CleanerService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var availableTargets: [CacheTargetID] = []
    @Published private(set) var reports: [CacheTargetReport] = []
    @Published private(set) var lastRunAt: Date?
    @Published private(set) var lastActionWasClean = false
    @Published private(set) var lastRunWasCancelled = false
    @Published private(set) var lastCleanedMovedToTrash: Bool?
    @Published private(set) var lastScannedMinDays: Int?
    @Published private(set) var lastScannedTargets: Set<CacheTargetID>?
    @Published private(set) var lastCleanedBytes: Int64 = 0

    private let scheduler = EnergyScheduler()
    private var activeTask: Task<Void, Never>?
    private var activeRunID: UUID?
    private var activeRunIsScheduled = false
    private var isWorking = false
    private var isEnabled = false
    private var activeConfig: CleanerConfig = .default
    private var lastScheduledIntervalHours: Int?

    func detectAvailableTargets() async {
        let detected = await Task.detached(priority: .utility) {
            CacheTargetID.allCases.filter { $0.isAvailableOnThisMac() }
        }.value
        availableTargets = detected
    }

    func apply(enabled: Bool, config: CleanerConfig) {
        activeConfig = config
        isEnabled = enabled
        guard enabled else {
            scheduler.cancel(identifier: "cleaner.sweep")
            lastScheduledIntervalHours = nil
            if activeRunIsScheduled {
                activeTask?.cancel()
            }
            if !isWorking { health = .off }
            return
        }
        let safeHours = min(max(6, config.intervalHours), 24 * 365)
        if lastScheduledIntervalHours != safeHours {
            let interval = TimeInterval(safeHours) * 3600.0
            scheduler.schedule(identifier: "cleaner.sweep", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
                guard let self else { return }
                let cfg: CleanerConfig? = await MainActor.run {
                    self.isEnabled ? self.activeConfig : nil
                }
                guard let cfg else { return }
                if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                    OrbitLogger.shared.log(.info, category: "Cleaner", "Skipped scheduled cleanup while on battery")
                    return
                }
                await self.cleanNow(config: cfg, dryRun: false, isScheduled: true)
            }
            lastScheduledIntervalHours = safeHours
        }
        if !isWorking { health = .active("Scheduled") }
    }

    func stop() {
        isEnabled = false
        activeRunID = nil
        activeRunIsScheduled = false
        activeTask?.cancel()
        activeTask = nil
        isWorking = false
        scheduler.cancel(identifier: "cleaner.sweep")
        lastScheduledIntervalHours = nil
        health = .off
    }

    func cancelActiveRun() {
        activeTask?.cancel()
    }

    func scan(config: CleanerConfig? = nil) async {
        await cleanNow(config: config ?? activeConfig, dryRun: true, isScheduled: false)
    }

    func cleanNow(config: CleanerConfig? = nil, dryRun: Bool = false, isScheduled: Bool = false) async {
        if isScheduled && !isEnabled { return }
        let cfg = config ?? activeConfig
        guard !isWorking else { return }
        let runID = UUID()
        activeRunID = runID
        activeRunIsScheduled = isScheduled
        isWorking = true
        health = .working(dryRun ? "Scanning…" : "Cleaning…")

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeRunID == runID {
                    self.isWorking = false
                    self.activeTask = nil
                    self.activeRunID = nil
                    self.activeRunIsScheduled = false
                }
            }
            await self.detectAvailableTargets()
            guard self.activeRunID == runID else { return }
            if Task.isCancelled {
                self.reports = []
                self.lastActionWasClean = !dryRun
                if !dryRun {
                    self.lastCleanedBytes = 0
                    self.lastCleanedMovedToTrash = nil
                }
                self.lastRunWasCancelled = true
                self.lastRunAt = Date()
                OrbitLogger.shared.log(.info, category: "Cleaner", dryRun ? "Scan cancelled" : "Cleanup cancelled")
                self.health = self.isEnabled ? .active("Scheduled") : .off
                return
            }
            let targetsToRun = self.availableTargets.filter { cfg.isTargetEnabled($0) }

            let results = await Self.execute(targets: targetsToRun, config: cfg, dryRun: dryRun)
            guard self.activeRunID == runID else { return }

            self.reports = results
            self.lastRunWasCancelled = Task.isCancelled
            self.lastActionWasClean = !dryRun
            if !dryRun {
                self.lastCleanedMovedToTrash = cfg.moveToTrash
            }
            self.lastScannedMinDays = max(1, cfg.minUnusedDays)
            self.lastScannedTargets = Set(targetsToRun)
            if !dryRun {
                self.lastCleanedBytes = results.reduce(0) { $0 + $1.cleanedBytes }
            }
            self.lastRunAt = Date()

            let totalErrors = results.reduce(0) { $0 + $1.errorCount }
            let relevantBytes = dryRun ? results.reduce(0) { $0 + $1.eligibleBytes } : self.lastCleanedBytes
            let formatted = ByteCountFormatter.string(fromByteCount: relevantBytes, countStyle: .file)
            let actionLabel = dryRun ? "Ready to remove" : (cfg.moveToTrash ? "Moved to Trash" : "Cleaned")
            if self.lastRunWasCancelled {
                let errorNote = totalErrors > 0 ? ", \(totalErrors) failed" : ""
                OrbitLogger.shared.log(
                    totalErrors > 0 ? .warning : .info,
                    category: "Cleaner",
                    dryRun ? "Scan cancelled\(errorNote)" : "Cleanup cancelled (\(formatted) removed before stopping\(errorNote))"
                )
                self.health = totalErrors > 0
                    ? .warning(totalErrors == 1 ? "1 failed" : "\(totalErrors) failed")
                    : (self.isEnabled ? .active("Scheduled") : .off)
            } else {
                OrbitLogger.shared.log(totalErrors > 0 ? .warning : .info, category: "Cleaner", "\(actionLabel): \(formatted)")
                if totalErrors > 0 {
                    self.health = .warning(totalErrors == 1 ? "1 failed" : "\(totalErrors) failed")
                } else {
                    self.health = self.isEnabled ? .active("Scheduled") : .off
                }
            }
        }
        activeTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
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
            var busy = false
            var cancelledDuringCheck = false
            for processName in target.processNamesToRespect {
                let check = await ProcessRunner.checkProcessRunning(named: processName)
                if Task.isCancelled {
                    cancelledDuringCheck = true
                    break
                }
                if check != .notRunning {
                    busy = true
                    if check == .unknown {
                        OrbitLogger.shared.log(.warning, category: "Cleaner", "Could not verify whether \(processName) is running; skipping \(target.title) for safety")
                    }
                    break
                }
            }
            if cancelledDuringCheck { break }
            if busy {
                reports.append(CacheTargetReport(id: target, eligibleBytes: 0, eligibleFiles: 0, skippedBecauseBusy: true, cleanedBytes: 0, errorCount: 0))
                OrbitLogger.shared.log(.info, category: "Cleaner", "Skipped \(target.title) because it appears to be running")
                continue
            }

            guard CleanerPolicy.supportsDirectCleanup(targetID: target.rawValue) else { continue }
            let cancelFlag = OSAllocatedUnfairLock(initialState: false)
            let report = await withTaskCancellationHandler {
                await Task.detached(priority: .utility) {
                    cleanFlatFiles(target: target, minUnusedDays: config.minUnusedDays, moveToTrash: config.moveToTrash, dryRun: dryRun, now: now, cancelFlag: cancelFlag)
                }.value
            } onCancel: {
                cancelFlag.withLock { $0 = true }
            }
            reports.append(report)
        }
        return reports
    }

    private nonisolated static func cleanFlatFiles(
        target: CacheTargetID,
        minUnusedDays: Int,
        moveToTrash: Bool,
        dryRun: Bool,
        now: Date,
        cancelFlag: OSAllocatedUnfairLock<Bool>
    ) -> CacheTargetReport {
        var eligibleBytes: Int64 = 0
        var eligibleFiles = 0
        var cleanedBytes: Int64 = 0
        var errorCount = 0

        for rawRoot in target.paths {
            if cancelFlag.withLock({ $0 }) { break }
            // Open root atomically without following symlinks so a swapped root cannot redirect cleanup.
            let rootFD = open(rawRoot.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if rootFD < 0 {
                let err = errno
                if err == ELOOP {
                    OrbitLogger.shared.log(.warning, category: "Cleaner", "Skipped \(rawRoot.path) because it is a symbolic link")
                } else if err != ENOENT && err != ENOTDIR {
                    errorCount += 1
                }
                continue
            }
            var rootStat = stat()
            guard fstat(rootFD, &rootStat) == 0 else {
                close(rootFD)
                errorCount += 1
                continue
            }
            let pinnedRoot = rawRoot.resolvingSymlinksInPath().standardizedFileURL
            var stopRoot = false
            // walkDirectory consumes and closes rootFD unconditionally (via closedir or close on fdopendir failure).
            walkDirectory(
                dirFD: rootFD,
                dirURL: moveToTrash && !dryRun ? pinnedRoot : nil,
                rawRootPath: rawRoot.path,
                rootDev: rootStat.st_dev,
                rootIno: rootStat.st_ino,
                dirChain: [],
                depth: 0,
                target: target,
                minUnusedDays: minUnusedDays,
                moveToTrash: moveToTrash,
                dryRun: dryRun,
                now: now,
                cancelFlag: cancelFlag,
                stopRoot: &stopRoot,
                eligibleBytes: &eligibleBytes,
                eligibleFiles: &eligibleFiles,
                cleanedBytes: &cleanedBytes,
                errorCount: &errorCount
            )
        }
        return CacheTargetReport(id: target, eligibleBytes: eligibleBytes, eligibleFiles: eligibleFiles, skippedBecauseBusy: false, cleanedBytes: cleanedBytes, errorCount: errorCount)
    }

    private nonisolated static func verifyPinnedChain(
        rootPath: String,
        expectedRootDev: dev_t,
        expectedRootIno: ino_t,
        chain: [(name: String, dev: dev_t, ino: ino_t)]
    ) -> Bool {
        var curFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard curFD >= 0 else { return false }
        var st = stat()
        guard fstat(curFD, &st) == 0,
              st.st_dev == expectedRootDev,
              st.st_ino == expectedRootIno else {
            close(curFD)
            return false
        }
        for segment in chain {
            let nextFD = openat(curFD, segment.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(curFD)
            guard nextFD >= 0 else { return false }
            var segStat = stat()
            guard fstat(nextFD, &segStat) == 0,
                  segStat.st_dev == segment.dev,
                  segStat.st_ino == segment.ino else {
                close(nextFD)
                return false
            }
            curFD = nextFD
        }
        close(curFD)
        return true
    }

    private nonisolated static func walkDirectory(
        dirFD: Int32,
        dirURL: URL?,
        rawRootPath: String,
        rootDev: dev_t,
        rootIno: ino_t,
        dirChain: [(name: String, dev: dev_t, ino: ino_t)],
        depth: Int,
        target: CacheTargetID,
        minUnusedDays: Int,
        moveToTrash: Bool,
        dryRun: Bool,
        now: Date,
        cancelFlag: OSAllocatedUnfairLock<Bool>,
        stopRoot: inout Bool,
        eligibleBytes: inout Int64,
        eligibleFiles: inout Int,
        cleanedBytes: inout Int64,
        errorCount: inout Int
    ) {
        guard depth <= 32 else {
            close(dirFD)
            errorCount += 1
            OrbitLogger.shared.log(.warning, category: "Cleaner", "Skipped nested folder deeper than 32 levels in \(target.title)")
            return
        }
        guard let dir = fdopendir(dirFD) else {
            close(dirFD)
            errorCount += 1
            return
        }
        defer { closedir(dir) }
        let curFD = dirfd(dir)
        let fm = FileManager.default

        while true {
            errno = 0
            guard let entry = readdir(dir) else {
                if errno != 0 {
                    let err = errno
                    errorCount += 1
                    OrbitLogger.shared.log(.warning, category: "Cleaner", "Could not finish reading folder in \(target.title): POSIX error \(err)")
                }
                break
            }
            if cancelFlag.withLock({ $0 }) || stopRoot { break }
            let dname = entry.pointee.d_name
            let dnameCapacity = MemoryLayout.size(ofValue: dname)
            let name = withUnsafePointer(to: dname) {
                $0.withMemoryRebound(to: CChar.self, capacity: dnameCapacity) {
                    String(cString: $0)
                }
            }
            if name.isEmpty || name == "." || name == ".." { continue }

            var st = stat()
            guard fstatat(curFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno != ENOENT { errorCount += 1 }
                continue
            }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK { continue }
            if mode == S_IFDIR {
                let subFD = openat(curFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if subFD >= 0 {
                    var subChain = dirChain
                    subChain.append((name: name, dev: st.st_dev, ino: st.st_ino))
                    walkDirectory(
                        dirFD: subFD,
                        dirURL: dirURL?.appendingPathComponent(name, isDirectory: true),
                        rawRootPath: rawRootPath,
                        rootDev: rootDev,
                        rootIno: rootIno,
                        dirChain: subChain,
                        depth: depth + 1,
                        target: target,
                        minUnusedDays: minUnusedDays,
                        moveToTrash: moveToTrash,
                        dryRun: dryRun,
                        now: now,
                        cancelFlag: cancelFlag,
                        stopRoot: &stopRoot,
                        eligibleBytes: &eligibleBytes,
                        eligibleFiles: &eligibleFiles,
                        cleanedBytes: &cleanedBytes,
                        errorCount: &errorCount
                    )
                    if stopRoot { break }
                } else {
                    let err = errno
                    if err == ELOOP {
                        OrbitLogger.shared.log(.warning, category: "Cleaner", "Skipped symbolic link folder \(name) in \(target.title)")
                    } else if err != ENOENT && err != ENOTDIR {
                        errorCount += 1
                    }
                }
                continue
            }
            guard mode == S_IFREG,
                  CleanerPolicy.isAllowedFile(targetID: target.rawValue, name: name, isSymbolicLink: false) else {
                continue
            }
            let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0)
            guard CleanerPolicy.isEligibleForCleanup(lastUsed: modified, minUnusedDays: minUnusedDays, now: now) else {
                continue
            }
            let size: Int64 = st.st_blocks > 0 ? Int64(st.st_blocks) * 512 : max(0, Int64(st.st_size))
            eligibleBytes += size
            eligibleFiles += 1

            guard !dryRun else { continue }
            if moveToTrash {
                // macOS Trash API is URL-only: verify root, every ancestor directory, and leaf fstatat right before moving to Trash.
                guard let fileURL = dirURL?.appendingPathComponent(name, isDirectory: false),
                      verifyPinnedChain(rootPath: rawRootPath, expectedRootDev: rootDev, expectedRootIno: rootIno, chain: dirChain) else {
                    errorCount += 1
                    stopRoot = true
                    OrbitLogger.shared.log(.warning, category: "Cleaner", "Stopped cleaning \(target.title) because a cache folder changed during cleanup")
                    break
                }
                var freshSt = stat()
                guard fstatat(curFD, name, &freshSt, AT_SYMLINK_NOFOLLOW) == 0,
                      (freshSt.st_mode & S_IFMT) == S_IFREG,
                      freshSt.st_dev == st.st_dev,
                      freshSt.st_ino == st.st_ino,
                      freshSt.st_size == st.st_size,
                      freshSt.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec,
                      freshSt.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec else {
                    errorCount += 1
                    OrbitLogger.shared.log(.warning, category: "Cleaner", "Skipped \(name) because it changed between scan and removal")
                    continue
                }
                do {
                    try fm.trashItem(at: fileURL, resultingItemURL: nil)
                    cleanedBytes += size
                } catch {
                    errorCount += 1
                    OrbitLogger.shared.log(.warning, category: "Cleaner", "Could not remove \(name): \(error.localizedDescription)")
                }
            } else {
                // Permanent delete unlinks relative to the pinned O_NOFOLLOW directory descriptor.
                if unlinkat(curFD, name, 0) == 0 {
                    cleanedBytes += size
                } else if errno != ENOENT {
                    let err = errno
                    errorCount += 1
                    OrbitLogger.shared.log(.warning, category: "Cleaner", "Could not remove \(name): POSIX error \(err)")
                }
            }
        }
    }
}
