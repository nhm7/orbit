import Foundation

public enum SyncRules {
    /// Matches exact filenames and `*.ext` suffix globs (case-insensitive for extensions).
    public static func shouldExclude(name: String, patterns: [String]) -> Bool {
        if name.hasSuffix(".orbit-tmp") {
            return true
        }
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.isEmpty { continue }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst()).lowercased()
                if name.lowercased().hasSuffix(suffix) {
                    return true
                }
            } else if name == pattern {
                return true
            }
        }
        return false
    }

    /// Drive names must be a single safe local path component.
    public static func isSafePathComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Returns true if a filename looks like an Orbit conflict backup copy.
    public static func isConflictCopy(name: String) -> Bool {
        name.contains(" (conflict ")
    }

    /// Builds a collision-safe conflict copy filename beside the original file using local time with seconds.
    public static func conflictCopyURL(
        for original: URL,
        at date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        formatter.timeZone = timeZone
        let stamp = formatter.string(from: date)
        let base = original.deletingPathExtension().lastPathComponent
        let ext = original.pathExtension
        let name = ext.isEmpty ? "\(base) (conflict \(stamp))" : "\(base) (conflict \(stamp)).\(ext)"
        return original.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// Normalizes paths and rejects identical or nested source/destination folders.
    public static func areFoldersSafeToSync(first: String, second: String) -> Bool {
        let a = URL(fileURLWithPath: first).standardizedFileURL.path
        let b = URL(fileURLWithPath: second).standardizedFileURL.path
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return false }
        if a.hasPrefix(b + "/") || b.hasPrefix(a + "/") { return false }
        return true
    }
}
