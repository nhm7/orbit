import Foundation

public enum SyncRules {
    /// Matches exact filenames and `*.ext` suffix globs (case-insensitive for extensions).
    public static func shouldExclude(name: String, patterns: [String]) -> Bool {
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

    /// Builds a collision-safe conflict copy filename beside the original file.
    public static func conflictCopyURL(for original: URL, at date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let stamp = formatter.string(from: date)
        let base = original.deletingPathExtension().lastPathComponent
        let ext = original.pathExtension
        let name = ext.isEmpty ? "\(base) (conflict \(stamp))" : "\(base) (conflict \(stamp)).\(ext)"
        return original.deletingLastPathComponent().appendingPathComponent(name)
    }
}
