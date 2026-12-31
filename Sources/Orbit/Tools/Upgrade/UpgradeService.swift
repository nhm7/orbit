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
        case .homebrew: return "Homebrew"
        case .homebrewCask: return "Homebrew Casks"
        case .claudeCode: return "Claude Code CLI"
        case .npmGlobal: return "npm Global"
        case .uvTools: return "uv Tools"
        case .macOS: return "macOS Updates"
        }
    }
}

enum UpgradeItemStatus: Equatable {
    case eligible
    case coolingDown(hoursRemaining: Int)
    case upgraded
    case pendingMacOS(daysSeen: Int)
    case failed(String)

    var label: String {
        switch self {
        case .eligible: return "Ready"
        case .coolingDown(let h): return "Cooldown (\(h)h left)"
        case .upgraded: return "Updated"
        case .pendingMacOS(let d): return d == 0 ? "Available" : "Pending \(d)d"
        case .failed(let msg): return msg
        }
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
}

struct UpgradeConfig: Codable, Equatable {
    var cooldownHours: Int // Default 24h security cooldown ("older than 1 day")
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
            firstSeenMacOSUpdate: nil
        )
    }
}

/// Checks local toolchains and applies security-delayed upgrades (only versions older than cooldownHours).
@MainActor
final class UpgradeService: ObservableObject {
    @Published private(set) var health: ToolHealth = .idle
    @Published private(set) var items: [UpgradeItem] = []
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var pendingMacOSUpdateLabel: String?

    private let scheduler = EnergyScheduler()
    private var isRunning = false
    private var activeConfig: UpgradeConfig = .default

    func apply(enabled: Bool, config: UpgradeConfig) {
        activeConfig = config
        scheduler.cancel(identifier: "upgrade.check")
        guard enabled else {
            health = .idle
            return
        }
        let interval = TimeInterval(max(1, config.checkIntervalHours) * 3600)
        scheduler.schedule(identifier: "upgrade.check", interval: interval, toleranceRatio: 0.25, qos: .background) { [weak self] in
            guard let self else { return }
            let cfg = await MainActor.run { self.activeConfig }
            if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
                OrbitLogger.shared.log(.info, category: "Upgrade", "Skipping scheduled check while on battery power")
                return
            }
            await self.checkForUpdates(config: cfg)
            if cfg.autoUpgradeEnabled {
                await self.upgradeEligible(config: cfg)
            }
        }
        health = .active
    }

    func checkForUpdates(config: UpgradeConfig? = nil) async {
        let cfg = config ?? activeConfig
        guard !isRunning else { return }
        isRunning = true
        health = .working("Checking updates…")

        var discovered: [UpgradeItem] = []

        if cfg.manageHomebrew || cfg.manageHomebrewCasks {
            let brewItems = await checkHomebrew(
                includeFormulae: cfg.manageHomebrew,
                includeCasks: cfg.manageHomebrewCasks,
                cooldownHours: cfg.cooldownHours
            )
            discovered.append(contentsOf: brewItems)
        }

        if cfg.manageClaudeCode {
            if let claude = await checkNpmPackage(
                name: "@anthropic-ai/claude-code",
                source: .claudeCode,
                cooldownHours: cfg.cooldownHours
            ) {
                discovered.append(claude)
            }
        }

        if cfg.manageNpmGlobal {
            let npmItems = await checkGlobalNpm(cooldownHours: cfg.cooldownHours)
            discovered.append(contentsOf: npmItems)
        }

        if cfg.manageUvTools {
            let uvItems = await checkUvTools(cooldownHours: cfg.cooldownHours)
            discovered.append(contentsOf: uvItems)
        }

        if cfg.checkMacOSUpdates {
            let macItems = await checkMacOS(config: cfg)
            discovered.append(contentsOf: macItems)
        }

        items = discovered
        lastCheckedAt = Date()
        isRunning = false

        let eligibleCount = discovered.filter {
            if case .eligible = $0.status { return true }
            return false
        }.count
        let cooldownCount = discovered.filter {
            if case .coolingDown = $0.status { return true }
            return false
        }.count

        if eligibleCount > 0 {
            health = .warning("\(eligibleCount) ready · \(cooldownCount) cooling")
        } else if cooldownCount > 0 {
            health = .active
        } else {
            health = .active
        }

        OrbitLogger.shared.log(.info, category: "Upgrade", "Check complete: \(eligibleCount) eligible, \(cooldownCount) in \(cfg.cooldownHours)h cooldown")
    }

    func upgradeEligible(config: UpgradeConfig? = nil) async {
        let cfg = config ?? activeConfig
        guard !isRunning else { return }
        if cfg.onlyOnACPower && !EnergyScheduler.isOnACPower() {
            health = .warning("Waiting for AC power")
            return
        }

        isRunning = true
        health = .working("Upgrading eligible tools…")

        for idx in items.indices {
            let item = items[idx]
            guard case .eligible = item.status else { continue }

            let success: Bool
            let failMessage: String

            switch item.source {
            case .homebrew:
                let r = await ProcessRunner.run("brew", arguments: ["upgrade", item.name], timeout: 300)
                success = r.succeeded
                failMessage = r.stderr.isEmpty ? "brew upgrade failed" : r.stderr
            case .homebrewCask:
                let r = await ProcessRunner.run("brew", arguments: ["upgrade", "--cask", item.name], timeout: 300)
                success = r.succeeded
                failMessage = r.stderr.isEmpty ? "cask upgrade failed" : r.stderr
            case .claudeCode:
                let target = item.targetVersion ?? item.latestVersion
                let r = await ProcessRunner.run("npm", arguments: ["install", "-g", "@anthropic-ai/claude-code@\(target)"], timeout: 240)
                success = r.succeeded
                failMessage = r.stderr.isEmpty ? "npm install failed" : r.stderr
            case .npmGlobal:
                let target = item.targetVersion ?? item.latestVersion
                let r = await ProcessRunner.run("npm", arguments: ["install", "-g", "\(item.name)@\(target)"], timeout: 240)
                success = r.succeeded
                failMessage = r.stderr.isEmpty ? "npm upgrade failed" : r.stderr
            case .uvTools:
                let target = item.targetVersion ?? item.latestVersion
                let r = await ProcessRunner.run("uv", arguments: ["tool", "install", "--upgrade", "\(item.name)==\(target)"], timeout: 240)
                success = r.succeeded
                failMessage = r.stderr.isEmpty ? "uv upgrade failed" : r.stderr
            case .macOS:
                continue
            }

            if success {
                items[idx].status = .upgraded
                OrbitLogger.shared.log(.info, category: "Upgrade", "Upgraded \(item.name) → \(item.targetVersion ?? item.latestVersion)")
            } else {
                items[idx].status = .failed(String(failMessage.prefix(60)))
                OrbitLogger.shared.log(.error, category: "Upgrade", "Failed \(item.name): \(failMessage)")
            }
        }

        isRunning = false
        health = .active
    }

    func openMacOSSoftwareUpdateSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func initiateMacOSUpdateDownload() async {
        health = .working("Starting macOS update…")
        let result = await ProcessRunner.run("/usr/sbin/softwareupdate", arguments: ["--download", "--recommended"], timeout: 600)
        if result.succeeded {
            OrbitLogger.shared.log(.info, category: "Upgrade", "Downloaded recommended macOS updates")
            NotificationService.shared.send(
                title: "macOS Update Ready",
                body: "Updates downloaded. Open System Settings to complete installation.",
                enabled: true
            )
        } else {
            OrbitLogger.shared.log(.warning, category: "Upgrade", "macOS update download: \(result.stderr)")
            openMacOSSoftwareUpdateSettings()
        }
        health = .active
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

                let published = await fetchHomebrewPublishDate(name: name, isCask: false)
                let status = evaluateCooldown(publishedAt: published, cooldownHours: cooldownHours)
                items.append(UpgradeItem(
                    id: "brew:\(name)",
                    source: .homebrew,
                    name: name,
                    currentVersion: installed,
                    latestVersion: latest,
                    targetVersion: status == .eligible ? latest : nil,
                    publishedAt: published,
                    status: status
                ))
            }
        }

        if includeCasks, let casks = json["casks"] as? [[String: Any]] {
            for c in casks {
                guard let name = c["name"] as? String,
                      let installed = (c["installed_versions"] as? [String])?.first,
                      let latest = c["current_version"] as? String else { continue }

                let published = await fetchHomebrewPublishDate(name: name, isCask: true)
                let status = evaluateCooldown(publishedAt: published, cooldownHours: cooldownHours)
                items.append(UpgradeItem(
                    id: "cask:\(name)",
                    source: .homebrewCask,
                    name: name,
                    currentVersion: installed,
                    latestVersion: latest,
                    targetVersion: status == .eligible ? latest : nil,
                    publishedAt: published,
                    status: status
                ))
            }
        }
        return items
    }

    private func fetchHomebrewPublishDate(name: String, isCask: Bool) async -> Date? {
        // Use Homebrew formula/cask JSON API or fallback to local cellar/tap file date when available
        let endpoint = isCask
            ? "https://formulae.brew.sh/api/cask/\(name).json"
            : "https://formulae.brew.sh/api/formula/\(name).json"
        guard let url = URL(string: endpoint) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            if let generated = json["generated_date"] as? String {
                let df = DateFormatter()
                df.dateFormat = "yyyy-MM-dd"
                df.timeZone = TimeZone(secondsFromGMT: 0)
                return df.date(from: generated)
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - npm / Claude Code CLI

    private func checkGlobalNpm(cooldownHours: Int) async -> [UpgradeItem] {
        guard ProcessRunner.resolveExecutable("npm") != nil else { return [] }
        let res = await ProcessRunner.run("npm", arguments: ["outdated", "-g", "--json"], timeout: 60)
        guard let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return []
        }

        var items: [UpgradeItem] = []
        for (pkg, info) in json where pkg != "@anthropic-ai/claude-code" {
            let current = (info["current"] as? String) ?? "unknown"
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
            let cutoff = Date().addingTimeInterval(-TimeInterval(cooldownHours * 3600))

            // Find newest version published BEFORE cutoff (older than cooldownHours)
            let datedVersions: [(String, Date)] = times.compactMap { version, dateStr in
                guard version != "created", version != "modified", !version.contains("-") else { return nil }
                guard let date = iso.date(from: dateStr) ?? fallbackISO.date(from: dateStr) else { return nil }
                return (version, date)
            }.sorted { $0.1 > $1.1 }

            let latestDate = datedVersions.first(where: { $0.0 == latest })?.1
            let safeMatch = datedVersions.first(where: { $0.1 <= cutoff && $0.0 != current })

            if let safe = safeMatch {
                return UpgradeItem(
                    id: "\(source.rawValue):\(name)",
                    source: source,
                    name: name,
                    currentVersion: current,
                    latestVersion: latest,
                    targetVersion: safe.0,
                    publishedAt: safe.1,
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
        let cutoff = Date().addingTimeInterval(-TimeInterval(cooldownHours * 3600))
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallbackISO = ISO8601DateFormatter()

        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("-"), !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: " ")
            guard parts.count >= 2 else { continue }
            let pkg = String(parts[0])
            let current = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "v"))

            guard let url = URL(string: "https://pypi.org/pypi/\(pkg)/json"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let info = json["info"] as? [String: Any],
                  let latest = info["version"] as? String,
                  latest != current,
                  let releases = json["releases"] as? [String: [[String: Any]]] else {
                continue
            }

            let datedReleases: [(String, Date)] = releases.compactMap { ver, files in
                guard !ver.contains("a"), !ver.contains("b"), !ver.contains("rc"),
                      let firstDate = files.first?["upload_time_iso_8601"] as? String,
                      let date = iso.date(from: firstDate) ?? fallbackISO.date(from: firstDate) else {
                    return nil
                }
                return (ver, date)
            }.sorted { $0.1 > $1.1 }

            let latestDate = datedReleases.first(where: { $0.0 == latest })?.1
            if let safe = datedReleases.first(where: { $0.1 <= cutoff && $0.0 != current }) {
                items.append(UpgradeItem(
                    id: "uv:\(pkg)",
                    source: .uvTools,
                    name: pkg,
                    currentVersion: current,
                    latestVersion: latest,
                    targetVersion: safe.0,
                    publishedAt: safe.1,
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
            return []
        }

        let label = labelLine.replacingOccurrences(of: "* Label:", with: "").trimmingCharacters(in: .whitespaces)
        pendingMacOSUpdateLabel = label

        let firstSeen = config.firstSeenMacOSUpdate ?? Date()
        let days = max(0, Calendar.current.dateComponents([.day], from: firstSeen, to: Date()).day ?? 0)

        if days >= config.macOSReminderDays && config.autoInitiateMacOSUpdate {
            await initiateMacOSUpdateDownload()
        } else if days >= config.macOSReminderDays {
            NotificationService.shared.send(
                title: "macOS Update Pending",
                body: "\(label) has been waiting for \(days) days.",
                enabled: true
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
