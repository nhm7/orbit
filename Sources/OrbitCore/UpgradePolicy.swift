import Foundation

public enum CooldownDecision: Equatable, Sendable {
    case eligible
    case coolingDown(hoursRemaining: Int)
}

public enum UpgradePolicy {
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
        now: Date = Date()
    ) -> String? {
        let cutoff = now.addingTimeInterval(-TimeInterval(max(0, cooldownHours) * 3600))
        return datedVersions
            .filter {
                !isPrerelease($0.version)
                    && $0.publishedAt <= cutoff
                    && compareVersions($0.version, currentVersion) > 0
            }
            .sorted { compareVersions($0.version, $1.version) > 0 }
            .first?
            .version
    }

    public static func isPrerelease(_ version: String) -> Bool {
        let lower = version.lowercased()
        if lower.contains("-") || lower.contains("alpha") || lower.contains("beta") || lower.contains("rc") || lower.contains("dev") {
            return true
        }
        // Catch PEP 440 compact markers like 1.2.3a1 or 1.2.3b2
        return lower.range(of: #"\d+(a|b)\d+"#, options: .regularExpression) != nil
    }

    /// Compares dotted numeric version strings (e.g. "1.10.0" > "1.9.2").
    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        func parts(_ v: String) -> [Int] {
            v.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                .split(separator: ".")
                .map { segment in
                    let digits = segment.prefix { $0.isNumber }
                    return Int(digits) ?? 0
                }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av < bv ? -1 : 1 }
        }
        return 0
    }
}
