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
        let cutoff = now.addingTimeInterval(-(Double(max(0, cooldownHours)) * 3600.0))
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

    private static let postSuffixPattern = #"[.-]post(\d*)$"#
    private static let preTagPattern = #"(?:[.-]?)(dev|alpha|beta|preview|pre|rc|a|b|c)[.-]?(\d*)$"#
    private static let pep440PreCheckPattern = #"(?:\.dev\d*|(?:\d|\.)(?:alpha|beta|preview|pre|rc|a|b|c)\d*)$"#
    private static let safePackageSpecPattern = #"^[@A-Za-z0-9._/\[\],+-]+$"#
    private static let safeVersionPattern = #"^[A-Za-z0-9._!+-]+$"#

    /// Detects semver and PEP 440 prereleases without false-positiving on post-releases or build metadata.
    /// Prereleases carrying a `.post` suffix (e.g. `1.0.0a1.post1`) remain classified as prereleases.
    public static func isPrerelease(_ version: String) -> Bool {
        let (_, stripped) = stripEpochAndPost(version)
        if stripped.range(of: #"-(alpha|beta|rc|dev|pre|preview|nightly|canary)\b"#, options: .regularExpression) != nil {
            return true
        }
        if stripped.contains("-") {
            return true
        }
        return stripped.range(of: pep440PreCheckPattern, options: .regularExpression) != nil
    }

    /// Compares dotted numeric, PEP 440 epoch/pre/post, and semver version strings.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let (aEpoch, aBody) = stripEpochAndPost(lhs)
        let (bEpoch, bBody) = stripEpochAndPost(rhs)
        if aEpoch != bEpoch { return aEpoch < bEpoch ? -1 : 1 }

        let a = releaseNumericParts(aBody)
        let b = releaseNumericParts(bBody)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av < bv ? -1 : 1 }
        }

        let aPre = prereleaseRank(aBody)
        let bPre = prereleaseRank(bBody)
        switch (aPre, bPre) {
        case let (ap?, bp?):
            if ap.phase != bp.phase { return ap.phase < bp.phase ? -1 : 1 }
            if ap.number != bp.number { return ap.number < bp.number ? -1 : 1 }
        case (_?, nil):
            return -1
        case (nil, _?):
            return 1
        case (nil, nil):
            break
        }

        let aPost = postReleaseNumber(lhs) ?? -1
        let bPost = postReleaseNumber(rhs) ?? -1
        if aPost != bPost { return aPost < bPost ? -1 : 1 }
        return 0
    }

    /// Human-readable wait duration string (avoids "72 hours" / "168 hours").
    public static func formatWaitDuration(hours: Int) -> String {
        switch hours {
        case ..<1: return "No wait"
        case 1: return "1 hour"
        case 24: return "24 hours"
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

    /// Validates a package name or spec (Homebrew, npm, uv) before passing it to a CLI tool.
    public static func isSafePackageSpec(_ spec: String) -> Bool {
        guard !spec.isEmpty, !spec.hasPrefix("-") else { return false }
        return spec.range(of: safePackageSpecPattern, options: .regularExpression) != nil
    }

    /// Validates a version string before passing it to a CLI tool.
    public static func isSafeVersion(_ version: String) -> Bool {
        guard !version.isEmpty, !version.hasPrefix("-") else { return false }
        return version.range(of: safeVersionPattern, options: .regularExpression) != nil
    }

    /// Parses a line from `uv tool list` into `(name, specWithExtras, installedVersion)`.
    public static func parseUvToolEntry(_ line: String) -> (name: String, spec: String, version: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              !trimmed.lowercased().hasPrefix("no tools"),
              !trimmed.lowercased().hasPrefix("warning") else {
            return nil
        }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 2 else { return nil }

        let rawSpec = String(parts[0])
        let pkg = rawSpec.split(separator: "[", maxSplits: 1).first.map(String.init) ?? rawSpec
        guard !pkg.isEmpty else { return nil }

        let rawVersion = String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard rawVersion.first?.isNumber == true else { return nil }
        return (pkg, rawSpec, rawVersion)
    }

    /// Parses a line from `uv tool list` into `(packageName, installedVersion)`, stripping `[extras]`.
    public static func parseUvToolLine(_ line: String) -> (name: String, version: String)? {
        guard let entry = parseUvToolEntry(line) else { return nil }
        return (entry.name, entry.version)
    }

    /// Parses all pending update labels from `softwareupdate --list` output.
    public static func parseMacOSUpdateLabels(from stdout: String) -> [String] {
        let prefix = "* Label:"
        return stdout
            .split(separator: "\n")
            .compactMap { rawLine -> String? in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix(prefix) else { return nil }
                let label = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return label.isEmpty ? nil : label
            }
    }

    /// Parses the preferred pending update label (prefers a macOS OS update when multiple exist).
    public static func parseMacOSUpdateLabel(from stdout: String) -> String? {
        let labels = parseMacOSUpdateLabels(from: stdout)
        return labels.first(where: { $0.lowercased().hasPrefix("macos") }) ?? labels.first
    }

    // MARK: - Version Parsing Helpers

    private static func stripEpochAndPost(_ version: String) -> (epoch: Int, body: String) {
        let withoutBuild = version.split(separator: "+", maxSplits: 1).first.map(String.init) ?? version
        let trimmed = withoutBuild.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).lowercased()
        let epochParts = trimmed.split(separator: "!", maxSplits: 1)
        let epoch: Int
        let rawBody: String
        if epochParts.count == 2, let parsedEpoch = Int(epochParts[0]), parsedEpoch >= 0 {
            epoch = parsedEpoch
            rawBody = String(epochParts[1])
        } else {
            epoch = 0
            rawBody = trimmed
        }
        let withoutPost = rawBody.replacingOccurrences(of: postSuffixPattern, with: "", options: .regularExpression)
        return (epoch, withoutPost)
    }

    private static func postReleaseNumber(_ version: String) -> Int? {
        let withoutBuild = version.split(separator: "+", maxSplits: 1).first.map(String.init) ?? version
        let trimmed = withoutBuild.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).lowercased()
        guard let regex = try? NSRegularExpression(pattern: postSuffixPattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        let digits = String(trimmed[range])
        return digits.isEmpty ? 0 : Int(digits)
    }

    private static func releaseNumericParts(_ body: String) -> [Int] {
        let withoutHyphenPre = body.split(separator: "-", maxSplits: 1).first.map(String.init) ?? body
        let withoutPep440Pre = withoutHyphenPre.replacingOccurrences(
            of: pep440PreCheckPattern,
            with: "",
            options: .regularExpression
        )
        return withoutPep440Pre
            .split(separator: ".")
            .map { segment in
                let digits = segment.prefix { $0.isNumber }
                return Int(digits) ?? 0
            }
    }

    private static func prereleaseRank(_ body: String) -> (phase: Int, number: Int)? {
        guard isPrerelease(body) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: preTagPattern),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              match.numberOfRanges >= 3,
              let tagRange = Range(match.range(at: 1), in: body),
              let numRange = Range(match.range(at: 2), in: body) else {
            let tailDigits = body.split(separator: "-").last.flatMap { Int($0) } ?? 0
            return (phase: 4, number: tailDigits)
        }
        let tag = String(body[tagRange]).lowercased()
        let number = Int(body[numRange]) ?? 0
        let phase: Int
        switch tag {
        case "dev": phase = 0
        case "a", "alpha": phase = 1
        case "b", "beta": phase = 2
        case "c", "pre", "preview", "rc": phase = 3
        default: phase = 4
        }
        return (phase: phase, number: number)
    }
}
