import Foundation
import AppKit
import OrbitCore

enum UpgradeSource: String, Codable, CaseIterable, Identifiable {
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

enum UpgradeItemStatus: Equatable {
    case eligible
    case coolingDown(hoursRemaining: Int)
    case upgraded
    case pendingMacOS(daysSeen: Int)
    case failed(String)

    var badgeText: String {
        switch self {
        case .eligible: return "Ready"
        case .coolingDown(let h): return "Waiting \(h)h"
        case .upgraded: return "Updated"
        case .pendingMacOS(let d): return d == 0 ? "Available" : "Waiting \(d)d"
        case .failed: return "Failed"
        }
    }

    var errorDetail: String? {
        if case .failed(let msg) = self { return msg }
        return nil
    }
}

struct UpgradeItem: Identifiable, Equatable {
    let id: String
    let source: UpgradeSource
    let name: String
    let currentVersion: String
    let latestVersion: String
    let targetVersion: String?
    let publishedAt: Date?
    var status: UpgradeItemStatus

    var hasNewerWaitingVersion: Bool {
        guard let targetVersion else { return false }
        return UpgradePolicy.compareVersions(latestVersion, targetVersion) > 0
    }
}

struct UpgradeConfig: Codable, Equatable {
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

    static var `default`: UpgradeConfig {
        UpgradeConfig(
            cooldownHours: 24,
            checkIntervalHours: 12,
            autoUpgradeEnabled: false,
            onlyOnACPower: true,
            manageHomebrew: true,
            manageHomebrewCasks: true,
            manageClaudeCode: true,
            manageNpmGlobal: true,
            manageUvTools: true,
            checkMacOSUpdates: true,
            macOSReminderDays: 5,
            autoInitiateMacOSUpdate: false,
            firstSeenMacOSUpdate: nil,
            firstSeenMacOSUpdateLabel: nil
        )
    }

    init(
        cooldownHours: Int,
        checkIntervalHours: Int,
        autoUpgradeEnabled: Bool,
        onlyOnACPower: Bool,
        manageHomebrew: Bool,
        manageHomebrewCasks: Bool,
        manageClaudeCode: Bool,
        manageNpmGlobal: Bool,
        manageUvTools: Bool,
        checkMacOSUpdates: Bool,
        macOSReminderDays: Int,
        autoInitiateMacOSUpdate: Bool,
        firstSeenMacOSUpdate: Date?,
        firstSeenMacOSUpdateLabel: String?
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
    }
}

/// Checks only installed local tools and applies safety-delayed upgrades
/// (skipping releases younger than `cooldownHours` to avoid early broken releases).
@MainActor
final class UpgradeService: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var items: [UpgradeItem] = []
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var pendingMacOSUpdateLabel: String?
    @Published private(set) var macOSUpdateDaysSeen: Int = 0
    @Published private(set) var installedSources: Set<UpgradeSource> = [.macOS]
    @Published private(set) var statusMessage: String?

    var onMacOSUpdateSeenChange: ((_ label: String?, _ firstSeen: Date?) -> Void)?
    var notificationsEnabledProvider: (() -> Bool)?

    private let scheduler = EnergyScheduler()
    private var isRunning = false
    private var isEnabled = false
    private var activeConfig: UpgradeConfig = .default

    func detectInstalledSources() async {
        let detected = await Task.detached(priority: .utility) { () -> Set<UpgradeSource> in
            var sources: Set<UpgradeSource> = [.macOS]
            if ProcessRunner.resolveExecutable("brew") != nil {
                sources.insert(.homebrew)
                sources.insert(.homebrewCask)
            }
            if ProcessRunner.resolveExecutable("npm") != nil {
                sources.insert(.npmGlobal)
                if ProcessRunner.resolveExecutable("claude") != nil {
                    sources.insert(.claudeCode)
                }
            }
            if ProcessRunner.resolveExecutable("uv") != nil {
                sources.insert(.uvTools)
            }
            return sources
        }.value
        installedSources = detected
    }

    func apply(enabled: Bool, config: UpgradeConfig) {
        activeConfig = config
        isEnabled = enabled
        scheduler.cancel(identifier: "upgrade.check")
        guard enabled else {
            health = .off
            return
        }
        let interval = TimeInterval(max(1, config.checkIntervalHours) * 3600)
        scheduler.schedule(identifier: "upgrade.check", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            guard let self else { return }
            let cfg = await MainActor.run { self.activeConfig }
            if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                OrbitLogger.shared.log(.info, category: "Upgrades", "Skipped scheduled check while on battery power")
                return
            }
            await self.checkForUpdates(config: cfg)
            if cfg.autoUpgradeEnabled {
                await self.upgradeEligible(config: cfg)
            }
        }
        health = .active("Scheduled")
    }

    func stop() {
        isEnabled = false
        scheduler.cancel(identifier: "upgrade.check")
        health = .off
    }

    func checkForUpdates(config: UpgradeConfig? = nil) async {
        let cfg = config ?? activeConfig
        activeConfig = cfg
        guard !isRunning else { return }
        isRunning = true
        statusMessage = nil
        health = .working("Checking…")

        await detectInstalledSources()
        var discovered: [UpgradeItem] = []

        if (cfg.manageHomebrew || cfg.manageHomebrewCasks) && installedSources.contains(.homebrew) {
            discovered.append(contentsOf: await checkHomebrew(
                includeFormulae: cfg.manageHomebrew,
                includeCasks: cfg.manageHomebrewCasks,
                cooldownHours: cfg.cooldownHours
            ))
        }

        if cfg.manageClaudeCode && installedSources.contains(.claudeCode) {
            if let claude = await checkNpmPackage(
                name: "@anthropic-ai/claude-code",
                source: .claudeCode,
                cooldownHours: cfg.cooldownHours
            ) {
                discovered.append(claude)
            }
        }

        if cfg.manageNpmGlobal && installedSources.contains(.npmGlobal) {
            discovered.append(contentsOf: await checkGlobalNpm(cooldownHours: cfg.cooldownHours))
        }

        if cfg.manageUvTools && installedSources.contains(.uvTools) {
            discovered.append(contentsOf: await checkUvTools(cooldownHours: cfg.cooldownHours))
        }

        if cfg.checkMacOSUpdates {
            discovered.append(contentsOf: await checkMacOS(config: cfg))
        }

        items = discovered
        lastCheckedAt = Date()
        isRunning = false
        updateHealthFromItems()

        let eligibleCount = items.filter { if case .eligible = $0.status { return true }; return false }.count
        let waitingCount = items.filter { if case .coolingDown = $0.status { return true }; return false }.count
        OrbitLogger.shared.log(.info, category: "Upgrades", "Check finished: \(eligibleCount) ready, \(waitingCount) waiting")
    }

    func upgradeEligible(config: UpgradeConfig? = nil, ignoreBattery: Bool = false) async {
        let cfg = config ?? activeConfig
        guard !isRunning else { return }
        if !ignoreBattery && cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
            statusMessage = "Plug in your Mac to install updates, or turn off \"Only when plugged in\"."
            health = .warning("On battery")
            return
        }

        isRunning = true
        statusMessage = nil
        health = .working("Updating…")

        for idx in items.indices {
            let item = items[idx]
            guard case .eligible = item.status else { continue }

            let result: CommandResult
            switch item.source {
            case .homebrew:
                result = await ProcessRunner.run("brew", arguments: ["upgrade", item.name], timeout: 300)
            case .homebrewCask:
                result = await ProcessRunner.run("brew", arguments: ["upgrade", "--cask", item.name], timeout: 300)
            case .claudeCode:
                let target = item.targetVersion ?? item.latestVersion
                result = await ProcessRunner.run("npm", arguments: ["install", "-g", "@anthropic-ai/claude-code@\(target)"], timeout: 240)
            case .npmGlobal:
                let target = item.targetVersion ?? item.latestVersion
                result = await ProcessRunner.run("npm", arguments: ["install", "-g", "\(item.name)@\(target)"], timeout: 240)
            case .uvTools:
                let target = item.targetVersion ?? item.latestVersion
                result = await ProcessRunner.run("uv", arguments: ["tool", "install", "--upgrade", "\(item.name)==\(target)"], timeout: 240)
            case .macOS:
                continue
            }

            if result.succeeded {
                items[idx].status = .upgraded
                OrbitLogger.shared.log(.info, category: "Upgrades", "Updated \(item.name) to \(item.targetVersion ?? item.latestVersion)")
            } else {
                let errText = result.stderr.isEmpty ? "Update command failed (exit \(result.exitCode))" : result.stderr
                items[idx].status = .failed(errText)
                OrbitLogger.shared.log(.error, category: "Upgrades", "Failed updating \(item.name): \(errText)")
            }
        }

        isRunning = false
        updateHealthFromItems()
    }

    func openMacOSSoftwareUpdateSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func initiateMacOSUpdateDownload() async {
        guard !isRunning else { return }
        isRunning = true
        statusMessage = nil
        health = .working("Downloading macOS update…")
        defer {
            isRunning = false
            updateHealthFromItems()
        }

        let result = await ProcessRunner.run("/usr/sbin/softwareupdate", arguments: ["--download", "--recommended"], timeout: 600)
        if result.succeeded {
            statusMessage = "macOS update downloaded. Open System Settings to finish installing."
            OrbitLogger.shared.log(.info, category: "Upgrades", statusMessage!)
            NotificationService.shared.send(
                title: "macOS Update Ready",
                body: "Downloaded and ready to install in System Settings.",
                enabled: notificationsEnabledProvider?() ?? false
            )
        } else {
            statusMessage = "Couldn't download automatically — opening System Settings instead."
            OrbitLogger.shared.log(.warning, category: "Upgrades", "macOS download failed: \(result.stderr)")
            openMacOSSoftwareUpdateSettings()
        }
    }

    private func updateHealthFromItems() {
        let failedCount = items.filter { if case .failed = $0.status { return true }; return false }.count
        let eligibleCount = items.filter { if case .eligible = $0.status { return true }; return false }.count
        let waitingCount = items.filter { if case .coolingDown = $0.status { return true }; return false }.count

        if failedCount > 0 {
            health = .warning(failedCount == 1 ? "1 failed" : "\(failedCount) failed")
        } else if eligibleCount > 0 {
            health = .warning(waitingCount > 0 ? "\(eligibleCount) ready · \(waitingCount) waiting" : "\(eligibleCount) ready")
        } else if waitingCount > 0 {
            health = .active("\(waitingCount) waiting")
        } else if pendingMacOSUpdateLabel != nil {
            health = .warning("macOS update")
        } else {
            health = isEnabled ? .active("Up to date") : .off
        }
    }

    // MARK: - Homebrew

    private func checkHomebrew(includeFormulae: Bool, includeCasks: Bool, cooldownHours: Int) async -> [UpgradeItem] {
        guard ProcessRunner.resolveExecutable("brew") != nil else { return [] }
        _ = await ProcessRunner.run("brew", arguments: ["update", "--quiet"], timeout: 90)
        let res = await ProcessRunner.run("brew", arguments: ["outdated", "--json=v2"], timeout: 60)
        guard res.succeeded, let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        var items: [UpgradeItem] = []

        if includeFormulae, let formulae = json["formulae"] as? [[String: Any]] {
            for f in formulae {
                guard let name = f["name"] as? String,
                      let installed = (f["installed_versions"] as? [String])?.first,
                      let latest = f["current_version"] as? String else { continue }
                items.append(UpgradeItem(
                    id: "brew:\(name)",
                    source: .homebrew,
                    name: name,
                    currentVersion: installed,
                    latestVersion: latest,
                    targetVersion: latest,
                    publishedAt: nil,
                    status: .eligible
                ))
            }
        }

        if includeCasks, let casks = json["casks"] as? [[String: Any]] {
            for c in casks {
                guard let name = c["name"] as? String,
                      let installed = (c["installed_versions"] as? [String])?.first,
                      let latest = c["current_version"] as? String else { continue }
                items.append(UpgradeItem(
                    id: "cask:\(name)",
                    source: .homebrewCask,
                    name: name,
                    currentVersion: installed,
                    latestVersion: latest,
                    targetVersion: latest,
                    publishedAt: nil,
                    status: .eligible
                ))
            }
        }
        return items
    }

    // MARK: - npm / Claude Code CLI

    private func checkGlobalNpm(cooldownHours: Int) async -> [UpgradeItem] {
        guard ProcessRunner.resolveExecutable("npm") != nil else { return [] }
        let res = await ProcessRunner.run("npm", arguments: ["outdated", "-g", "--json"], timeout: 60)
        guard let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil else {
            return []
        }

        var items: [UpgradeItem] = []
        for (pkg, raw) in json where pkg != "@anthropic-ai/claude-code" {
            guard let info = raw as? [String: Any] else { continue }
            let current = (info["current"] as? String) ?? "0.0.0"
            if let item = await checkNpmPackage(name: pkg, source: .npmGlobal, knownCurrent: current, cooldownHours: cooldownHours) {
                items.append(item)
            }
        }
        return items
    }

    private func checkNpmPackage(
        name: String,
        source: UpgradeSource,
        knownCurrent: String? = nil,
        cooldownHours: Int
    ) async -> UpgradeItem? {
        guard ProcessRunner.resolveExecutable("npm") != nil else { return nil }

        let current: String
        if let knownCurrent {
            current = knownCurrent
        } else {
            let listRes = await ProcessRunner.run("npm", arguments: ["list", "-g", name, "--depth=0", "--json"], timeout: 20)
            guard let data = listRes.stdout.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let deps = json["dependencies"] as? [String: [String: Any]],
                  let ver = deps[name]?["version"] as? String else {
                return nil
            }
            current = ver
        }

        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        guard let url = URL(string: "https://registry.npmjs.org/\(encoded)") else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let distTags = json["dist-tags"] as? [String: String],
                  let latest = distTags["latest"],
                  let times = json["time"] as? [String: String] else {
                return nil
            }
            if latest == current { return nil }

            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let fallbackISO = ISO8601DateFormatter()

            let datedVersions: [(version: String, publishedAt: Date)] = times.compactMap { version, dateStr in
                guard version != "created", version != "modified",
                      let date = iso.date(from: dateStr) ?? fallbackISO.date(from: dateStr) else {
                    return nil
                }
                return (version: version, publishedAt: date)
            }

            let latestDate = datedVersions.first(where: { $0.version == latest })?.publishedAt
            if let safe = UpgradePolicy.selectSafeVersion(datedVersions: datedVersions, currentVersion: current, cooldownHours: cooldownHours) {
                return UpgradeItem(
                    id: "\(source.rawValue):\(name)",
                    source: source,
                    name: name,
                    currentVersion: current,
                    latestVersion: latest,
                    targetVersion: safe,
                    publishedAt: datedVersions.first(where: { $0.version == safe })?.publishedAt,
                    status: .eligible
                )
            } else {
                let status = evaluateCooldown(publishedAt: latestDate, cooldownHours: cooldownHours)
                return UpgradeItem(
                    id: "\(source.rawValue):\(name)",
                    source: source,
                    name: name,
                    currentVersion: current,
                    latestVersion: latest,
                    targetVersion: nil,
                    publishedAt: latestDate,
                    status: status
                )
            }
        } catch {
            return nil
        }
    }

    // MARK: - uv Tools

    private func checkUvTools(cooldownHours: Int) async -> [UpgradeItem] {
        guard ProcessRunner.resolveExecutable("uv") != nil else { return [] }
        let res = await ProcessRunner.run("uv", arguments: ["tool", "list"], timeout: 30)
        guard res.succeeded else { return [] }

        var items: [UpgradeItem] = []
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackISO = ISO8601DateFormatter()

        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("-"),
                  !trimmed.lowercased().hasPrefix("no tools"),
                  !trimmed.lowercased().hasPrefix("warning") else {
                continue
            }
            let parts = trimmed.split(separator: " ")
            guard parts.count >= 2, parts[1].hasPrefix("v") else { continue }
            let pkg = String(parts[0])
            let current = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "v"))
            guard let encoded = pkg.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://pypi.org/pypi/\(encoded)/json"),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let info = json["info"] as? [String: Any],
                  let latest = info["version"] as? String,
                  UpgradePolicy.compareVersions(latest, current) > 0,
                  let releases = json["releases"] as? [String: [[String: Any]]] else {
                continue
            }

            let datedReleases: [(version: String, publishedAt: Date)] = releases.compactMap { ver, files in
                let validFiles = files.filter { ($0["yanked"] as? Bool) != true }
                let earliestDate = validFiles
                    .compactMap { $0["upload_time_iso_8601"] as? String }
                    .compactMap { iso.date(from: $0) ?? fallbackISO.date(from: $0) }
                    .min()
                guard let earliestDate else { return nil }
                return (version: ver, publishedAt: earliestDate)
            }

            let latestDate = datedReleases.first(where: { $0.version == latest })?.publishedAt
            if let safe = UpgradePolicy.selectSafeVersion(datedVersions: datedReleases, currentVersion: current, cooldownHours: cooldownHours) {
                items.append(UpgradeItem(
                    id: "uv:\(pkg)",
                    source: .uvTools,
                    name: pkg,
                    currentVersion: current,
                    latestVersion: latest,
                    targetVersion: safe,
                    publishedAt: datedReleases.first(where: { $0.version == safe })?.publishedAt,
                    status: .eligible
                ))
            } else {
                items.append(UpgradeItem(
                    id: "uv:\(pkg)",
                    source: .uvTools,
                    name: pkg,
                    currentVersion: current,
                    latestVersion: latest,
                    targetVersion: nil,
                    publishedAt: latestDate,
                    status: evaluateCooldown(publishedAt: latestDate, cooldownHours: cooldownHours)
                ))
            }
        }
        return items
    }

    // MARK: - macOS Updates

    private func checkMacOS(config: UpgradeConfig) async -> [UpgradeItem] {
        let res = await ProcessRunner.run("/usr/sbin/softwareupdate", arguments: ["--list"], timeout: 60)
        let lines = res.stdout.split(separator: "\n").map(String.init)
        guard let labelLine = lines.first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("* Label:") }) else {
            pendingMacOSUpdateLabel = nil
            macOSUpdateDaysSeen = 0
            if config.firstSeenMacOSUpdate != nil || config.firstSeenMacOSUpdateLabel != nil {
                onMacOSUpdateSeenChange?(nil, nil)
            }
            return []
        }

        let label = labelLine.replacingOccurrences(of: "* Label:", with: "").trimmingCharacters(in: .whitespaces)
        pendingMacOSUpdateLabel = label

        let firstSeen: Date
        if config.firstSeenMacOSUpdateLabel == label, let existing = config.firstSeenMacOSUpdate {
            firstSeen = existing
        } else {
            firstSeen = Date()
            onMacOSUpdateSeenChange?(label, firstSeen)
        }

        let days = max(0, Calendar.current.dateComponents([.day], from: firstSeen, to: Date()).day ?? 0)
        macOSUpdateDaysSeen = days

        if days >= config.macOSReminderDays && config.autoInitiateMacOSUpdate {
            await initiateMacOSUpdateDownload()
        } else if days >= config.macOSReminderDays {
            NotificationService.shared.send(
                title: "macOS Update Waiting",
                body: "\(label) has been available for \(days) days.",
                enabled: notificationsEnabledProvider?() ?? false
            )
        }

        return [UpgradeItem(
            id: "macos:\(label)",
            source: .macOS,
            name: label,
            currentVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            latestVersion: "Available",
            targetVersion: nil,
            publishedAt: firstSeen,
            status: .pendingMacOS(daysSeen: days)
        )]
    }

    private func evaluateCooldown(publishedAt: Date?, cooldownHours: Int) -> UpgradeItemStatus {
        switch UpgradePolicy.evaluateCooldown(publishedAt: publishedAt, cooldownHours: cooldownHours) {
        case .eligible:
            return .eligible
        case .coolingDown(let hoursRemaining):
            return .coolingDown(hoursRemaining: hoursRemaining)
        }
    }
}
