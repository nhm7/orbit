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
}
