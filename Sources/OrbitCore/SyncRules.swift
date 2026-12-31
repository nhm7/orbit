import Foundation

public enum SyncRules {
    private static let conflictCopyRegex = #" \(conflict \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2}(?:-\d+)?\)"#

    /// Matches exact filenames and `*.ext` suffix globs (case-insensitive for extensions).
    public static func shouldExclude(name: String, patterns: [String]) -> Bool {
        if name.hasSuffix(".orbit-tmp") {
            return true
        }
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.isEmpty { continue }
            if pattern.hasPrefix("*.") {
                guard pattern.count > 2 else { continue }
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

    /// Returns true only for Orbit-generated timestamped conflict backup copies.
    public static func isConflictCopy(name: String) -> Bool {
        name.range(of: conflictCopyRegex, options: .regularExpression) != nil
    }

    /// Builds a collision-safe conflict copy filename beside the original file using POSIX locale formatting.
    public static func conflictCopyURL(
        for original: URL,
        existingNames: Set<String> = [],
        at date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        formatter.timeZone = timeZone
        let stamp = formatter.string(from: date)

        let dir = original.deletingLastPathComponent()
        let filename = original.lastPathComponent
        let (base, ext) = splitBaseAndExtension(filename)

        var counter = 1
        while true {
            let suffix = counter == 1 ? "" : "-\(counter)"
            let candidate = ext.isEmpty
                ? "\(base) (conflict \(stamp)\(suffix))"
                : "\(base) (conflict \(stamp)\(suffix)).\(ext)"
            if !existingNames.contains(candidate) {
                return dir.appendingPathComponent(candidate)
            }
            counter += 1
        }
    }

    private static func splitBaseAndExtension(_ filename: String) -> (String, String) {
        // Keep dotfiles like ".gitignore" intact as base names
        if filename.hasPrefix(".") && !filename.dropFirst().contains(".") {
            return (filename, "")
        }
        let ns = filename as NSString
        let ext = ns.pathExtension
        if ext.isEmpty {
            return (filename, "")
        }
        return (ns.deletingPathExtension, ext)
    }
}
