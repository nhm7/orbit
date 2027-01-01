import Foundation
import AppKit
import os
import OrbitCore

enum UpgradeSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case homebrew
    case homebrewCask
    case claudeCode
    case npmGlobal
    case uvTools
    case macOS

    var id: String { rawValue }

    var label: String {
        switch self {
        case .homebrew: return "Homebrew Command-Line Tools"
        case .homebrewCask: return "Homebrew Apps"
        case .claudeCode: return "Claude Code CLI"
        case .npmGlobal: return "npm Global Tools"
        case .uvTools: return "uv Python Tools"
        case .macOS: return "macOS System Updates"
        }
    }

    var description: String {
        switch self {
        case .homebrew: return "CLI packages installed with brew (formulae)"
        case .homebrewCask: return "Desktop apps installed with brew (casks)"
        case .claudeCode: return "Anthropic's Claude Code terminal tool"
        case .npmGlobal: return "Node.js tools installed globally with npm"
        case .uvTools: return "Python tools installed with uv"
        case .macOS: return "Tracks waiting macOS updates and reminds you"
        }
    }
}

enum UpgradeItemStatus: Equatable, Sendable {
    case eligible
    case coolingDown(hoursRemaining: Int)
    case upgraded
    case failed(String)

    var badgeText: String {
        switch self {
        case .eligible: return "Ready"
        case .coolingDown(let h): return "Waiting \(UpgradePolicy.formatWaitDuration(hours: h))"
        case .upgraded: return "Updated"
        case .failed: return "Failed"
        }
    }

    var errorDetail: String? {
        if case .failed(let msg) = self { return msg }
        return nil
    }
}

struct UpgradeItem: Identifiable, Equatable, Sendable {
    let id: String
    let source: UpgradeSource
    let name: String
    let currentVersion: String
    let latestVersion: String
    let targetVersion: String?
    let installSpec: String?
    let publishedAt: Date?
    var status: UpgradeItemStatus
    let latestIsWaiting: Bool

    init(
        id: String,
        source: UpgradeSource,
        name: String,
        currentVersion: String,
        latestVersion: String,
        targetVersion: String?,
        installSpec: String? = nil,
        publishedAt: Date?,
        status: UpgradeItemStatus,
        latestIsWaiting: Bool = false
    ) {
        self.id = id
        self.source = source
        self.name = name
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.targetVersion = targetVersion
        self.installSpec = installSpec
        self.publishedAt = publishedAt
        self.status = status
        self.latestIsWaiting = latestIsWaiting
    }

    var hasNewerWaitingVersion: Bool {
        guard latestIsWaiting, let targetVersion else { return false }
        return UpgradePolicy.compareVersions(latestVersion, targetVersion) > 0
    }
}

struct UpgradeConfig: Codable, Equatable, Sendable {
    var cooldownHours: Int
    var checkIntervalHours: Int
    var autoUpgradeEnabled: Bool
    var onlyOnACPower: Bool
    var manageHomebrew: Bool
    var manageHomebrewCasks: Bool
    var manageClaudeCode: Bool
    var manageNpmGlobal: Bool
    var manageUvTools: Bool
    var checkMacOSUpdates: Bool
    var macOSReminderDays: Int
    var autoInitiateMacOSUpdate: Bool
    var firstSeenMacOSUpdate: Date?
    var firstSeenMacOSUpdateLabel: String?
    var lastNotifiedMacOSUpdateLabel: String?
    var lastNotifiedMacOSUpdateAt: Date?
    var lastDownloadedMacOSUpdateLabel: String?
    var lastMacOSDownloadAttemptAt: Date?
    var firstSeenHomebrewVersions: [String: Date]

    var enabledSourceIDs: Set<String> {
        var ids = Set<String>()
        if manageHomebrew { ids.insert(UpgradeSource.homebrew.rawValue) }
        if manageHomebrewCasks { ids.insert(UpgradeSource.homebrewCask.rawValue) }
        if manageClaudeCode { ids.insert(UpgradeSource.claudeCode.rawValue) }
        if manageNpmGlobal { ids.insert(UpgradeSource.npmGlobal.rawValue) }
        if manageUvTools { ids.insert(UpgradeSource.uvTools.rawValue) }
        if checkMacOSUpdates { ids.insert(UpgradeSource.macOS.rawValue) }
        return ids
    }

    static var `default`: UpgradeConfig {
        UpgradeConfig()
    }

    init(
        cooldownHours: Int = 24,
        checkIntervalHours: Int = 12,
        autoUpgradeEnabled: Bool = false,
        onlyOnACPower: Bool = true,
        manageHomebrew: Bool = true,
        manageHomebrewCasks: Bool = true,
        manageClaudeCode: Bool = true,
        manageNpmGlobal: Bool = true,
        manageUvTools: Bool = true,
        checkMacOSUpdates: Bool = true,
        macOSReminderDays: Int = 5,
        autoInitiateMacOSUpdate: Bool = false,
        firstSeenMacOSUpdate: Date? = nil,
        firstSeenMacOSUpdateLabel: String? = nil,
        lastNotifiedMacOSUpdateLabel: String? = nil,
        lastNotifiedMacOSUpdateAt: Date? = nil,
        lastDownloadedMacOSUpdateLabel: String? = nil,
        lastMacOSDownloadAttemptAt: Date? = nil,
        firstSeenHomebrewVersions: [String: Date] = [:]
    ) {
        self.cooldownHours = cooldownHours
        self.checkIntervalHours = checkIntervalHours
        self.autoUpgradeEnabled = autoUpgradeEnabled
        self.onlyOnACPower = onlyOnACPower
        self.manageHomebrew = manageHomebrew
        self.manageHomebrewCasks = manageHomebrewCasks
        self.manageClaudeCode = manageClaudeCode
        self.manageNpmGlobal = manageNpmGlobal
        self.manageUvTools = manageUvTools
        self.checkMacOSUpdates = checkMacOSUpdates
        self.macOSReminderDays = macOSReminderDays
        self.autoInitiateMacOSUpdate = autoInitiateMacOSUpdate
        self.firstSeenMacOSUpdate = firstSeenMacOSUpdate
        self.firstSeenMacOSUpdateLabel = firstSeenMacOSUpdateLabel
        self.lastNotifiedMacOSUpdateLabel = lastNotifiedMacOSUpdateLabel
        self.lastNotifiedMacOSUpdateAt = lastNotifiedMacOSUpdateAt
        self.lastDownloadedMacOSUpdateLabel = lastDownloadedMacOSUpdateLabel
        self.lastMacOSDownloadAttemptAt = lastMacOSDownloadAttemptAt
        self.firstSeenHomebrewVersions = firstSeenHomebrewVersions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cooldownHours = try c.decodeIfPresent(Int.self, forKey: .cooldownHours) ?? 24
        checkIntervalHours = try c.decodeIfPresent(Int.self, forKey: .checkIntervalHours) ?? 12
        autoUpgradeEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoUpgradeEnabled) ?? false
        onlyOnACPower = try c.decodeIfPresent(Bool.self, forKey: .onlyOnACPower) ?? true
        manageHomebrew = try c.decodeIfPresent(Bool.self, forKey: .manageHomebrew) ?? true
        manageHomebrewCasks = try c.decodeIfPresent(Bool.self, forKey: .manageHomebrewCasks) ?? true
        manageClaudeCode = try c.decodeIfPresent(Bool.self, forKey: .manageClaudeCode) ?? true
        manageNpmGlobal = try c.decodeIfPresent(Bool.self, forKey: .manageNpmGlobal) ?? true
        manageUvTools = try c.decodeIfPresent(Bool.self, forKey: .manageUvTools) ?? true
        checkMacOSUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkMacOSUpdates) ?? true
        macOSReminderDays = try c.decodeIfPresent(Int.self, forKey: .macOSReminderDays) ?? 5
        autoInitiateMacOSUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoInitiateMacOSUpdate) ?? false
        firstSeenMacOSUpdate = try c.decodeIfPresent(Date.self, forKey: .firstSeenMacOSUpdate)
        firstSeenMacOSUpdateLabel = try c.decodeIfPresent(String.self, forKey: .firstSeenMacOSUpdateLabel)
        lastNotifiedMacOSUpdateLabel = try c.decodeIfPresent(String.self, forKey: .lastNotifiedMacOSUpdateLabel)
        lastNotifiedMacOSUpdateAt = try c.decodeIfPresent(Date.self, forKey: .lastNotifiedMacOSUpdateAt)
        lastDownloadedMacOSUpdateLabel = try c.decodeIfPresent(String.self, forKey: .lastDownloadedMacOSUpdateLabel)
        lastMacOSDownloadAttemptAt = try c.decodeIfPresent(Date.self, forKey: .lastMacOSDownloadAttemptAt)
        firstSeenHomebrewVersions = try c.decodeIfPresent([String: Date].self, forKey: .firstSeenHomebrewVersions) ?? [:]
    }
}

/// Checks only installed local tools and applies safety-delayed upgrades.
/// Tracks first-seen timestamps for Homebrew packages so cooldownHours is genuinely honored.
@MainActor
final class UpgradeService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var items: [UpgradeItem] = []
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var pendingMacOSUpdateLabel: String?
    @Published private(set) var macOSUpdateDaysSeen: Int = 0
    @Published private(set) var installedSources: Set<UpgradeSource> = [.macOS]
    @Published private(set) var claudeCodeInstallMethod: UpgradePolicy.ClaudeCodeInstallMethod = .unknown
    @Published private(set) var statusMessage: String?
    @Published private(set) var statusIsWarning = false

    var enabledItems: [UpgradeItem] {
        let enabled = activeConfig.enabledSourceIDs
        return items.filter { enabled.contains($0.source.rawValue) }
    }

    func isInstallableItem(_ item: UpgradeItem) -> Bool {
        !(item.source == .claudeCode && claudeCodeInstallMethod != .npm)
    }

    var installableEligibleItems: [UpgradeItem] {
        enabledItems.filter {
            guard case .eligible = $0.status else { return false }
            return isInstallableItem($0)
        }
    }

    var isMacOSUpdateDownloaded: Bool {
        guard let label = pendingMacOSUpdateLabel else { return false }
        return activeConfig.lastDownloadedMacOSUpdateLabel == label
    }

    var onConfigPersist: ((UpgradeConfig) -> Bool)?
    var onItemsUpdated: (([UpgradeItem], Set<UpgradeSource>) -> Void)?
    var notificationsEnabledProvider: (() -> Bool)?

    nonisolated static func source(forItemID id: String) -> UpgradeSource? {
        if id.hasPrefix("brew:") { return .homebrew }
        if id.hasPrefix("cask:") { return .homebrewCask }
        if id.hasPrefix("claudeCode:") { return .claudeCode }
        if id.hasPrefix("npmGlobal:") { return .npmGlobal }
        if id.hasPrefix("uv:") { return .uvTools }
        return nil
    }

    @discardableResult
    private func persistConfig(_ updated: UpgradeConfig) -> Bool {
        if onConfigPersist?(updated) == false {
            OrbitLogger.shared.log(.warning, category: "Upgrades", "Could not persist upgrade tracking state to config.json")
            return false
        }
        return true
    }

    nonisolated static func isMacOSUpdateLabel(_ label: String) -> Bool {
        UpgradePolicy.isMacOSUpdateLabel(label)
    }

    func clearStatusMessage() {
        statusMessage = nil
        statusIsWarning = false
    }

    private let scheduler = EnergyScheduler()
    private var activeRunCancel: (@Sendable () -> Void)?
    private var activeRunID: UUID?
    private var activeRunIsScheduled = false
    private var lastScheduledIntervalHours: Int?
    private var isRunning = false
    private var isEnabled = false
    private var activeConfig: UpgradeConfig = .default

    private static let maxConcurrentRegistryRequests = 4
    private static let maxRegistryResponseBytes = 16 * 1024 * 1024
    private static let maxRegistryCacheEntries = 256

    private struct DatedVersion: Sendable {
        let version: String
        let publishedAt: Date
    }

    private struct RegistryCacheEntry: Sendable {
        let etag: String
        let latestVersion: String
        let datedVersions: [DatedVersion]
    }

    private struct RegistryCacheState: Sendable {
        var entries: [URL: RegistryCacheEntry] = [:]
        var order: [URL] = []
    }

    private nonisolated static let registryCache = OSAllocatedUnfairLock<RegistryCacheState>(initialState: RegistryCacheState())

    private final class CappedHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct InFlight {
            let maxBytes: Int
            var buffer = Data()
            var response: HTTPURLResponse?
            let continuation: CheckedContinuation<(data: Data?, response: HTTPURLResponse, notModified: Bool), Error>
        }

        private let state = OSAllocatedUnfairLock<[Int: InFlight]>(initialState: [:])
        private var session: URLSession!

        override init() {
            super.init()
            let cfg = URLSessionConfiguration.ephemeral
            cfg.urlCache = nil
            cfg.httpCookieStorage = nil
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 40
            self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        }

        func fetch(url: URL, etag: String?, maxBytes: Int) async throws -> (data: Data?, response: HTTPURLResponse, notModified: Bool) {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            if let etag, !etag.isEmpty {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            let task = session.dataTask(with: request)
            let taskID = task.taskIdentifier
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let cancelledEarly = state.withLock { map -> Bool in
                        if Task.isCancelled {
                            return true
                        }
                        map[taskID] = InFlight(maxBytes: maxBytes, continuation: continuation)
                        return false
                    }
                    if cancelledEarly {
                        task.cancel()
                        continuation.resume(throwing: CancellationError())
                    } else {
                        task.resume()
                    }
                }
            } onCancel: {
                task.cancel()
            }
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                let removed = state.withLock { $0.removeValue(forKey: dataTask.taskIdentifier) }
                completionHandler(.cancel)
                removed?.continuation.resume(throwing: URLError(.badServerResponse))
                return
            }
            if http.statusCode != 200 && http.statusCode != 304 {
                let removed = state.withLock { $0.removeValue(forKey: dataTask.taskIdentifier) }
                completionHandler(.cancel)
                removed?.continuation.resume(returning: (nil, http, false))
                return
            }
            let expectedLength = http.expectedContentLength
            let removedForSize: InFlight? = state.withLock { map in
                guard var entry = map[dataTask.taskIdentifier] else { return nil }
                if expectedLength > Int64(entry.maxBytes) {
                    return map.removeValue(forKey: dataTask.taskIdentifier)
                }
                entry.response = http
                map[dataTask.taskIdentifier] = entry
                return nil
            }
            if let removedForSize {
                completionHandler(.cancel)
                removedForSize.continuation.resume(throwing: URLError(.dataLengthExceedsMaximum))
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let exceeded = state.withLock { map -> InFlight? in
                guard var entry = map[dataTask.taskIdentifier] else { return nil }
                if entry.buffer.count + data.count > entry.maxBytes {
                    return map.removeValue(forKey: dataTask.taskIdentifier)
                }
                entry.buffer.append(data)
                map[dataTask.taskIdentifier] = entry
                return nil
            }
            if let exceeded {
                dataTask.cancel()
                exceeded.continuation.resume(throwing: URLError(.dataLengthExceedsMaximum))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let entry = state.withLock { $0.removeValue(forKey: task.taskIdentifier) }
            guard let entry else { return }
            if let error {
                entry.continuation.resume(throwing: error)
                return
            }
            guard let http = entry.response else {
                entry.continuation.resume(throwing: URLError(.badServerResponse))
                return
            }
            if http.statusCode == 304 {
                entry.continuation.resume(returning: (nil, http, true))
            } else {
                entry.continuation.resume(returning: (entry.buffer, http, false))
            }
        }
    }

    private nonisolated static let cappedClient = CappedHTTPClient()

    private nonisolated static func cachedRegistryEntry(for url: URL) -> RegistryCacheEntry? {
        registryCache.withLock { cache in
            guard let entry = cache.entries[url] else { return nil }
            if let existingIndex = cache.order.firstIndex(of: url) {
                cache.order.remove(at: existingIndex)
                cache.order.append(url)
            }
            return entry
        }
    }

    private nonisolated static func storeRegistryCache(_ entry: RegistryCacheEntry, for url: URL) {
        guard !entry.etag.isEmpty else { return }
        registryCache.withLock { cache in
            if let existingIndex = cache.order.firstIndex(of: url) {
                cache.order.remove(at: existingIndex)
            } else if cache.entries.count >= maxRegistryCacheEntries, let oldest = cache.order.first {
                cache.order.removeFirst()
                cache.entries.removeValue(forKey: oldest)
            }
            cache.entries[url] = entry
            cache.order.append(url)
        }
    }

    func detectInstalledSources() async {
        let detected = await Task.detached(priority: .utility) { () -> (Set<UpgradeSource>, UpgradePolicy.ClaudeCodeInstallMethod) in
            var sources: Set<UpgradeSource> = [.macOS]
            if ProcessRunner.resolveExecutable("brew") != nil {
                sources.insert(.homebrew)
                sources.insert(.homebrewCask)
            }
            if ProcessRunner.resolveExecutable("npm") != nil {
                sources.insert(.npmGlobal)
            }
            var claudeMethod: UpgradePolicy.ClaudeCodeInstallMethod = .unknown
            if let claudePath = ProcessRunner.resolveExecutable("claude") {
                let resolved = URL(fileURLWithPath: claudePath).resolvingSymlinksInPath().path
                claudeMethod = UpgradePolicy.classifyClaudeCodeInstall(resolvedExecutablePath: resolved)
                // Avoid double-reporting Homebrew cask installs (already tracked via .homebrewCask).
                if claudeMethod != .homebrewCask {
                    sources.insert(.claudeCode)
                }
            }
            if ProcessRunner.resolveExecutable("uv") != nil {
                sources.insert(.uvTools)
            }
            return (sources, claudeMethod)
        }.value
        installedSources = detected.0
        claudeCodeInstallMethod = detected.1
    }

    func apply(enabled: Bool, config: UpgradeConfig) {
        let previousCooldownHours = activeConfig.cooldownHours
        activeConfig = config
        isEnabled = enabled
        if config.cooldownHours > previousCooldownHours {
            let now = Date()
            var changed = false
            for idx in items.indices {
                guard case .eligible = items[idx].status else { continue }
                let decision = UpgradePolicy.evaluateCooldown(
                    publishedAt: items[idx].publishedAt,
                    cooldownHours: config.cooldownHours,
                    now: now,
                    failClosedWhenUnknown: true
                )
                if case .coolingDown(let hoursRemaining) = decision {
                    items[idx].status = .coolingDown(hoursRemaining: hoursRemaining)
                    changed = true
                }
            }
            if changed {
                onItemsUpdated?(items, [])
            }
        }
        guard enabled else {
            scheduler.cancel(identifier: "upgrade.check")
            lastScheduledIntervalHours = nil
            if activeRunIsScheduled {
                activeRunCancel?()
            }
            if !isRunning { health = .off }
            return
        }
        let safeHours = min(max(1, config.checkIntervalHours), 24 * 365)
        if lastScheduledIntervalHours != safeHours {
            let interval = TimeInterval(safeHours) * 3600.0
            scheduler.schedule(identifier: "upgrade.check", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
                guard let self else { return }
                let cfg: UpgradeConfig? = await MainActor.run {
                    self.isEnabled ? self.activeConfig : nil
                }
                guard let cfg else { return }
                if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                    OrbitLogger.shared.log(.info, category: "Upgrades", "Skipped scheduled check while on battery power")
                    return
                }
                let completed = await self.checkForUpdates(config: cfg, allowMacOSAutoDownload: true, isScheduled: true)
                guard completed else { return }
                let autoConfig: UpgradeConfig? = await MainActor.run {
                    (self.isEnabled && self.activeConfig.autoUpgradeEnabled) ? self.activeConfig : nil
                }
                if let autoConfig {
                    await self.upgradeEligible(config: autoConfig, automatic: true, isScheduled: true)
                }
            }
            lastScheduledIntervalHours = safeHours
        }
        if !isRunning { updateHealthFromItems() }
    }

    func stop() {
        isEnabled = false
        activeRunID = nil
        activeRunIsScheduled = false
        activeRunCancel?()
        activeRunCancel = nil
        isRunning = false
        scheduler.cancel(identifier: "upgrade.check")
        lastScheduledIntervalHours = nil
        health = .off
    }

    func cancelActiveRun() {
        activeRunCancel?()
    }

    @discardableResult
    func checkForUpdates(config: UpgradeConfig? = nil, allowMacOSAutoDownload: Bool = false, isScheduled: Bool = false) async -> Bool {
        if isScheduled && !isEnabled { return false }
        guard !isRunning else { return false }
        let initialConfig = config ?? activeConfig
        let runID = UUID()
        activeRunID = runID
        activeRunIsScheduled = isScheduled
        isRunning = true
        statusMessage = nil
        statusIsWarning = false
        health = .working("Checking…")

        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            var cfg = initialConfig
            var checkHadWarnings = false
            var startedMacOSDownload = false
            defer {
                if self.activeRunID == runID {
                    self.isRunning = false
                    self.activeRunCancel = nil
                    self.activeRunID = nil
                    self.activeRunIsScheduled = false
                    if Task.isCancelled {
                        let cancelNote = startedMacOSDownload ? "macOS download cancelled." : "Update check cancelled."
                        if checkHadWarnings {
                            self.appendStatusMessage(cancelNote, isWarning: true)
                        } else {
                            self.statusMessage = cancelNote
                            self.statusIsWarning = false
                        }
                        self.updateHealthFromItems()
                    } else {
                        self.updateHealthFromItems()
                        if checkHadWarnings {
                            if case .warning = self.health {
                                // Keep actionable warning badge (e.g. "2 ready" or "1 failed"); banner shows partial-check warning.
                            } else {
                                self.health = .warning("Some checks failed")
                            }
                        }
                    }
                }
            }

            await self.detectInstalledSources()
            guard self.activeRunID == runID, !Task.isCancelled else { return false }

            var discovered: [UpgradeItem] = []
            var checkWarnings: [String] = []
            var succeededSources: Set<UpgradeSource> = []
            var shouldAutoDownloadMacOS = false
            let offlineBreaker = OSAllocatedUnfairLock<Bool>(initialState: false)
            let npmBreaker = OSAllocatedUnfairLock<Bool>(initialState: false)
            let pypiBreaker = OSAllocatedUnfairLock<Bool>(initialState: false)

            if (cfg.manageHomebrew || cfg.manageHomebrewCasks) && self.installedSources.contains(.homebrew) {
                let (brewItems, updatedFirstSeen, warning) = await self.checkHomebrew(
                    includeFormulae: cfg.manageHomebrew,
                    includeCasks: cfg.manageHomebrewCasks,
                    cooldownHours: cfg.cooldownHours,
                    existingFirstSeen: cfg.firstSeenHomebrewVersions
                )
                guard self.activeRunID == runID, !Task.isCancelled else { return false }
                discovered.append(contentsOf: brewItems)
                if updatedFirstSeen != cfg.firstSeenHomebrewVersions {
                    cfg.firstSeenHomebrewVersions = updatedFirstSeen
                    self.activeConfig.firstSeenHomebrewVersions = updatedFirstSeen
                    self.persistConfig(self.activeConfig)
                }
                if let warning {
                    checkWarnings.append(warning)
                } else {
                    if cfg.manageHomebrew { succeededSources.insert(.homebrew) }
                    if cfg.manageHomebrewCasks { succeededSources.insert(.homebrewCask) }
                }
            }

            if cfg.manageClaudeCode && self.installedSources.contains(.claudeCode) {
                let result = await Self.checkClaudeCode(
                    installMethod: self.claudeCodeInstallMethod,
                    cooldownHours: cfg.cooldownHours,
                    offlineBreaker: offlineBreaker,
                    registryBreaker: npmBreaker
                )
                guard self.activeRunID == runID, !Task.isCancelled else { return false }
                if let item = result.item { discovered.append(item) }
                if result.failed {
                    let msg = "Couldn't check Claude Code updates."
                    checkWarnings.append(msg)
                    OrbitLogger.shared.log(.warning, category: "Upgrades", msg)
                } else {
                    succeededSources.insert(.claudeCode)
                }
            }

            if cfg.manageNpmGlobal && self.installedSources.contains(.npmGlobal) {
                let skipClaudeCode = cfg.manageClaudeCode && self.installedSources.contains(.claudeCode)
                let (npmItems, warning) = await self.checkGlobalNpm(
                    cooldownHours: cfg.cooldownHours,
                    skipClaudeCode: skipClaudeCode,
                    offlineBreaker: offlineBreaker,
                    registryBreaker: npmBreaker
                )
                guard self.activeRunID == runID, !Task.isCancelled else { return false }
                discovered.append(contentsOf: npmItems)
                if let warning {
                    checkWarnings.append(warning)
                    OrbitLogger.shared.log(.warning, category: "Upgrades", warning)
                } else {
                    succeededSources.insert(.npmGlobal)
                }
            }

            if cfg.manageUvTools && self.installedSources.contains(.uvTools) {
                let (uvItems, warning) = await self.checkUvTools(
                    cooldownHours: cfg.cooldownHours,
                    offlineBreaker: offlineBreaker,
                    registryBreaker: pypiBreaker
                )
                guard self.activeRunID == runID, !Task.isCancelled else { return false }
                discovered.append(contentsOf: uvItems)
                if let warning {
                    checkWarnings.append(warning)
                    OrbitLogger.shared.log(.warning, category: "Upgrades", warning)
                } else {
                    succeededSources.insert(.uvTools)
                }
            }

            if cfg.checkMacOSUpdates {
                let canAutoDownloadNow: () -> Bool = {
                    allowMacOSAutoDownload
                        && self.isEnabled
                        && self.activeConfig.checkMacOSUpdates
                        && self.activeConfig.autoInitiateMacOSUpdate
                        && (!self.activeConfig.onlyOnACPower || EnergyScheduler.isOnACPower())
                }
                let macOSSnapshot = self.activeConfig
                let (updatedCfg, wantsDownload, warning) = await self.checkMacOS(config: macOSSnapshot, allowAutoDownload: canAutoDownloadNow())
                guard self.activeRunID == runID else { return false }
                // Persist notification/first-seen timestamps even if cancelled right after delivery to prevent duplicates.
                if updatedCfg != macOSSnapshot {
                    cfg = updatedCfg
                    self.activeConfig.firstSeenMacOSUpdate = updatedCfg.firstSeenMacOSUpdate
                    self.activeConfig.firstSeenMacOSUpdateLabel = updatedCfg.firstSeenMacOSUpdateLabel
                    self.activeConfig.lastNotifiedMacOSUpdateLabel = updatedCfg.lastNotifiedMacOSUpdateLabel
                    self.activeConfig.lastNotifiedMacOSUpdateAt = updatedCfg.lastNotifiedMacOSUpdateAt
                    self.activeConfig.lastDownloadedMacOSUpdateLabel = updatedCfg.lastDownloadedMacOSUpdateLabel
                    self.activeConfig.lastMacOSDownloadAttemptAt = updatedCfg.lastMacOSDownloadAttemptAt
                    self.persistConfig(self.activeConfig)
                }
                guard !Task.isCancelled else { return false }
                // Re-check power and user toggles after softwareupdate --list finishes.
                shouldAutoDownloadMacOS = wantsDownload && canAutoDownloadNow()
                if wantsDownload && !shouldAutoDownloadMacOS {
                    let reminderCfg = await self.sendMacOSWaitingReminderIfNeeded(config: self.activeConfig, label: self.pendingMacOSUpdateLabel, days: self.macOSUpdateDaysSeen)
                    if reminderCfg != self.activeConfig {
                        self.activeConfig.lastNotifiedMacOSUpdateLabel = reminderCfg.lastNotifiedMacOSUpdateLabel
                        self.activeConfig.lastNotifiedMacOSUpdateAt = reminderCfg.lastNotifiedMacOSUpdateAt
                        self.persistConfig(self.activeConfig)
                    }
                }
                if let warning {
                    checkWarnings.append(warning)
                    OrbitLogger.shared.log(.warning, category: "Upgrades", warning)
                } else {
                    succeededSources.insert(.macOS)
                }
            } else {
                self.pendingMacOSUpdateLabel = nil
                self.macOSUpdateDaysSeen = 0
            }

            // Keep previously discovered items for sources that failed transiently this run (matching deselectedUpgradeIDs retention).
            let enabledIDs = cfg.enabledSourceIDs
            let preservedStale = self.items.filter { item in
                !succeededSources.contains(item.source)
                    && enabledIDs.contains(item.source.rawValue)
                    && !discovered.contains(where: { $0.id == item.id })
            }
            let mergedItems = (discovered + preservedStale).sorted {
                if $0.source.rawValue != $1.source.rawValue { return $0.source.rawValue < $1.source.rawValue }
                return $0.name < $1.name
            }
            self.items = mergedItems
            self.onItemsUpdated?(mergedItems, succeededSources)
            self.lastCheckedAt = Date()
            if !checkWarnings.isEmpty {
                checkHadWarnings = true
                self.statusIsWarning = true
                self.statusMessage = checkWarnings.joined(separator: " ")
            }

            if shouldAutoDownloadMacOS {
                startedMacOSDownload = true
                let downloaded = await self.performMacOSUpdateDownload(label: self.pendingMacOSUpdateLabel, openSettingsOnFailure: false, runID: runID)
                if Task.isCancelled || self.activeRunID != runID { return false }
                if !downloaded {
                    let reminderCfg = await self.sendMacOSWaitingReminderIfNeeded(config: self.activeConfig, label: self.pendingMacOSUpdateLabel, days: self.macOSUpdateDaysSeen)
                    if reminderCfg != self.activeConfig {
                        self.activeConfig.lastNotifiedMacOSUpdateLabel = reminderCfg.lastNotifiedMacOSUpdateLabel
                        self.activeConfig.lastNotifiedMacOSUpdateAt = reminderCfg.lastNotifiedMacOSUpdateAt
                        self.persistConfig(self.activeConfig)
                    }
                }
            }

            let scoped = self.enabledItems
            let eligibleCount = self.installableEligibleItems.count
            let waitingCount = scoped.filter { if case .coolingDown = $0.status { return true }; return false }.count
            OrbitLogger.shared.log(.info, category: "Upgrades", "Check finished: \(eligibleCount) ready, \(waitingCount) waiting")
            return true
        }
        activeRunCancel = { task.cancel() }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func upgradeEligible(
        config: UpgradeConfig? = nil,
        selectedIDs: Set<String>? = nil,
        ignoreBattery: Bool = false,
        automatic: Bool = false,
        isScheduled: Bool = false
    ) async {
        if isScheduled && !isEnabled { return }
        let cfg = config ?? activeConfig
        guard !isRunning else { return }
        if !ignoreBattery && cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
            if isScheduled || automatic {
                OrbitLogger.shared.log(.info, category: "Upgrades", "Skipped scheduled upgrade while on battery")
                return
            }
            statusIsWarning = true
            statusMessage = "Plug in your Mac to install updates, or turn off \"Only run scheduled checks and installs when plugged into power\"."
            health = .warning("On battery")
            return
        }

        let runID = UUID()
        activeRunID = runID
        activeRunIsScheduled = isScheduled
        isRunning = true
        statusMessage = nil
        statusIsWarning = false
        health = .working("Updating…")

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeRunID == runID {
                    self.isRunning = false
                    self.activeRunCancel = nil
                    self.activeRunID = nil
                    self.activeRunIsScheduled = false
                    if Task.isCancelled {
                        self.statusMessage = "Update cancelled."
                        self.statusIsWarning = false
                    }
                    self.updateHealthFromItems()
                }
            }

            for idx in self.items.indices {
                if Task.isCancelled || self.activeRunID != runID { break }
                if !ignoreBattery && self.activeConfig.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                    self.appendStatusMessage("Paused remaining updates because your Mac switched to battery power.", isWarning: true)
                    OrbitLogger.shared.log(.info, category: "Upgrades", "Paused remaining upgrades after switching to battery power")
                    break
                }
                let item = self.items[idx]
                if let selectedIDs, !selectedIDs.contains(item.id) { continue }
                guard case .eligible = item.status else { continue }
                guard self.isInstallableItem(item) else { continue }
                if automatic && (!self.isEnabled || !self.activeConfig.autoUpgradeEnabled) { break }
                let recheck = UpgradePolicy.evaluateCooldown(
                    publishedAt: item.publishedAt,
                    cooldownHours: self.activeConfig.cooldownHours,
                    failClosedWhenUnknown: true
                )
                guard case .eligible = recheck else {
                    if case .coolingDown(let hoursRemaining) = recheck {
                        self.items[idx].status = .coolingDown(hoursRemaining: hoursRemaining)
                    }
                    continue
                }
                guard UpgradePolicy.shouldInstall(sourceID: item.source.rawValue, enabledSourceIDs: self.activeConfig.enabledSourceIDs,
                                                  automatic: automatic, targetVersion: item.targetVersion) else { continue }

                guard UpgradePolicy.isSafePackageSpec(item.installSpec ?? item.name) else {
                    self.items[idx].status = .failed("Skipped unsafe package identifier.")
                    continue
                }

                let result: CommandResult
                switch item.source {
                case .homebrew:
                    result = await ProcessRunner.run("brew", arguments: ["upgrade", "--formula", "--", item.name], timeout: 300)
                case .homebrewCask:
                    result = await ProcessRunner.run("brew", arguments: ["upgrade", "--cask", "--", item.name], timeout: 300)
                case .claudeCode:
                    if self.claudeCodeInstallMethod == .npm {
                        guard let target = item.targetVersion, UpgradePolicy.isSafeVersion(target) else {
                            self.items[idx].status = .failed("No verified target version available.")
                            continue
                        }
                        result = await ProcessRunner.run("npm", arguments: ["install", "-g", "--", "@anthropic-ai/claude-code@\(target)"], timeout: 240)
                    } else {
                        let msg = self.claudeCodeInstallMethod == .native
                            ? "Native Claude Code installs cannot pin versions; run \"claude update\" in Terminal."
                            : "Update Claude Code manually using the installer or package manager you originally used."
                        self.items[idx].status = .failed(msg)
                        OrbitLogger.shared.log(.info, category: "Upgrades", "Skipped automatic update for non-npm Claude Code")
                        continue
                    }
                case .npmGlobal:
                    guard let target = item.targetVersion, UpgradePolicy.isSafeVersion(target) else {
                        self.items[idx].status = .failed("No verified target version available.")
                        continue
                    }
                    result = await ProcessRunner.run("npm", arguments: ["install", "-g", "--", "\(item.name)@\(target)"], timeout: 240)
                case .uvTools:
                    guard let target = item.targetVersion, UpgradePolicy.isSafeVersion(target) else {
                        self.items[idx].status = .failed("No verified target version available.")
                        continue
                    }
                    let spec = item.installSpec ?? item.name
                    result = await ProcessRunner.run("uv", arguments: ["tool", "install", "--upgrade", "--", "\(spec)==\(target)"], timeout: 240)
                case .macOS:
                    continue
                }

                guard self.activeRunID == runID else { return }
                if Task.isCancelled { break }

                if result.succeeded {
                    self.items[idx].status = .upgraded
                    OrbitLogger.shared.log(.info, category: "Upgrades", "Update command completed for \(item.name)")
                } else {
                    let rawErr = result.stderr.isEmpty ? result.stdout : result.stderr
                    let errText = rawErr.isEmpty ? "Update command failed (exit \(result.exitCode))" : rawErr
                    self.items[idx].status = .failed(errText)
                    OrbitLogger.shared.log(.error, category: "Upgrades", "Failed updating \(item.name): \(errText)")
                }
            }
        }
        activeRunCancel = { task.cancel() }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func openMacOSSoftwareUpdateSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func initiateMacOSUpdateDownload() async {
        guard !isRunning else { return }
        let runID = UUID()
        activeRunID = runID
        activeRunIsScheduled = false
        isRunning = true
        statusMessage = nil
        statusIsWarning = false
        health = .working("Downloading macOS update…")

        let task = Task { [weak self] () -> Void in
            guard let self else { return }
            defer {
                if self.activeRunID == runID {
                    self.isRunning = false
                    self.activeRunCancel = nil
                    self.activeRunID = nil
                    self.activeRunIsScheduled = false
                    if Task.isCancelled {
                        self.statusMessage = "macOS download cancelled."
                        self.statusIsWarning = false
                    }
                    self.updateHealthFromItems()
                }
            }
            _ = await self.performMacOSUpdateDownload(label: self.pendingMacOSUpdateLabel, openSettingsOnFailure: true, runID: runID)
        }
        activeRunCancel = { task.cancel() }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @discardableResult
    private func performMacOSUpdateDownload(label: String?, openSettingsOnFailure: Bool, runID: UUID) async -> Bool {
        guard UpgradePolicy.isSafeMacOSUpdateLabel(label), let label else {
            let msg = "Skipped downloading macOS update because the update label was missing or unexpected."
            OrbitLogger.shared.log(.warning, category: "Upgrades", msg)
            statusIsWarning = true
            statusMessage = msg
            return false
        }
        let previousAttempt = activeConfig.lastMacOSDownloadAttemptAt
        var cfg = activeConfig
        cfg.lastMacOSDownloadAttemptAt = Date()
        activeConfig = cfg
        persistConfig(cfg)

        health = .working("Downloading macOS update…")
        let result = await ProcessRunner.run("/usr/sbin/softwareupdate", arguments: ["--download", label], timeout: 3600)
        if Task.isCancelled {
            var reverted = activeConfig
            reverted.lastMacOSDownloadAttemptAt = previousAttempt
            activeConfig = reverted
            persistConfig(reverted)
            return false
        }
        guard activeRunID == runID else { return false }
        let isMacOS = Self.isMacOSUpdateLabel(label)
        if result.succeeded {
            var updated = activeConfig
            updated.lastDownloadedMacOSUpdateLabel = label
            activeConfig = updated
            persistConfig(updated)
            let msg = isMacOS
                ? "macOS update downloaded. Open System Settings to finish installing."
                : "Software update downloaded. Open System Settings to finish installing."
            appendStatusMessage(msg, isWarning: false)
            OrbitLogger.shared.log(.info, category: "Upgrades", msg)
            let delivered = await NotificationService.shared.send(
                title: isMacOS ? "macOS Update Ready" : "Software Update Ready",
                body: "Downloaded and ready to install in System Settings.",
                enabled: notificationsEnabledProvider?() ?? false,
                identifier: "dev.nhm7.orbit.macos-update"
            )
            if delivered, activeRunID == runID {
                var notified = activeConfig
                notified.lastNotifiedMacOSUpdateLabel = label
                notified.lastNotifiedMacOSUpdateAt = Date()
                activeConfig = notified
                persistConfig(notified)
            }
            return true
        } else {
            let msg = openSettingsOnFailure
                ? "Couldn't download automatically — opening System Settings instead."
                : "Couldn't download the update automatically. Open System Settings to update."
            appendStatusMessage(msg, isWarning: true)
            OrbitLogger.shared.log(.warning, category: "Upgrades", "Software update download failed: \(result.stderr)")
            if openSettingsOnFailure {
                openMacOSSoftwareUpdateSettings()
            }
            return false
        }
    }

    private func appendStatusMessage(_ message: String, isWarning: Bool) {
        if let existing = statusMessage, !existing.isEmpty {
            statusMessage = "\(existing) \(message)"
        } else {
            statusMessage = message
        }
        statusIsWarning = statusIsWarning || isWarning
    }

    private func updateHealthFromItems() {
        let scoped = enabledItems
        let failedCount = scoped.filter { if case .failed = $0.status { return true }; return false }.count
        let eligibleCount = installableEligibleItems.count
        let manualReadyCount = scoped.filter {
            guard case .eligible = $0.status else { return false }
            return !isInstallableItem($0)
        }.count
        let waitingCount = scoped.filter { if case .coolingDown = $0.status { return true }; return false }.count

        if failedCount > 0 {
            health = .warning(failedCount == 1 ? "1 failed" : "\(failedCount) failed")
        } else if eligibleCount > 0 {
            health = .warning(waitingCount > 0 ? "\(eligibleCount) ready · \(waitingCount) waiting" : "\(eligibleCount) ready")
        } else if manualReadyCount > 0 {
            health = .warning(manualReadyCount == 1 ? "1 manual" : "\(manualReadyCount) manual")
        } else if waitingCount > 0 {
            health = .active("\(waitingCount) waiting")
        } else if activeConfig.checkMacOSUpdates, let macLabel = pendingMacOSUpdateLabel {
            let isMacOS = Self.isMacOSUpdateLabel(macLabel)
            let noun = isMacOS ? "macOS update" : "Software update"
            if macOSUpdateDaysSeen >= max(1, activeConfig.macOSReminderDays) {
                health = .warning(isMacOSUpdateDownloaded ? "\(noun) ready" : noun)
            } else {
                health = .active(isMacOSUpdateDownloaded ? "\(noun) downloaded" : "\(noun) available")
            }
        } else {
            health = isEnabled ? .active("Up to date") : .off
        }
    }

    // MARK: - Homebrew (first-seen cooldown tracking)

    private func checkHomebrew(
        includeFormulae: Bool,
        includeCasks: Bool,
        cooldownHours: Int,
        existingFirstSeen: [String: Date]
    ) async -> ([UpgradeItem], [String: Date], String?) {
        guard ProcessRunner.resolveExecutable("brew") != nil else { return ([], existingFirstSeen, nil) }
        var warning: String?
        let updateRes = await ProcessRunner.run("brew", arguments: ["update", "--quiet"], timeout: 90)
        guard !Task.isCancelled else { return ([], existingFirstSeen, nil) }
        if !updateRes.succeeded {
            warning = "Homebrew index refresh failed; results may be outdated."
            OrbitLogger.shared.log(.warning, category: "Upgrades", "brew update failed: \(updateRes.stderr)")
        }
        let res = await ProcessRunner.run("brew", arguments: ["outdated", "--json=v2"], timeout: 60)
        guard !Task.isCancelled else { return ([], existingFirstSeen, nil) }
        guard res.succeeded,
              let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let msg = "Couldn't check Homebrew updates."
            OrbitLogger.shared.log(.warning, category: "Upgrades", "\(msg) \(res.stderr)")
            return ([], existingFirstSeen, msg)
        }

        let now = Date()
        var nextFirstSeen: [String: Date] = [:]
        // Preserve cooldown timestamps for disabled Homebrew sections so toggling one off doesn't reset waits.
        for (key, value) in existingFirstSeen {
            if (!includeFormulae && key.hasPrefix("brew:")) || (!includeCasks && key.hasPrefix("cask:")) {
                nextFirstSeen[key] = value
            }
        }
        var items: [UpgradeItem] = []

        func appendEntry(id: String, source: UpgradeSource, name: String, installed: String, latest: String) {
            guard UpgradePolicy.isSafePackageSpec(name),
                  UpgradePolicy.compareVersions(latest, installed) > 0 else { return }
            let key = "\(id)@\(latest)"
            let seenAt = existingFirstSeen[key].map { min($0, now) } ?? now
            nextFirstSeen[key] = seenAt

            let decision = UpgradePolicy.evaluateCooldown(
                publishedAt: seenAt,
                cooldownHours: cooldownHours,
                now: now,
                failClosedWhenUnknown: true
            )
            let status: UpgradeItemStatus
            switch decision {
            case .eligible: status = .eligible
            case .coolingDown(let hours): status = .coolingDown(hoursRemaining: hours)
            }
            items.append(UpgradeItem(
                id: id,
                source: source,
                name: name,
                currentVersion: installed,
                latestVersion: latest,
                targetVersion: status == .eligible ? latest : nil,
                publishedAt: seenAt,
                status: status
            ))
        }

        if includeFormulae, let formulae = json["formulae"] as? [[String: Any]] {
            for f in formulae {
                if (f["pinned"] as? Bool) == true { continue }
                guard let name = f["name"] as? String,
                      let installedList = f["installed_versions"] as? [String],
                      let installed = installedList.sorted(by: { UpgradePolicy.compareVersions($0, $1) > 0 }).first,
                      let latest = f["current_version"] as? String else { continue }
                appendEntry(id: "brew:\(name)", source: .homebrew, name: name, installed: installed, latest: latest)
            }
        }

        if includeCasks, let casks = json["casks"] as? [[String: Any]] {
            for c in casks {
                if (c["pinned"] as? Bool) == true { continue }
                guard let name = c["name"] as? String,
                      let installedList = c["installed_versions"] as? [String],
                      let installed = installedList.sorted(by: { UpgradePolicy.compareVersions($0, $1) > 0 }).first,
                      let latest = c["current_version"] as? String,
                      latest != "latest" else { continue }
                appendEntry(id: "cask:\(name)", source: .homebrewCask, name: name, installed: installed, latest: latest)
            }
        }
        return (items, nextFirstSeen, warning)
    }

    // MARK: - npm / Claude Code CLI

    private nonisolated static func isConnectivityFailure(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost, .cannotConnectToHost, .dataNotAllowed:
            return true
        default:
            return false
        }
    }

    private nonisolated static func checkClaudeCode(
        installMethod: UpgradePolicy.ClaudeCodeInstallMethod,
        cooldownHours: Int,
        offlineBreaker: OSAllocatedUnfairLock<Bool>,
        registryBreaker: OSAllocatedUnfairLock<Bool>
    ) async -> (item: UpgradeItem?, failed: Bool) {
        if installMethod == .npm {
            return await checkNpmPackage(
                name: "@anthropic-ai/claude-code",
                source: .claudeCode,
                cooldownHours: cooldownHours,
                offlineBreaker: offlineBreaker,
                registryBreaker: registryBreaker
            )
        }
        let verRes = await ProcessRunner.run("claude", arguments: ["--version"], timeout: 15)
        guard !Task.isCancelled else { return (nil, false) }
        guard verRes.succeeded, let current = UpgradePolicy.parseClaudeVersion(from: verRes.stdout) else {
            let detail = verRes.stderr.isEmpty ? "exit \(verRes.exitCode)" : verRes.stderr
            OrbitLogger.shared.log(.warning, category: "Upgrades", "claude --version check failed: \(detail)")
            return (nil, true)
        }
        return await checkNpmPackage(
            name: "@anthropic-ai/claude-code",
            source: .claudeCode,
            knownCurrent: current,
            cooldownHours: cooldownHours,
            offlineBreaker: offlineBreaker,
            registryBreaker: registryBreaker
        )
    }

    private func checkGlobalNpm(
        cooldownHours: Int,
        skipClaudeCode: Bool,
        offlineBreaker: OSAllocatedUnfairLock<Bool>,
        registryBreaker: OSAllocatedUnfairLock<Bool>
    ) async -> ([UpgradeItem], String?) {
        guard ProcessRunner.resolveExecutable("npm") != nil else { return ([], nil) }
        guard !offlineBreaker.withLock({ $0 }) else {
            return ([], "Skipped npm checks while offline.")
        }
        guard !registryBreaker.withLock({ $0 }) else {
            return ([], "Skipped npm checks while npm registry is unavailable.")
        }
        let res = await ProcessRunner.run("npm", arguments: ["outdated", "-g", "--json"], timeout: 60)
        guard !Task.isCancelled else { return ([], nil) }
        guard res.exitCode == 0 || res.exitCode == 1 else {
            let detail = res.stderr.isEmpty ? "exit \(res.exitCode)" : res.stderr
            OrbitLogger.shared.log(.warning, category: "Upgrades", "npm outdated -g failed: \(detail)")
            return ([], "Couldn't check npm updates.")
        }
        if res.succeeded && res.stdout.isEmpty {
            return ([], nil)
        }
        guard let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let detail = res.stderr.isEmpty ? "invalid JSON output" : res.stderr
            OrbitLogger.shared.log(.warning, category: "Upgrades", "npm outdated -g parse failed: \(detail)")
            return ([], "Couldn't check npm updates.")
        }
        if let errObj = json["error"] as? [String: Any], (errObj["code"] != nil || errObj["summary"] != nil) {
            let summary = (errObj["summary"] as? String) ?? (errObj["code"] as? String) ?? "unknown error"
            OrbitLogger.shared.log(.warning, category: "Upgrades", "npm outdated -g returned error: \(summary)")
            return ([], "Couldn't check npm updates.")
        }

        var pairs: [(String, String)] = []
        for (pkg, raw) in json where !(skipClaudeCode && pkg == "@anthropic-ai/claude-code") {
            guard UpgradePolicy.isSafePackageSpec(pkg),
                  let info = raw as? [String: Any],
                  let current = info["current"] as? String,
                  UpgradePolicy.isValidInstalledVersion(current) else { continue }
            pairs.append((pkg, current))
        }

        guard !Task.isCancelled else { return ([], nil) }
        var results: [UpgradeItem] = []
        var failed = false
        await withTaskGroup(of: (item: UpgradeItem?, failed: Bool).self) { group in
            var nextIdx = 0
            let initial = min(Self.maxConcurrentRegistryRequests, pairs.count)
            for _ in 0..<initial {
                if offlineBreaker.withLock({ $0 }) || registryBreaker.withLock({ $0 }) {
                    failed = true
                    break
                }
                let (pkg, current) = pairs[nextIdx]
                nextIdx += 1
                group.addTask {
                    await Self.checkNpmPackage(
                        name: pkg,
                        source: .npmGlobal,
                        knownCurrent: current,
                        cooldownHours: cooldownHours,
                        offlineBreaker: offlineBreaker,
                        registryBreaker: registryBreaker
                    )
                }
            }
            for await result in group {
                if let item = result.item { results.append(item) }
                failed = failed || result.failed
                if !Task.isCancelled && !offlineBreaker.withLock({ $0 }) && !registryBreaker.withLock({ $0 }) && nextIdx < pairs.count {
                    let (pkg, current) = pairs[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        await Self.checkNpmPackage(
                            name: pkg,
                            source: .npmGlobal,
                            knownCurrent: current,
                            cooldownHours: cooldownHours,
                            offlineBreaker: offlineBreaker,
                            registryBreaker: registryBreaker
                        )
                    }
                }
            }
        }
        let warning: String?
        if offlineBreaker.withLock({ $0 }) {
            warning = "Couldn't reach npm registry — remaining checks skipped while offline."
        } else if registryBreaker.withLock({ $0 }) {
            warning = "npm registry was rate-limited or temporarily unavailable — remaining npm checks skipped."
        } else if failed {
            warning = "Couldn't check some npm package versions."
        } else {
            warning = nil
        }
        return (results.sorted { $0.name < $1.name }, warning)
    }

    private nonisolated static func checkNpmPackage(
        name: String,
        source: UpgradeSource,
        knownCurrent: String? = nil,
        cooldownHours: Int,
        offlineBreaker: OSAllocatedUnfairLock<Bool>,
        registryBreaker: OSAllocatedUnfairLock<Bool>
    ) async -> (item: UpgradeItem?, failed: Bool) {
        guard UpgradePolicy.isSafePackageSpec(name) else { return (nil, true) }
        guard !offlineBreaker.withLock({ $0 }), !registryBreaker.withLock({ $0 }) else { return (nil, true) }

        let current: String
        if let knownCurrent {
            current = knownCurrent
        } else {
            guard ProcessRunner.resolveExecutable("npm") != nil else { return (nil, true) }
            let listRes = await ProcessRunner.run("npm", arguments: ["list", "-g", "--depth=0", "--json", "--", name], timeout: 20)
            guard !Task.isCancelled else { return (nil, false) }
            guard listRes.succeeded,
                  let data = listRes.stdout.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let deps = json["dependencies"] as? [String: [String: Any]],
                  let ver = deps[name]?["version"] as? String,
                  UpgradePolicy.isValidInstalledVersion(ver) else {
                let detail = listRes.stderr.isEmpty ? "exit \(listRes.exitCode)" : listRes.stderr
                OrbitLogger.shared.log(.warning, category: "Upgrades", "npm list check failed for \(name): \(detail)")
                return (nil, true)
            }
            current = ver
        }

        let encoded = DriveHelpers.encodePathSegment(name)
        guard let url = URL(string: "https://registry.npmjs.org/\(encoded)") else { return (nil, true) }
        do {
            try Task.checkCancellation()
            let cached = cachedRegistryEntry(for: url)
            let (maybeData, http, notModified) = try await cappedClient.fetch(
                url: url,
                etag: cached?.etag,
                maxBytes: maxRegistryResponseBytes
            )
            let latest: String
            let allDated: [DatedVersion]
            if notModified, let cached {
                latest = cached.latestVersion
                allDated = cached.datedVersions
            } else {
                guard http.statusCode == 200,
                      let data = maybeData,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let distTags = json["dist-tags"] as? [String: Any],
                      let parsedLatest = distTags["latest"] as? String,
                      UpgradePolicy.isSafeVersion(parsedLatest),
                      let times = json["time"] as? [String: Any],
                      let publishedVersions = json["versions"] as? [String: Any] else {
                    if http.statusCode == 429 || http.statusCode == 503 {
                        registryBreaker.withLock { $0 = true }
                    }
                    OrbitLogger.shared.log(.warning, category: "Upgrades", "npm registry check failed for \(name): HTTP \(http.statusCode)")
                    return (nil, true)
                }
                latest = parsedLatest
                allDated = times.compactMap { version, rawDate in
                    guard version != "created", version != "modified", version != "unpublished",
                          let dateStr = rawDate as? String,
                          let versionMeta = publishedVersions[version] as? [String: Any],
                          ((versionMeta["deprecated"] as? String)?.isEmpty ?? true),
                          (versionMeta["deprecated"] as? Bool) != true,
                          !UpgradePolicy.isPrerelease(version),
                          let date = DriveHelpers.parseRFC3339(dateStr) else { return nil }
                    return DatedVersion(version: version, publishedAt: date)
                }
                if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                    storeRegistryCache(
                        RegistryCacheEntry(etag: etag, latestVersion: latest, datedVersions: allDated),
                        for: url
                    )
                }
            }
            guard UpgradePolicy.compareVersions(latest, current) > 0 else { return (nil, false) }
            let datedVersions: [(version: String, publishedAt: Date)] = allDated.compactMap { entry in
                guard UpgradePolicy.compareVersions(entry.version, current) > 0,
                      UpgradePolicy.compareVersions(entry.version, latest) <= 0 else { return nil }
                return (version: entry.version, publishedAt: entry.publishedAt)
            }
            let item = buildCooldownItemStatic(
                id: "\(source.rawValue):\(name)",
                source: source,
                name: name,
                currentVersion: current,
                latestVersion: latest,
                datedVersions: datedVersions,
                cooldownHours: cooldownHours
            )
            return (item, false)
        } catch is CancellationError {
            return (nil, false)
        } catch let urlError as URLError where urlError.code == .cancelled {
            return (nil, false)
        } catch {
            if isConnectivityFailure(error) {
                offlineBreaker.withLock { $0 = true }
            }
            OrbitLogger.shared.log(.warning, category: "Upgrades", "npm registry request failed for \(name): \(error.localizedDescription)")
            return (nil, true)
        }
    }

    // MARK: - uv Tools

    private nonisolated static func normalizePyPIName(_ name: String) -> String {
        let lower = name.lowercased()
        var out = ""
        var prevDash = false
        for ch in lower {
            if ch == "-" || ch == "_" || ch == "." {
                if !prevDash {
                    out.append("-")
                    prevDash = true
                }
            } else {
                out.append(ch)
                prevDash = false
            }
        }
        return out
    }

    private nonisolated static func checkUvTool(
        _ tool: (name: String, spec: String, version: String),
        cooldownHours: Int,
        offlineBreaker: OSAllocatedUnfairLock<Bool>,
        registryBreaker: OSAllocatedUnfairLock<Bool>
    ) async -> (item: UpgradeItem?, failed: Bool) {
        guard UpgradePolicy.isSafePackageSpec(tool.name) else { return (nil, true) }
        guard !offlineBreaker.withLock({ $0 }), !registryBreaker.withLock({ $0 }) else { return (nil, true) }
        let normalizedName = normalizePyPIName(tool.name)
        let encoded = DriveHelpers.encodePathSegment(normalizedName)
        guard let url = URL(string: "https://pypi.org/pypi/\(encoded)/json") else { return (nil, true) }
        do {
            try Task.checkCancellation()
            let cached = cachedRegistryEntry(for: url)
            let (maybeData, http, notModified) = try await cappedClient.fetch(
                url: url,
                etag: cached?.etag,
                maxBytes: maxRegistryResponseBytes
            )
            let latest: String
            let allDated: [DatedVersion]
            if notModified, let cached {
                latest = cached.latestVersion
                allDated = cached.datedVersions
            } else {
                guard http.statusCode == 200,
                      let data = maybeData,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let info = json["info"] as? [String: Any],
                      let parsedLatest = info["version"] as? String,
                      UpgradePolicy.isSafeVersion(parsedLatest),
                      let releases = json["releases"] as? [String: Any] else {
                    if http.statusCode == 429 || http.statusCode == 503 {
                        registryBreaker.withLock { $0 = true }
                    }
                    OrbitLogger.shared.log(.warning, category: "Upgrades", "PyPI check failed for \(tool.name): HTTP \(http.statusCode)")
                    return (nil, true)
                }
                latest = parsedLatest
                allDated = releases.compactMap { ver, rawFiles in
                    guard !UpgradePolicy.isPrerelease(ver),
                          let files = rawFiles as? [[String: Any]] else { return nil }
                    let validFiles = files.filter { ($0["yanked"] as? Bool) != true }
                    let earliestDate = validFiles
                        .compactMap { $0["upload_time_iso_8601"] as? String }
                        .compactMap { DriveHelpers.parseRFC3339($0) }
                        .min()
                    guard let earliestDate else { return nil }
                    return DatedVersion(version: ver, publishedAt: earliestDate)
                }
                if let etag = http.value(forHTTPHeaderField: "ETag"), !etag.isEmpty {
                    storeRegistryCache(
                        RegistryCacheEntry(etag: etag, latestVersion: latest, datedVersions: allDated),
                        for: url
                    )
                }
            }
            guard UpgradePolicy.compareVersions(latest, tool.version) > 0 else { return (nil, false) }
            let datedReleases: [(version: String, publishedAt: Date)] = allDated.compactMap { entry in
                guard UpgradePolicy.compareVersions(entry.version, tool.version) > 0,
                      UpgradePolicy.compareVersions(entry.version, latest) <= 0 else { return nil }
                return (version: entry.version, publishedAt: entry.publishedAt)
            }
            let item = buildCooldownItemStatic(
                id: "uv:\(tool.name)",
                source: .uvTools,
                name: tool.name,
                currentVersion: tool.version,
                latestVersion: latest,
                installSpec: tool.spec,
                datedVersions: datedReleases,
                cooldownHours: cooldownHours
            )
            return (item, false)
        } catch is CancellationError {
            return (nil, false)
        } catch let urlError as URLError where urlError.code == .cancelled {
            return (nil, false)
        } catch {
            if isConnectivityFailure(error) {
                offlineBreaker.withLock { $0 = true }
            }
            OrbitLogger.shared.log(.warning, category: "Upgrades", "PyPI request failed for \(tool.name): \(error.localizedDescription)")
            return (nil, true)
        }
    }

    private func checkUvTools(
        cooldownHours: Int,
        offlineBreaker: OSAllocatedUnfairLock<Bool>,
        registryBreaker: OSAllocatedUnfairLock<Bool>
    ) async -> ([UpgradeItem], String?) {
        guard ProcessRunner.resolveExecutable("uv") != nil else { return ([], nil) }
        guard !offlineBreaker.withLock({ $0 }) else {
            return ([], "Skipped uv checks while offline.")
        }
        // Require both --show-extras and --show-with so upgrades never silently strip extras or injected packages.
        let res = await ProcessRunner.run("uv", arguments: ["tool", "list", "--show-extras", "--show-with"], timeout: 30)
        guard !Task.isCancelled else { return ([], nil) }
        guard res.succeeded else {
            if res.stderr.localizedCaseInsensitiveContains("unexpected argument") {
                OrbitLogger.shared.log(.warning, category: "Upgrades", "uv version is too old to report --show-extras/--show-with; skipping uv tool updates for safety")
                return ([], "Update uv to let Orbit safely check and upgrade uv tools (older uv doesn't report extras or --with packages).")
            }
            let detail = res.stderr.isEmpty ? "exit \(res.exitCode)" : res.stderr
            OrbitLogger.shared.log(.warning, category: "Upgrades", "uv tool list failed: \(detail)")
            return ([], "Couldn't check uv tools.")
        }

        // Skip any tool followed by a `with:` / `[with:` metadata line (even after skipped headers) so injected packages are never stripped.
        let tools = UpgradePolicy.parseUvToolList(from: res.stdout)
        guard !Task.isCancelled else { return ([], nil) }
        var results: [UpgradeItem] = []
        var failed = false
        await withTaskGroup(of: (item: UpgradeItem?, failed: Bool).self) { group in
            var nextIdx = 0
            let initial = min(Self.maxConcurrentRegistryRequests, tools.count)
            for _ in 0..<initial {
                if offlineBreaker.withLock({ $0 }) || registryBreaker.withLock({ $0 }) {
                    failed = true
                    break
                }
                let tool = tools[nextIdx]
                nextIdx += 1
                group.addTask {
                    await Self.checkUvTool(tool, cooldownHours: cooldownHours, offlineBreaker: offlineBreaker, registryBreaker: registryBreaker)
                }
            }
            for await result in group {
                if let item = result.item { results.append(item) }
                failed = failed || result.failed
                if !Task.isCancelled && !offlineBreaker.withLock({ $0 }) && !registryBreaker.withLock({ $0 }) && nextIdx < tools.count {
                    let tool = tools[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        await Self.checkUvTool(tool, cooldownHours: cooldownHours, offlineBreaker: offlineBreaker, registryBreaker: registryBreaker)
                    }
                }
            }
        }
        let warning: String?
        if offlineBreaker.withLock({ $0 }) {
            warning = "Couldn't reach PyPI — remaining checks skipped while offline."
        } else if registryBreaker.withLock({ $0 }) {
            warning = "PyPI was rate-limited or temporarily unavailable — remaining uv checks skipped."
        } else if failed {
            warning = "Couldn't check some uv package versions."
        } else {
            warning = nil
        }
        return (results.sorted { $0.name < $1.name }, warning)
    }

    private nonisolated static func buildCooldownItemStatic(
        id: String,
        source: UpgradeSource,
        name: String,
        currentVersion: String,
        latestVersion: String,
        installSpec: String? = nil,
        datedVersions: [(version: String, publishedAt: Date)],
        cooldownHours: Int
    ) -> UpgradeItem? {
        let now = Date()
        let latestDate = datedVersions.first(where: { $0.version == latestVersion })?.publishedAt
            ?? datedVersions.first(where: { UpgradePolicy.compareVersions($0.version, latestVersion) == 0 })?.publishedAt
        let latestWaiting = !UpgradePolicy.isPrerelease(latestVersion) && latestDate != nil
        let clampedDates: [(version: String, publishedAt: Date)] = cooldownHours <= 0
            ? datedVersions.map { ($0.version, min($0.publishedAt, now)) }
            : datedVersions
        if let safe = UpgradePolicy.selectSafeVersion(datedVersions: clampedDates, currentVersion: currentVersion, cooldownHours: cooldownHours, latestVersion: latestVersion, now: now) {
            return UpgradeItem(
                id: id,
                source: source,
                name: name,
                currentVersion: currentVersion,
                latestVersion: latestVersion,
                targetVersion: safe,
                installSpec: installSpec,
                publishedAt: datedVersions.first(where: { $0.version == safe })?.publishedAt,
                status: .eligible,
                latestIsWaiting: latestWaiting
            )
        }
        // Only show a waiting item if latest isn't a prerelease and has a known release date (avoids stuck yanked releases).
        guard latestWaiting else { return nil }
        let decision = UpgradePolicy.evaluateCooldown(publishedAt: latestDate, cooldownHours: cooldownHours, now: now, failClosedWhenUnknown: true)
        guard case .coolingDown(let hoursRemaining) = decision else { return nil }
        return UpgradeItem(
            id: id,
            source: source,
            name: name,
            currentVersion: currentVersion,
            latestVersion: latestVersion,
            targetVersion: nil,
            installSpec: installSpec,
            publishedAt: latestDate,
            status: .coolingDown(hoursRemaining: hoursRemaining),
            latestIsWaiting: true
        )
    }

    // MARK: - macOS Updates

    private func sendMacOSWaitingReminderIfNeeded(config: UpgradeConfig, label: String?, days: Int) async -> UpgradeConfig {
        var cfg = config
        guard let label, days >= max(1, config.macOSReminderDays) else { return cfg }
        let now = Date()
        let alreadyNotifiedRecently: Bool
        if cfg.lastNotifiedMacOSUpdateLabel == label, let last = cfg.lastNotifiedMacOSUpdateAt {
            if last > now {
                cfg.lastNotifiedMacOSUpdateAt = now
                alreadyNotifiedRecently = true
            } else {
                alreadyNotifiedRecently = now.timeIntervalSince(last) < 86_400
            }
        } else {
            alreadyNotifiedRecently = false
        }
        if !alreadyNotifiedRecently {
            let isMacOS = Self.isMacOSUpdateLabel(label)
            let dayWord = days == 1 ? "day" : "days"
            let delivered = await NotificationService.shared.send(
                title: isMacOS ? "macOS Update Waiting" : "Software Update Waiting",
                body: "\(label) has been available for \(days) \(dayWord).",
                enabled: notificationsEnabledProvider?() ?? false,
                identifier: "dev.nhm7.orbit.macos-update"
            )
            if delivered {
                cfg.lastNotifiedMacOSUpdateLabel = label
                cfg.lastNotifiedMacOSUpdateAt = Date()
            }
        }
        return cfg
    }

    private func checkMacOS(config: UpgradeConfig, allowAutoDownload: Bool) async -> (UpgradeConfig, Bool, String?) {
        var cfg = config
        let res = await ProcessRunner.run("/usr/sbin/softwareupdate", arguments: ["--list"], timeout: 60)
        guard !Task.isCancelled else {
            return (cfg, false, nil)
        }
        guard res.succeeded else {
            let detail = res.stderr.isEmpty ? "exit \(res.exitCode)" : res.stderr
            OrbitLogger.shared.log(.warning, category: "Upgrades", "softwareupdate --list failed: \(detail)")
            return (cfg, false, "Couldn't check macOS updates.")
        }
        guard let label = UpgradePolicy.parseMacOSUpdateLabel(from: res.stdout) else {
            pendingMacOSUpdateLabel = nil
            macOSUpdateDaysSeen = 0
            cfg.firstSeenMacOSUpdate = nil
            cfg.firstSeenMacOSUpdateLabel = nil
            cfg.lastNotifiedMacOSUpdateLabel = nil
            cfg.lastNotifiedMacOSUpdateAt = nil
            cfg.lastDownloadedMacOSUpdateLabel = nil
            cfg.lastMacOSDownloadAttemptAt = nil
            return (cfg, false, nil)
        }

        let now = Date()
        pendingMacOSUpdateLabel = label
        let firstSeen: Date
        if cfg.firstSeenMacOSUpdateLabel == label, let existing = cfg.firstSeenMacOSUpdate {
            if existing > now {
                firstSeen = now
                cfg.firstSeenMacOSUpdate = now
            } else {
                firstSeen = existing
            }
        } else {
            firstSeen = now
            cfg.firstSeenMacOSUpdateLabel = label
            cfg.firstSeenMacOSUpdate = firstSeen
            cfg.lastMacOSDownloadAttemptAt = nil
        }

        let days = max(0, Calendar.current.dateComponents([.day], from: firstSeen, to: now).day ?? 0)
        macOSUpdateDaysSeen = days
        let reminderDays = max(1, config.macOSReminderDays)

        if allowAutoDownload && days >= reminderDays && config.autoInitiateMacOSUpdate {
            let alreadyDownloaded = cfg.lastDownloadedMacOSUpdateLabel == label
            let attemptedRecently: Bool
            if let lastAttempt = cfg.lastMacOSDownloadAttemptAt {
                if lastAttempt > now {
                    // Backward clock jump: clamp conservatively so retries pause instead of looping immediately.
                    cfg.lastMacOSDownloadAttemptAt = now
                    attemptedRecently = true
                } else {
                    attemptedRecently = now.timeIntervalSince(lastAttempt) < 86_400
                }
            } else {
                attemptedRecently = false
            }
            if !alreadyDownloaded && !attemptedRecently {
                return (cfg, true, nil)
            }
        }

        cfg = await sendMacOSWaitingReminderIfNeeded(config: cfg, label: label, days: days)
        return (cfg, false, nil)
    }
}
