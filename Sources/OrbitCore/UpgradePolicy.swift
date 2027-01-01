import Foundation

public enum CooldownDecision: Equatable, Sendable {
    case eligible
    case coolingDown(hoursRemaining: Int)
}

public enum UpgradePolicy {
    /// Background installs are limited to sources that can pin a selected version.
    /// Native/unrecognized Claude Code installs stay manual; npm-installed Claude Code requires approval.
    public static func canInstallAutomatically(sourceID: String, targetVersion: String?) -> Bool {
        guard let targetVersion, isSafeVersion(targetVersion) else { return false }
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
        let required = max(0, cooldownHours)
        if required == 0 {
            return .eligible
        }
        guard let publishedAt else {
            return failClosedWhenUnknown ? .coolingDown(hoursRemaining: required) : .eligible
        }
        let requiredHours = Double(required)
        let elapsedHours = now.timeIntervalSince(publishedAt) / 3600.0
        if elapsedHours >= requiredHours {
            return .eligible
        }
        let rawRemaining = ceil(requiredHours - elapsedHours)
        let remaining = rawRemaining >= Double(Int.max) ? Int.max : max(1, Int(rawRemaining))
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
            .filter { entry in
                let withinLatest = latestVersion.map { compareVersions(entry.version, $0) <= 0 } ?? true
                return !isPrerelease(entry.version)
                    && isSafeVersion(entry.version)
                    && entry.publishedAt <= cutoff
                    && compareVersions(entry.version, currentVersion) > 0
                    && withinLatest
            }
            .sorted { compareVersions($0.version, $1.version) > 0 }
            .first?
            .version
    }

    private static let postSuffixPattern = #"(?:[.-]|(?<=\d))post(\d*)\z"#
    private static let postWithDevPattern = #"(?:[.-]|(?<=\d))post(\d*)\.dev(\d*)\z"#
    private static let pep440PreCheckPattern = #"(?:(?:\d|\.)(?:dev|alpha|beta|preview|pre|rc|nightly|canary|a|b|c)(?:\.?\d+)*)\z"#
    private static let pep440PreStripPattern = #"(?:\.(?:dev|nightly|canary|alpha|beta|preview|pre|rc|a|b|c)(?:[.\-\d]|$)|(?<=\d)(?:dev|nightly|canary|alpha|beta|preview|pre|rc|a|b|c)(?:[.\-\d]|$)).*\z"#
    private static let preTagExtractPattern = #"(?:^|[.\-_\d])(dev|nightly|canary|alpha|beta|preview|pre|rc|a|b|c)(?=[.\-\d]|$)[.\-]?(\d*(?:\.\d+)*)"#
    private static let safePackageSpecPattern = #"\A[@A-Za-z0-9._/\[\],+-]+\z"#
    private static let safeExtraPattern = #"\A[A-Za-z0-9._-]+\z"#
    private static let safeVersionPattern = #"\A(?:[0-9]+!)?[A-Za-z0-9._+,-]+\z"#
    private static let uvNonDottedVersionPattern = #"\A\d+(?:a|b|c|rc|pre|preview|alpha|beta|dev|post|nightly|canary)\d*\z"#
    private static let postSuffixRegex = try! NSRegularExpression(pattern: postSuffixPattern)
    private static let postWithDevRegex = try! NSRegularExpression(pattern: postWithDevPattern)
    private static let preTagExtractRegex = try! NSRegularExpression(pattern: preTagExtractPattern)
    private static let pep440PreCheckRegex = try! NSRegularExpression(pattern: pep440PreCheckPattern)
    private static let pep440PreStripRegex = try! NSRegularExpression(pattern: pep440PreStripPattern)
    private static let safePackageSpecRegex = try! NSRegularExpression(pattern: safePackageSpecPattern)
    private static let safeExtraRegex = try! NSRegularExpression(pattern: safeExtraPattern)
    private static let safeVersionRegex = try! NSRegularExpression(pattern: safeVersionPattern)
    private static let uvNonDottedVersionRegex = try! NSRegularExpression(pattern: uvNonDottedVersionPattern, options: [.caseInsensitive])

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    public enum ClaudeCodeInstallMethod: Equatable, Sendable {
        case npm
        case homebrewCask
        case native
        case unknown
    }

    /// Classifies a symlink-resolved `claude` executable path so Orbit avoids double-reporting
    /// Homebrew cask installs or running `npm list -g` against native installs.
    public static func classifyClaudeCodeInstall(resolvedExecutablePath: String) -> ClaudeCodeInstallMethod {
        let lower = resolvedExecutablePath.lowercased()
        if lower.contains("/.bun/") || lower.contains("/pnpm/") || lower.contains("/.pnpm/")
            || lower.contains("/yarn/") || lower.contains("/.yarn/") {
            return .unknown
        }
        if lower.contains("/node_modules/@anthropic-ai/claude-code/") {
            return .npm
        }
        if lower.contains("/caskroom/claude-code/") || lower.contains("/caskroom/claude-code@") {
            return .homebrewCask
        }
        if lower.contains("/.local/share/claude/versions/") || lower.hasSuffix("/.local/bin/claude") {
            return .native
        }
        return .unknown
    }

    private static let claudeVersionRegex = try! NSRegularExpression(pattern: #"\b[vV]?(\d+\.\d+\.\d+(?:[-+][A-Za-z0-9._-]+)?)\b"#)

    /// Extracts the semantic version string from `claude --version` output.
    /// Skips diagnostic warning/error lines and prefers a line mentioning "Claude Code".
    public static func parseClaudeVersion(from output: String) -> String? {
        let lines = output.split(whereSeparator: { $0.isNewline }).map(String.init)
        let candidates = lines.filter { line in
            let lower = line.trimmingCharacters(in: .whitespaces).lowercased()
            return !lower.hasPrefix("warning:") && !lower.hasPrefix("error:")
        }
        let prioritized = candidates.filter { $0.localizedCaseInsensitiveContains("claude code") } + candidates.reversed()
        for line in prioritized {
            guard let match = claudeVersionRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: line) else {
                continue
            }
            let version = String(line[range])
            if isSafeVersion(version) {
                return version
            }
        }
        return nil
    }

    /// Detects semver and PEP 440 prereleases (including dot-separated tags like `1.0.0.rc.1`)
    /// without false-positiving on post-releases or build metadata.
    /// Prereleases carrying a `.post` suffix (e.g. `1.0.0a1.post1`) or `.postN.devM` remain classified as prereleases.
    public static func isPrerelease(_ version: String) -> Bool {
        let (_, stripped) = stripEpochAndPost(version)
        if stripped.contains("-") {
            return true
        }
        return matches(pep440PreCheckRegex, stripped)
    }

    /// Compares dotted numeric, PEP 440 epoch/pre/post/post.dev, Homebrew `_rev`/cask `,build`, and semver version strings.
    public static func compareVersions(_ lhs: String, _ rhs: String) -> Int {
        let (aEpoch, aBody, aPost, aPostDev) = decomposeForComparison(lhs)
        let (bEpoch, bBody, bPost, bPostDev) = decomposeForComparison(rhs)
        if aEpoch != bEpoch { return aEpoch < bEpoch ? -1 : 1 }

        let a = releaseNumericParts(aBody)
        let b = releaseNumericParts(bBody)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av < bv ? -1 : 1 }
        }

        let aPre = prereleaseSegments(aBody)
        let bPre = prereleaseSegments(bBody)
        switch (aPre, bPre) {
        case let (ap?, bp?):
            let segCount = min(ap.count, bp.count)
            for i in 0..<segCount {
                if ap[i].phase != bp[i].phase { return ap[i].phase < bp[i].phase ? -1 : 1 }
                let nCount = max(ap[i].numbers.count, bp[i].numbers.count)
                for j in 0..<nCount {
                    let an = j < ap[i].numbers.count ? ap[i].numbers[j] : 0
                    let bn = j < bp[i].numbers.count ? bp[i].numbers[j] : 0
                    if an != bn { return an < bn ? -1 : 1 }
                }
            }
            if ap.count != bp.count {
                // Chained `.dev` / `.nightly` / `.canary` segment (e.g. `1.2.3a2.dev1`) precedes the bare prerelease (`1.2.3a2`).
                if ap.count > bp.count {
                    return ap[segCount].phase == 0 ? -1 : 1
                } else {
                    return bp[segCount].phase == 0 ? 1 : -1
                }
            }
        case (_?, nil):
            return -1
        case (nil, _?):
            return 1
        case (nil, nil):
            break
        }

        if aPost != bPost { return aPost < bPost ? -1 : 1 }
        switch (aPostDev, bPostDev) {
        case let (ad?, bd?):
            if ad != bd { return ad < bd ? -1 : 1 }
        case (_?, nil):
            return -1
        case (nil, _?):
            return 1
        case (nil, nil):
            break
        }

        let aRev = revisionParts(aBody)
        let bRev = revisionParts(bBody)
        let revCount = max(aRev.count, bRev.count)
        for i in 0..<revCount {
            let ar = i < aRev.count ? aRev[i] : -1
            let br = i < bRev.count ? bRev[i] : -1
            if ar != br { return ar < br ? -1 : 1 }
        }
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
        guard !spec.isEmpty,
              !spec.hasPrefix("-"),
              spec != ".",
              spec != "..",
              spec != "@",
              !spec.hasPrefix("/"),
              !spec.hasSuffix("/"),
              matches(safePackageSpecRegex, spec) else {
            return false
        }
        if let openIdx = spec.firstIndex(of: "[") {
            let extrasPart = spec[openIdx...]
            guard extrasPart.hasSuffix("]"), extrasPart.count >= 3 else { return false }
            let inner = extrasPart.dropFirst().dropLast()
            guard !inner.contains("["), !inner.contains("]") else { return false }
            let extras = inner.split(separator: ",", omittingEmptySubsequences: false)
            guard extras.allSatisfy({ !$0.isEmpty && matches(safeExtraRegex, String($0)) }) else {
                return false
            }
        } else if spec.contains("]") {
            return false
        }
        let basePart = spec.split(separator: "[", maxSplits: 1).first.map(String.init) ?? spec
        guard !basePart.isEmpty, !basePart.contains(",") else { return false }
        let atCheck = basePart.hasPrefix("@") ? basePart.dropFirst() : basePart[...]
        let atParts = atCheck.split(separator: "@", omittingEmptySubsequences: false)
        guard atParts.count <= 2, atParts.allSatisfy({ !$0.isEmpty }) else { return false }
        let segments = basePart.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments {
            guard !segment.isEmpty, segment != ".", segment != ".." else { return false }
        }
        return true
    }

    /// Validates a version string before passing it to a CLI tool.
    public static func isSafeVersion(_ version: String) -> Bool {
        guard !version.isEmpty, !version.hasPrefix("-"), !version.hasPrefix("+") else { return false }
        return matches(safeVersionRegex, version)
    }

    /// Rejects non-version values such as npm `"linked"` before comparing or installing updates.
    public static func isValidInstalledVersion(_ version: String, allowLeadingV: Bool = true) -> Bool {
        var trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if allowLeadingV && (trimmed.hasPrefix("v") || trimmed.hasPrefix("V")) {
            trimmed.removeFirst()
        }
        guard let first = trimmed.first, first.isASCII && first.isNumber else { return false }
        let looksLikeVersion = trimmed.contains(".")
            || trimmed.contains("!")
            || matches(uvNonDottedVersionRegex, trimmed)
        return looksLikeVersion && isSafeVersion(trimmed)
    }

    /// Parses a line from `uv tool list` into `(name, specWithExtras, installedVersion)`.
    /// Skips diagnostic lines, editable/local/git tools, and `--show-with` lines (`parts.count != 2`).
    public static func parseUvToolEntry(_ line: String) -> (name: String, spec: String, version: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("-"),
              !lowered.hasPrefix("no tools installed"),
              !lowered.hasPrefix("warning:"),
              !lowered.hasPrefix("error:"),
              !lowered.hasPrefix("note:"),
              !lowered.hasPrefix("with:"),
              !lowered.contains("[with:") else {
            return nil
        }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2 else { return nil }

        let rawSpec = String(parts[0])
        let pkg = rawSpec.split(separator: "[", maxSplits: 1).first.map(String.init) ?? rawSpec
        guard isSafePackageSpec(rawSpec), isSafePackageSpec(pkg) else { return nil }

        var rawVersion = String(parts[1])
        if rawVersion.hasPrefix("v") || rawVersion.hasPrefix("V") {
            rawVersion.removeFirst()
        }
        guard isValidInstalledVersion(rawVersion, allowLeadingV: false) else { return nil }
        return (pkg, rawSpec, rawVersion)
    }

    /// Parses a line from `uv tool list` into `(packageName, installedVersion)`, stripping `[extras]`.
    public static func parseUvToolLine(_ line: String) -> (name: String, version: String)? {
        guard let entry = parseUvToolEntry(line) else { return nil }
        return (entry.name, entry.version)
    }

    /// Parses full `uv tool list --show-extras --show-with` output while tracking skipped tool headers
    /// so a `with:` line belonging to an editable/local/git tool never drops the previous valid tool.
    public static func parseUvToolList(from stdout: String) -> [(name: String, spec: String, version: String)] {
        var tools: [(name: String, spec: String, version: String)] = []
        let lines = stdout.split(whereSeparator: { $0.isNewline }).map(String.init)
        var skipPendingTool = false
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let lowered = trimmed.lowercased()
            if lowered.hasPrefix("with:") || lowered.hasPrefix("[with:") {
                if !tools.isEmpty && !skipPendingTool {
                    tools.removeLast()
                    skipPendingTool = true
                }
                continue
            }
            if trimmed.hasPrefix("-")
                || lowered.hasPrefix("no tools installed")
                || lowered.hasPrefix("warning:")
                || lowered.hasPrefix("error:")
                || lowered.hasPrefix("note:") {
                continue
            }
            if let entry = parseUvToolEntry(rawLine) {
                tools.append(entry)
                skipPendingTool = false
            } else {
                // Unparseable header (e.g. editable/local/inline `[with: ...]`); associate trailing `with:` lines with it.
                skipPendingTool = true
            }
        }
        return tools
    }

    /// Parses all pending update labels from `softwareupdate --list` output.
    public static func parseMacOSUpdateLabels(from stdout: String) -> [String] {
        let prefix = "* Label:"
        return stdout
            .split(whereSeparator: { $0.isNewline })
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
        return labels.first(where: isMacOSUpdateLabel) ?? labels.first
    }

    public static func isMacOSUpdateLabel(_ label: String) -> Bool {
        label.lowercased().hasPrefix("macos")
    }

    /// Rejects empty labels, leading hyphens, and ASCII/C1 control characters before passing to `softwareupdate`.
    public static func isSafeMacOSUpdateLabel(_ label: String?) -> Bool {
        guard let label, !label.isEmpty, !label.hasPrefix("-") else { return false }
        return !label.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value)
        }
    }

    // MARK: - Version Parsing Helpers

    private static func normalizeVersionBody(_ version: String) -> String {
        let withoutBuild = version.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? version
        var trimmed = withoutBuild.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("v") { trimmed.removeFirst() }
        return trimmed
    }

    private static func stripEpochAndPost(_ version: String) -> (epoch: Int, body: String) {
        stripEpochAndPost(normalized: normalizeVersionBody(version))
    }

    private static func stripEpochAndPost(normalized: String) -> (epoch: Int, body: String) {
        let (epoch, rawBody) = splitEpoch(from: normalized)
        let range = NSRange(rawBody.startIndex..., in: rawBody)
        let withoutPost = postSuffixRegex.stringByReplacingMatches(in: rawBody, range: range, withTemplate: "")
        return (epoch, withoutPost)
    }

    private static func splitEpoch(from normalized: String) -> (epoch: Int, body: String) {
        if let bang = normalized.firstIndex(of: "!"),
           let parsedEpoch = Int(normalized[..<bang]), parsedEpoch >= 0 {
            return (parsedEpoch, String(normalized[normalized.index(after: bang)...]))
        }
        return (0, normalized)
    }

    private static func decomposeForComparison(_ version: String) -> (epoch: Int, body: String, post: Int, postDev: Int?) {
        let normalized = normalizeVersionBody(version)
        let (epoch, trimmedBody) = splitEpoch(from: normalized)
        let fullRange = NSRange(trimmedBody.startIndex..., in: trimmedBody)
        if let match = postWithDevRegex.firstMatch(in: trimmedBody, range: fullRange),
           match.numberOfRanges >= 3,
           let matchRange = Range(match.range, in: trimmedBody),
           let postRange = Range(match.range(at: 1), in: trimmedBody),
           let devRange = Range(match.range(at: 2), in: trimmedBody) {
            let postDigits = String(trimmedBody[postRange])
            let devDigits = String(trimmedBody[devRange])
            let postNum = postDigits.isEmpty ? 0 : (Int(postDigits) ?? 0)
            let devNum = devDigits.isEmpty ? 0 : (Int(devDigits) ?? 0)
            return (epoch, String(trimmedBody[..<matchRange.lowerBound]), postNum, devNum)
        }
        let body = postSuffixRegex.stringByReplacingMatches(in: trimmedBody, range: fullRange, withTemplate: "")
        let postNum = postReleaseNumber(normalized: trimmedBody) ?? -1
        return (epoch, body, postNum, nil)
    }

    private static func postReleaseNumber(normalized trimmed: String) -> Int? {
        guard let match = postSuffixRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        let digits = String(trimmed[range])
        return digits.isEmpty ? 0 : Int(digits)
    }

    private static func releaseNumericParts(_ body: String) -> [Int] {
        let withoutHyphenPre = body.split(separator: "-", maxSplits: 1).first.map(String.init) ?? body
        let withoutRevision = withoutHyphenPre
            .split(separator: ",", maxSplits: 1).first.map(String.init)?
            .split(separator: "_", maxSplits: 1).first.map(String.init) ?? withoutHyphenPre
        let range = NSRange(withoutRevision.startIndex..., in: withoutRevision)
        let withoutPep440Pre = pep440PreStripRegex.stringByReplacingMatches(in: withoutRevision, range: range, withTemplate: "")
        return withoutPep440Pre
            .split(separator: ".")
            .map { segment in
                let digits = segment.prefix { $0.isASCII && $0.isNumber }
                return Int(digits) ?? 0
            }
    }

    private static func revisionParts(_ body: String) -> [Int] {
        let base = body.split(separator: "-", maxSplits: 1).first.map(String.init) ?? body
        var parts: [Int] = []
        if let idx = base.firstIndex(of: "_") {
            let tail = base[base.index(after: idx)...].prefix { $0.isASCII && $0.isNumber }
            if let val = Int(tail) { parts.append(val) }
        }
        if let idx = base.firstIndex(of: ",") {
            let segs = base[base.index(after: idx)...].split(separator: ".")
            for seg in segs {
                let digits = seg.prefix { $0.isASCII && $0.isNumber }
                if let val = Int(digits) { parts.append(val) }
            }
        }
        return parts
    }

    private static func prereleaseSegments(_ body: String) -> [(phase: Int, numbers: [Int])]? {
        guard isPrerelease(body) else { return nil }
        let searchText: String
        let strippedReleasePrefix: Bool
        if let dashIdx = body.firstIndex(of: "-") {
            let prefix = String(body[..<dashIdx])
            if matches(pep440PreCheckRegex, prefix) {
                searchText = body
                strippedReleasePrefix = false
            } else {
                searchText = String(body[body.index(after: dashIdx)...])
                strippedReleasePrefix = true
            }
        } else {
            searchText = body
            strippedReleasePrefix = false
        }

        let matches = preTagExtractRegex.matches(in: searchText, range: NSRange(searchText.startIndex..., in: searchText))
        guard !matches.isEmpty else {
            let tailNumbers = searchText.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            return [(phase: 0, numbers: tailNumbers.isEmpty ? [0] : tailNumbers)]
        }

        var segments: [(phase: Int, numbers: [Int])] = []
        if strippedReleasePrefix,
           matches[0].numberOfRanges >= 2,
           let firstTagRange = Range(matches[0].range(at: 1), in: searchText),
           firstTagRange.lowerBound > searchText.startIndex {
            let leadText = searchText[..<firstTagRange.lowerBound]
            let leadNumbers = leadText.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if !leadNumbers.isEmpty {
                segments.append((phase: 0, numbers: leadNumbers))
            }
        }
        for match in matches where match.numberOfRanges >= 3 {
            guard let tagRange = Range(match.range(at: 1), in: searchText),
                  let numRange = Range(match.range(at: 2), in: searchText) else { continue }
            let tag = String(searchText[tagRange]).lowercased()
            let rawNum = String(searchText[numRange])
            let numbers = rawNum.split(separator: ".").compactMap { Int($0) }
            let phase: Int
            switch tag {
            case "dev", "nightly", "canary": phase = 0
            case "a", "alpha": phase = 1
            case "b", "beta": phase = 2
            case "c", "pre", "preview", "rc": phase = 3
            default: phase = 0
            }
            segments.append((phase: phase, numbers: numbers.isEmpty ? [0] : numbers))
        }
        if segments.isEmpty {
            let tailNumbers = searchText.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            return [(phase: 0, numbers: tailNumbers.isEmpty ? [0] : tailNumbers)]
        }
        return segments
    }
}
