import Foundation

public enum CooldownDecision: Equatable, Sendable {
    case eligible
    case coolingDown(hoursRemaining: Int)
}

public enum UpgradePolicy {
    /// Background installs are limited to sources that can install a selected version.
    /// Claude Code stays manual until its installation method can be identified reliably.
    public static func canInstallAutomatically(sourceID: String, targetVersion: String?) -> Bool {
        guard let targetVersion, !targetVersion.isEmpty else { return false }
        return sourceID == "npmGlobal" || sourceID == "uvTools"
    }

    public static func shouldInstall(sourceID: String, enabledSourceIDs: Set<String>, automatic: Bool, targetVersion: String?) -> Bool {
        guard enabledSourceIDs.contains(sourceID) else { return false }
        return !automatic || canInstallAutomatically(sourceID: sourceID, targetVersion: targetVersion)
    }

    /// Returns `.eligible` only if `publishedAt` is nil (unknown age) or at least `cooldownHours` old.
    /// Pass `failClosedWhenUnknown: true` to keep unknown-age releases waiting until verified.
    public static func evaluateCooldown(
        publishedAt: Date?,
        cooldownHours: Int,
        now: Date = Date(),
        failClosedWhenUnknown: Bool = false
    ) -> CooldownDecision {
        guard let publishedAt else {
            return failClosedWhenUnknown ? .coolingDown(hoursRemaining: max(1, cooldownHours)) : .eligible
        }
        let requiredHours = Double(max(0, cooldownHours))
        let elapsedHours = now.timeIntervalSince(publishedAt) / 3600.0
        if elapsedHours >= requiredHours {
            return .eligible
        }
        let remaining = max(1, Int(ceil(requiredHours - elapsedHours)))
        return .coolingDown(hoursRemaining: remaining)
    }

    /// Selects the highest semantic non-prerelease version that is strictly newer than `currentVersion`
    /// and published on or before `now - cooldownHours`. Prevents backport downgrades.
    public static func selectSafeVersion(
        datedVersions: [(version: String, publishedAt: Date)],
        currentVersion: String,
        cooldownHours: Int,
        latestVersion: String? = nil,
        now: Date = Date()
    ) -> String? {
        let cutoff = now.addingTimeInterval(-TimeInterval(max(0, cooldownHours) * 3600))
        return datedVersions
            .filter {
                !isPrerelease($0.version)
                    && $0.publishedAt <= cutoff
                    && compareVersions($0.version, currentVersion) > 0
                    && (latestVersion == nil || compareVersions($0.version, latestVersion!) <= 0)
            }
            .sorted { compareVersions($0.version, $1.version) > 0 }
            .first?
            .version
    }

    /// Detects semver and PEP 440 prereleases without false-positiving on post-releases or build metadata.
    public static func isPrerelease(_ version: String) -> Bool {
        let main = version.split(separator: "+", maxSplits: 1).first.map(String.init) ?? version
        let lower = main.lowercased()
        if lower.contains("-post") || lower.contains(".post") {
            return false
        }
        // Semver prerelease tags like 1.2.3-alpha.1, 1.2.3-beta, 1.2.3-rc.1, 1.2.3-dev
        if lower.range(of: #"-(alpha|beta|rc|dev|pre|preview|nightly|canary)\b"#, options: .regularExpression) != nil {
            return true
        }
        // Generic hyphenated prerelease (e.g. 2.0.0-1) excluding post-release handled above
        if lower.contains("-") {
            return true
        }
        // PEP 440 compact markers like 1.2.3a1, 1.2.3b2, 1.2.3rc1, 1.2.3.dev0
        return lower.range(of: #"(\.dev\d*|(\d+)(a|b|rc)\d+)$"#, options: .regularExpression) != nil
    }

    /// Compares dotted numeric version strings (e.g. "1.10.0" > "1.9.2", and "1.2.3" > "1.2.3a1").
    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        func numericParts(_ v: String) -> [Int] {
            let withoutBuild = v.split(separator: "+", maxSplits: 1).first.map(String.init) ?? v
            return withoutBuild
                .trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                .split(separator: "-")
                .first?
                .split(separator: ".")
                .map { segment in
                    let digits = segment.prefix { $0.isNumber }
                    return Int(digits) ?? 0
                } ?? []
        }
        let a = numericParts(lhs)
        let b = numericParts(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av < bv ? -1 : 1 }
        }
        let aPre = isPrerelease(lhs)
        let bPre = isPrerelease(rhs)
        if aPre != bPre {
            return aPre ? -1 : 1
        }
        return 0
    }

    /// Human-readable wait duration string (avoids "72 hours" / "168 hours").
    public static func formatWaitDuration(hours: Int) -> String {
        switch hours {
        case ..<1: return "No wait"
        case 1: return "1 hour"
        case 24: return "24 hours"
        case 168: return "1 week"
        case let h where h % 168 == 0:
            let weeks = h / 168
            return "\(weeks) week\(weeks == 1 ? "" : "s")"
        case let h where h >= 48 && h % 24 == 0:
            let days = h / 24
            return "\(days) days"
        default:
            return "\(hours) hours"
        }
    }

    /// Parses a line from `uv tool list` into `(packageName, installedVersion)`, stripping `[extras]`.
    public static func parseUvToolLine(_ line: String) -> (name: String, version: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              !trimmed.lowercased().hasPrefix("no tools"),
              !trimmed.lowercased().hasPrefix("warning") else {
            return nil
        }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 2 else { return nil }

        let rawPkg = String(parts[0])
        let pkg = rawPkg.split(separator: "[", maxSplits: 1).first.map(String.init) ?? rawPkg
        guard !pkg.isEmpty else { return nil }

        let rawVersion = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard rawVersion.first?.isNumber == true else { return nil }
        return (pkg, rawVersion)
    }

    /// Parses the first pending update label from `softwareupdate --list` output.
    public static func parseMacOSUpdateLabel(from stdout: String) -> String? {
        stdout
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.hasPrefix("* Label:") })?
            .replacingOccurrences(of: "* Label:", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
