import Foundation

public enum CooldownDecision: Equatable {
    case eligible
    case coolingDown(hoursRemaining: Int)
}

public enum UpgradePolicy {
    /// Returns `.eligible` only if `publishedAt` is nil (unknown age) or at least `cooldownHours` old.
    public static func evaluateCooldown(
        publishedAt: Date?,
        cooldownHours: Int,
        now: Date = Date()
    ) -> CooldownDecision {
        guard let publishedAt else {
            return .eligible
        }
        let requiredHours = Double(max(0, cooldownHours))
        let elapsedHours = now.timeIntervalSince(publishedAt) / 3600.0
        if elapsedHours >= requiredHours {
            return .eligible
        }
        let remaining = max(1, Int(ceil(requiredHours - elapsedHours)))
        return .coolingDown(hoursRemaining: remaining)
    }

    /// Selects the newest non-prerelease version published on or before `now - cooldownHours`.
    public static func selectSafeVersion(
        datedVersions: [(version: String, publishedAt: Date)],
        currentVersion: String,
        cooldownHours: Int,
        now: Date = Date()
    ) -> String? {
        let cutoff = now.addingTimeInterval(-TimeInterval(max(0, cooldownHours) * 3600))
        return datedVersions
            .filter { !isPrerelease($0.version) && $0.version != currentVersion }
            .sorted { $0.publishedAt > $1.publishedAt }
            .first { $0.publishedAt <= cutoff }?
            .version
    }

    public static func isPrerelease(_ version: String) -> Bool {
        let lower = version.lowercased()
        return lower.contains("-") || lower.contains("alpha") || lower.contains("beta") || lower.contains("rc")
    }
}
