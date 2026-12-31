import Foundation

public enum CleanerPolicy {
    /// Legacy targets remain decodable, but only these can honor the age and Trash settings.
    public static func supportsDirectCleanup(targetID: String) -> Bool {
        targetID == "claudeCode" || targetID == "cargo"
    }

    /// Never follow a symbolic link; Cargo cleanup is limited to downloaded crate archives.
    public static func isAllowedFile(targetID: String, name: String, isSymbolicLink: Bool) -> Bool {
        guard !isSymbolicLink, supportsDirectCleanup(targetID: targetID) else { return false }
        return targetID != "cargo" || name.hasSuffix(".crate")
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

    /// Returns true only for downloaded Cargo crate archives (`.crate`).
    public static func isCargoCrateArchive(name: String) -> Bool {
        name.lowercased().hasSuffix(".crate")
    }

    /// Verifies that `candidate` stays strictly inside `root` after resolving symlinks on both.
    public static func isContainedPath(root: URL, candidate: URL) -> Bool {
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"
        let candidateResolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        return candidateResolved.path.hasPrefix(rootPrefix)
    }
}
