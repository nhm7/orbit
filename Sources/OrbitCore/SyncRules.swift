import Foundation

public enum SyncRules {
    private static let conflictCopySuffixRegex = #" \(conflict \d{4}-\d{2}-\d{2} \d{2}\.\d{2}\.\d{2}(?:-\d+)?\)$"#
    private static let maxFilenameBytes = 255

    /// Matches exact filenames (case-insensitive) and simple `*` prefix/suffix globs (e.g. `*.gdoc`, `~$*`, `._*`).
    public static func shouldExclude(name: String, patterns: [String]) -> Bool {
        let lowerName = name.lowercased()
        if lowerName.hasSuffix(".orbit-tmp") {
            return true
        }
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.isEmpty { continue }
            let lowerPattern = pattern.lowercased()
            if lowerPattern.hasPrefix("*.") {
                guard lowerPattern.count > 2 else { continue }
                let suffix = String(lowerPattern.dropFirst())
                if lowerName.hasSuffix(suffix) {
                    return true
                }
            } else if lowerPattern.hasPrefix("*") && lowerPattern.count > 1 && !lowerPattern.dropFirst().contains("*") {
                let suffix = String(lowerPattern.dropFirst())
                if lowerName.hasSuffix(suffix) {
                    return true
                }
            } else if lowerPattern.hasSuffix("*") && lowerPattern.count > 1 && !lowerPattern.dropLast().contains("*") {
                let prefix = String(lowerPattern.dropLast())
                if lowerName.hasPrefix(prefix) {
                    return true
                }
            } else if lowerName == lowerPattern {
                return true
            }
        }
        return false
    }

    /// Returns true only for Orbit-generated timestamped conflict backup copies (anchored at base-name end).
    public static func isConflictCopy(name: String) -> Bool {
        let (base, _) = splitBaseAndExtension(name)
        return base.range(of: conflictCopySuffixRegex, options: .regularExpression) != nil
    }

    /// Builds a collision-safe conflict copy filename beside the original file using POSIX locale formatting,
    /// truncating the base name if needed so UTF-8 byte length stays within `NAME_MAX` (255 bytes).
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
        let extPart = ext.isEmpty ? "" : ".\(ext)"

        var counter = 1
        while true {
            let suffix = counter == 1 ? "" : "-\(counter)"
            let marker = " (conflict \(stamp)\(suffix))"
            let maxBaseBytes = max(1, maxFilenameBytes - marker.utf8.count - extPart.utf8.count)
            let safeBase = truncateUTF8(base, maxBytes: maxBaseBytes)
            let candidate = "\(safeBase)\(marker)\(extPart)"
            if !existingNames.contains(candidate) {
                return dir.appendingPathComponent(candidate)
            }
            counter += 1
        }
    }

    private static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        var used = 0
        var result = ""
        for ch in value {
            let chBytes = String(ch).utf8.count
            if used + chBytes > maxBytes { break }
            result.append(ch)
            used += chBytes
        }
        return result.isEmpty ? "file" : result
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
