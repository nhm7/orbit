import Foundation

/// Parsed entry from `brew outdated --json=v2`.
public struct ParsedOutdatedEntry: Equatable, Sendable {
    public let name: String
    public let installedVersion: String
    public let latestVersion: String
    public let isCask: Bool

    public init(name: String, installedVersion: String, latestVersion: String, isCask: Bool) {
        self.name = name
        self.installedVersion = installedVersion
        self.latestVersion = latestVersion
        self.isCask = isCask
    }
}

/// Dated non-prerelease version parsed from npm or PyPI registry metadata.
public struct ParsedDatedVersion: Equatable, Sendable {
    public let version: String
    public let publishedAt: Date

    public init(version: String, publishedAt: Date) {
        self.version = version
        self.publishedAt = publishedAt
    }
}

/// Latest version and non-prerelease publication dates parsed from npm or PyPI JSON.
public struct ParsedRegistryMetadata: Equatable, Sendable {
    public let latestVersion: String
    public let datedVersions: [ParsedDatedVersion]

    public init(latestVersion: String, datedVersions: [ParsedDatedVersion]) {
        self.latestVersion = latestVersion
        self.datedVersions = datedVersions
    }
}

/// Pure-Foundation parsers for Homebrew, npm, and PyPI upgrade check outputs.
public enum UpgradeParsers {
    /// Parses `brew outdated --json=v2`, skipping pinned entries, cask `"latest"`, and unsafe package names.
    /// Returns `nil` when `data` is not a valid JSON object.
    public static func parseHomebrewOutdated(
        data: Data,
        includeFormulae: Bool,
        includeCasks: Bool
    ) -> [ParsedOutdatedEntry]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var results: [ParsedOutdatedEntry] = []

        func appendIfNewer(raw: [String: Any], isCask: Bool) {
            if (raw["pinned"] as? Bool) == true { return }
            guard let name = raw["name"] as? String,
                  UpgradePolicy.isSafePackageSpec(name),
                  let installedList = raw["installed_versions"] as? [String],
                  let installed = installedList.sorted(by: { UpgradePolicy.compareVersions($0, $1) > 0 }).first,
                  let latest = raw["current_version"] as? String else { return }
            if isCask && latest == "latest" { return }
            guard UpgradePolicy.compareVersions(latest, installed) > 0 else { return }
            results.append(ParsedOutdatedEntry(
                name: name,
                installedVersion: installed,
                latestVersion: latest,
                isCask: isCask
            ))
        }

        if includeFormulae, let formulae = json["formulae"] as? [[String: Any]] {
            for f in formulae { appendIfNewer(raw: f, isCask: false) }
        }
        if includeCasks, let casks = json["casks"] as? [[String: Any]] {
            for c in casks { appendIfNewer(raw: c, isCask: true) }
        }
        return results
    }

    public enum NpmOutdatedParseResult: Equatable, Sendable {
        case packages([(name: String, currentVersion: String)])
        case apiError(String)
        case invalidJSON

        public static func == (lhs: NpmOutdatedParseResult, rhs: NpmOutdatedParseResult) -> Bool {
            switch (lhs, rhs) {
            case (.invalidJSON, .invalidJSON):
                return true
            case (.apiError(let a), .apiError(let b)):
                return a == b
            case (.packages(let a), .packages(let b)):
                guard a.count == b.count else { return false }
                return zip(a, b).allSatisfy { $0.name == $1.name && $0.currentVersion == $1.currentVersion }
            default:
                return false
            }
        }
    }

    /// Parses `npm outdated -g --json`, rejecting error envelopes, unsafe specs, and non-version entries (e.g. `"linked"`).
    public static func parseNpmOutdated(data: Data, skipClaudeCode: Bool) -> NpmOutdatedParseResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .invalidJSON
        }
        if let errObj = json["error"] as? [String: Any], (errObj["code"] != nil || errObj["summary"] != nil) {
            let summary = (errObj["summary"] as? String) ?? (errObj["code"] as? String) ?? "unknown error"
            return .apiError(summary)
        }
        var pairs: [(name: String, currentVersion: String)] = []
        for (pkg, raw) in json where !(skipClaudeCode && pkg == "@anthropic-ai/claude-code") {
            guard UpgradePolicy.isSafePackageSpec(pkg),
                  let info = raw as? [String: Any],
                  let current = info["current"] as? String,
                  UpgradePolicy.isValidInstalledVersion(current) else { continue }
            pairs.append((name: pkg, currentVersion: current))
        }
        return .packages(pairs.sorted { $0.name < $1.name })
    }

    /// Extracts the installed version for `packageName` from `npm list -g --depth=0 --json`.
    public static func parseNpmInstalledVersion(data: Data, packageName: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deps = json["dependencies"] as? [String: [String: Any]],
              let ver = deps[packageName]?["version"] as? String,
              UpgradePolicy.isValidInstalledVersion(ver) else {
            return nil
        }
        return ver
    }

    /// Parses npm registry packument metadata, filtering deprecated releases, prereleases, and invalid dates.
    public static func parseNpmRegistryMetadata(data: Data) -> ParsedRegistryMetadata? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let distTags = json["dist-tags"] as? [String: Any],
              let latest = distTags["latest"] as? String,
              UpgradePolicy.isSafeVersion(latest),
              let times = json["time"] as? [String: Any],
              let publishedVersions = json["versions"] as? [String: Any] else {
            return nil
        }
        let dated = times.compactMap { version, rawDate -> ParsedDatedVersion? in
            guard version != "created", version != "modified", version != "unpublished",
                  let dateStr = rawDate as? String,
                  let versionMeta = publishedVersions[version] as? [String: Any],
                  ((versionMeta["deprecated"] as? String)?.isEmpty ?? true),
                  (versionMeta["deprecated"] as? Bool) != true,
                  !UpgradePolicy.isPrerelease(version),
                  let date = DriveHelpers.parseRFC3339(dateStr) else {
                return nil
            }
            return ParsedDatedVersion(version: version, publishedAt: date)
        }
        return ParsedRegistryMetadata(latestVersion: latest, datedVersions: dated)
    }

    /// Normalizes a package name per PEP 503 (`[-_.]+` collapsed to `-`, lowercased).
    public static func normalizePyPIName(_ name: String) -> String {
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

    /// Parses PyPI project JSON, excluding prereleases and yanked files and using each version's earliest upload timestamp.
    public static func parsePyPIRegistryMetadata(data: Data) -> ParsedRegistryMetadata? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = json["info"] as? [String: Any],
              let latest = info["version"] as? String,
              UpgradePolicy.isSafeVersion(latest),
              let releases = json["releases"] as? [String: Any] else {
            return nil
        }
        let dated = releases.compactMap { version, rawFiles -> ParsedDatedVersion? in
            guard !UpgradePolicy.isPrerelease(version),
                  let files = rawFiles as? [[String: Any]] else {
                return nil
            }
            let earliestDate = files
                .filter { ($0["yanked"] as? Bool) != true }
                .compactMap { $0["upload_time_iso_8601"] as? String }
                .compactMap { DriveHelpers.parseRFC3339($0) }
                .min()
            guard let earliestDate else { return nil }
            return ParsedDatedVersion(version: version, publishedAt: earliestDate)
        }
        return ParsedRegistryMetadata(latestVersion: latest, datedVersions: dated)
    }
}
