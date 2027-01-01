import Foundation

public enum SyncRules {
    private static let conflictCopyFullNameRegex = #" \(conflict [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}\.[0-9]{2}\.[0-9]{2}(?:-[0-9]+)?\)(?:\.[^./\r\n]*)?\z"#
    private static let conflictCopyMatcher = ConflictCopyMatcher(pattern: conflictCopyFullNameRegex)
    private static let maxFilenameBytes = 255
    private static let stampFormatter = ConflictStampFormatter()

    private final class ConflictCopyMatcher: @unchecked Sendable {
        private let regex: NSRegularExpression?
        init(pattern: String) {
            self.regex = try? NSRegularExpression(pattern: pattern)
        }
        func matches(_ value: String) -> Bool {
            guard let regex else { return false }
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return regex.firstMatch(in: value, options: [], range: range) != nil
        }
    }

    private final class ConflictStampFormatter: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.dateFormat = "yyyy-MM-dd HH.mm.ss"
            return f
        }()

        func string(from date: Date, timeZone: TimeZone) -> String {
            lock.lock()
            defer { lock.unlock() }
            formatter.timeZone = timeZone
            return formatter.string(from: date)
        }
    }

    /// Matches exact filenames (case-insensitive) and simple `*` prefix/suffix globs (e.g. `*.gdoc`, `~$*`, `._*`).
    public static func shouldExclude(name: String, patterns: [String]) -> Bool {
        let lowerName = DriveHelpers.canonicalPath(name)
        if lowerName.hasSuffix(".orbit-tmp") {
            return true
        }
        for raw in patterns {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if pattern.isEmpty { continue }
            let lowerPattern = DriveHelpers.canonicalPath(pattern)
            if lowerPattern == "*" || lowerPattern == "*." {
                continue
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

    /// Returns true only for Orbit-generated timestamped conflict backup copies (including dotfiles and extensionless names).
    public static func isConflictCopy(name: String) -> Bool {
        conflictCopyMatcher.matches(name)
    }

    /// Builds a collision-safe conflict copy filename beside the original file using POSIX locale formatting,
    /// truncating the base name (or oversized extension) if needed so both NFC and NFD UTF-8 byte lengths
    /// stay within `NAME_MAX` (255 bytes). Collisions are checked case-insensitively for APFS safety.
    public static func conflictCopyURL(
        for original: URL,
        existingNames: Set<String> = [],
        at date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> URL {
        let stamp = stampFormatter.string(from: date, timeZone: timeZone)

        let dir = original.deletingLastPathComponent()
        let filename = original.lastPathComponent
        let (base, ext) = splitBaseAndExtension(filename)
        let rawExtPart = ext.isEmpty ? "" : ".\(ext)"
        let existingCanonical = Set(existingNames.map(DriveHelpers.canonicalPath))

        var counter = 1
        while true {
            let suffix = counter == 1 ? "" : "-\(counter)"
            let marker = " (conflict \(stamp)\(suffix))"
            let maxExtBytes = max(0, maxFilenameBytes - marker.utf8.count - 1)
            let safeExtPart = DriveHelpers.maxUTF8ByteCount(rawExtPart) <= maxExtBytes ? rawExtPart : truncateUTF8(rawExtPart, maxBytes: maxExtBytes)
            let maxBaseBytes = max(0, maxFilenameBytes - marker.utf8.count - DriveHelpers.maxUTF8ByteCount(safeExtPart))
            let safeBase = truncateUTF8(base, maxBytes: maxBaseBytes)
            let candidate = "\(safeBase)\(marker)\(safeExtPart)"
            if !existingCanonical.contains(DriveHelpers.canonicalPath(candidate)) {
                return dir.appendingPathComponent(candidate)
            }
            counter += 1
        }
    }

    private static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard DriveHelpers.maxUTF8ByteCount(value) > maxBytes else { return value }
        var result = ""
        for ch in value {
            let candidate = result + String(ch)
            if DriveHelpers.maxUTF8ByteCount(candidate) > maxBytes { break }
            result = candidate
        }
        return result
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
