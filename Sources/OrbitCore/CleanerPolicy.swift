import Foundation

public enum CleanerPolicy {
    /// Legacy targets remain decodable, but only these can honor the age and Trash settings.
    public static func supportsDirectCleanup(targetID: String) -> Bool {
        targetID == "claudeCode" || targetID == "cargo"
    }

    /// Never follow a symbolic link or accept traversal/control-char names; Cargo cleanup is limited to downloaded crate archives.
    public static func isAllowedFile(targetID: String, name: String, isSymbolicLink: Bool) -> Bool {
        guard !isSymbolicLink,
              supportsDirectCleanup(targetID: targetID),
              !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\0"),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }) else { return false }
        return targetID != "cargo" || isCargoCrateArchive(name: name)
    }

    /// Returns true only when `lastUsed` is strictly older than `minUnusedDays`.
    public static func isEligibleForCleanup(
        lastUsed: Date,
        minUnusedDays: Int,
        now: Date = Date()
    ) -> Bool {
        let days = max(1, minUnusedDays)
        let cutoff = now.addingTimeInterval(-(Double(days) * 86_400.0))
        return lastUsed < cutoff
    }

    /// Returns true only for downloaded Cargo crate archives (`.crate`, case-insensitive).
    public static func isCargoCrateArchive(name: String) -> Bool {
        name.lowercased().hasSuffix(".crate") && name.count > 6
    }

    /// Verifies that `candidate` stays strictly inside `root` after resolving symlinks on both.
    public static func isContainedPath(root: URL, candidate: URL) -> Bool {
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
        let candidateResolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        return candidateResolved.path != rootResolved.path && candidateResolved.path.hasPrefix(rootPrefix)
    }

    /// Validates an environment-variable directory override (e.g. `CLAUDE_CONFIG_DIR`, `CARGO_HOME`).
    /// Rejects control chars, relative or `..` paths, and protected OS/home directories (case-insensitively for APFS).
    public static func validatedEnvDirectory(
        rawValue: String?,
        fallback: URL,
        homeDirectory: URL
    ) -> URL {
        guard let untrimmed = rawValue,
              !untrimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }) else {
            return fallback
        }
        var start = untrimmed.startIndex
        var end = untrimmed.endIndex
        while start < end && (untrimmed[start] == " " || untrimmed[start] == "\t") {
            start = untrimmed.index(after: start)
        }
        while end > start {
            let prev = untrimmed.index(before: end)
            if untrimmed[prev] == " " || untrimmed[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        let raw = String(untrimmed[start..<end])
        guard raw.hasPrefix("/"),
              !raw.split(separator: "/").contains("..") else {
            return fallback
        }
        let standardizedURL = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        let standardized = standardizedURL.path
        let resolved = standardizedURL.resolvingSymlinksInPath().standardizedFileURL.path
        let homeStd = homeDirectory.standardizedFileURL.path.lowercased()
        let homeResolved = homeDirectory.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()

        var exactDisallowed: Set<String> = [
            "/", "/tmp", "/var", "/private", "/private/tmp", "/private/var",
            "/users", "/opt", "/applications", "/library", "/volumes",
            homeStd, homeResolved
        ]
        var prefixDisallowed = [
            "/system", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev"
        ]
        for home in Set([homeStd, homeResolved]) where home != "/" {
            let base = home.hasSuffix("/") ? String(home.dropLast()) : home
            prefixDisallowed.append(contentsOf: [
                "\(base)/desktop",
                "\(base)/documents",
                "\(base)/downloads",
                "\(base)/.ssh"
            ])
            exactDisallowed.insert("\(base)/library")
        }

        func isBlocked(_ path: String) -> Bool {
            let lower = path.lowercased()
            if exactDisallowed.contains(lower) { return true }
            return prefixDisallowed.contains { lower == $0 || lower.hasPrefix($0 + "/") }
        }
        guard !isBlocked(standardized), !isBlocked(resolved) else {
            return fallback
        }
        return URL(fileURLWithPath: standardized, isDirectory: true)
    }
}
