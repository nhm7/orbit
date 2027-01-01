import Foundation

public enum DriveHelpers {
    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let rfc3339Parser = RFC3339Parser()

    private final class RFC3339Parser: @unchecked Sendable {
        private let lock = NSLock()
        private let withFractional: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        private let standard: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        func parse(_ raw: String) -> Date? {
            // Handle fractional seconds explicitly so macOS and Linux Foundation behave identically.
            if let dotIdx = raw.lastIndex(of: "."),
               let tIdx = raw.firstIndex(of: "T") ?? raw.firstIndex(of: "t"),
               dotIdx > tIdx {
                let afterDot = raw[raw.index(after: dotIdx)...]
                let digits = afterDot.prefix { $0.isASCII && $0.isNumber }
                let tz = afterDot.dropFirst(digits.count)
                guard !digits.isEmpty && (tz == "Z" || tz == "z" || tz.hasPrefix("+") || tz.hasPrefix("-")) else {
                    return nil
                }
                let whole = String(raw[..<dotIdx]) + String(tz)
                lock.lock()
                let base = standard.date(from: whole)
                lock.unlock()
                if let base, let fraction = Double("0." + digits) {
                    return base.addingTimeInterval(fraction)
                }
                return nil
            }
            lock.lock()
            defer { lock.unlock() }
            return standard.date(from: raw)
        }

        func format(_ date: Date) -> String {
            let secs = date.timeIntervalSince1970
            guard secs.isFinite, abs(secs) < 1e12 else {
                lock.lock()
                defer { lock.unlock() }
                return withFractional.string(from: date)
            }
            let totalMillis = Int64((secs * 1000.0).rounded())
            let wholeSeconds = totalMillis >= 0 ? totalMillis / 1000 : (totalMillis - 999) / 1000
            let millis = Int(totalMillis - wholeSeconds * 1000)
            let wholeDate = Date(timeIntervalSince1970: TimeInterval(wholeSeconds))
            lock.lock()
            let base = standard.string(from: wholeDate)
            lock.unlock()
            guard base.hasSuffix("Z") else { return base }
            let ms = String(1000 + millis).dropFirst()
            return "\(base.dropLast()).\(ms)Z"
        }
    }

    /// Returns true for Cocoa/POSIX file-not-found (`ENOENT`) errors, including wrapped underlying errors.
    public static func isNotFoundError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let enoent = Int(POSIXError.ENOENT.rawValue)
        return (nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError))
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == enoent)
            || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == enoent)
    }

    /// Canonical NFC-lowercased relative path key for APFS case-insensitive & Unicode-safe collision checks.
    public static func canonicalPath(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
    }

    /// Escapes a value for inclusion inside single-quoted Google Drive API `q` literals.
    /// Backslashes must be escaped before single quotes.
    public static func escapeQueryLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    /// Returns the maximum UTF-8 byte count across NFC and NFD forms (for APFS `NAME_MAX` checks).
    public static func maxUTF8ByteCount(_ value: String) -> Int {
        max(value.utf8.count, value.decomposedStringWithCanonicalMapping.utf8.count)
    }

    /// Rejects Google Drive file/folder names that could cause path traversal, control-char injection, or phantom subfolders.
    public static func isSafeDriveEntryName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        if name.contains("/") || name.contains("\0") { return false }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || (0x80...0x9F).contains($0.value) }) { return false }
        return maxUTF8ByteCount(name) <= 255
    }

    /// Joins `relativePath` onto `root`, rejects any existing symbolic link or non-directory in parent segments
    /// (including symlinks pointing elsewhere inside `root`), and does not follow a symlink on
    /// the final path component so callers can explicitly reject symlink targets.
    public static func resolveSafeChildURL(root: URL, relativePath: String) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty, segments.allSatisfy(isSafeDriveEntryName) else { return nil }

        let fm = FileManager.default
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"

        var parentURL = rootResolved
        for segment in segments.dropLast() {
            parentURL = parentURL.appendingPathComponent(segment).standardizedFileURL
            guard parentURL.path.hasPrefix(rootPrefix) else { return nil }
            do {
                let attrs = try fm.attributesOfItem(atPath: parentURL.path)
                guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                    return nil
                }
            } catch {
                if !isNotFoundError(error) {
                    return nil
                }
            }
        }

        let candidate = parentURL.appendingPathComponent(segments[segments.count - 1]).standardizedFileURL
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }

    /// Percent-encodes a single URL path segment strictly (ASCII RFC 3986 unreserved characters only).
    public static func encodePathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
    }

    /// Encodes key-value pairs strictly per `application/x-www-form-urlencoded` (including `+`, `&`, `=`).
    public static func encodeFormURLEncoded(_ params: [String: String]) -> String {
        params
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
    }

    /// Parses an HTTP/1.0 or HTTP/1.1 GET request line from the local OAuth loopback server into path + query items.
    public static func parseHTTPRequestLine(_ line: String) -> (path: String, queryItems: [URLQueryItem])? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0] == "GET",
              (parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0") else { return nil }
        var rawTarget = String(parts[1])
        guard rawTarget.hasPrefix("/") else { return nil }
        if let qIdx = rawTarget.firstIndex(of: "?") {
            let pathPart = rawTarget[..<qIdx]
            let queryPart = rawTarget[rawTarget.index(after: qIdx)...].replacingOccurrences(of: "+", with: "%20")
            rawTarget = "\(pathPart)?\(queryPart)"
        }
        guard let comps = URLComponents(string: "http://127.0.0.1\(rawTarget)") else {
            return nil
        }
        return (comps.path, comps.queryItems ?? [])
    }

    /// Escapes untrusted text before placing it inside HTML.
    public static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    /// Strict RFC 3339 parser (supports fractional and whole seconds); returns nil instead of `Date()`.
    public static func parseRFC3339(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        return rfc3339Parser.parse(raw)
    }

    /// Formats a `Date` as RFC 3339 with fractional seconds (UTC).
    public static func formatRFC3339(_ date: Date) -> String {
        rfc3339Parser.format(date)
    }

    /// Maps common file extensions to MIME types for cleaner Drive previews/icons.
    public static func mimeType(forFilename name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return "application/pdf"
        case "txt", "log": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "xml": return "application/xml"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js", "mjs": return "text/javascript"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "heic": return "image/heic"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "zip": return "application/zip"
        case "gz", "tgz": return "application/gzip"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        default: return "application/octet-stream"
        }
    }

    private static func iCloudDocsRemainder(for path: String) -> [String]? {
        let components = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.pathComponents
        guard let idx = components.firstIndex(of: "com~apple~CloudDocs") else { return nil }
        return components[(idx + 1)...].filter { !$0.isEmpty && $0 != "/" }
    }

    /// Formats a local iCloud Drive path into a readable label while keeping nested folder names.
    public static func friendlyICloudDisplayName(for path: String) -> String {
        guard !path.isEmpty else { return "Not chosen yet" }
        if let remainder = iCloudDocsRemainder(for: path) {
            return remainder.isEmpty ? "iCloud Drive" : "iCloud Drive / \(remainder.joined(separator: "/"))"
        }
        return URL(fileURLWithPath: path).standardizedFileURL.lastPathComponent
    }

    /// Returns true only when `path` points to the root `com~apple~CloudDocs` directory itself
    /// (avoiding false positives on unrelated local folders named "iCloud Drive").
    public static func isEntireICloudDrive(path: String) -> Bool {
        guard !path.isEmpty, let remainder = iCloudDocsRemainder(for: path) else { return false }
        return remainder.isEmpty
    }

    /// Parses the last uploaded byte index from a Google Drive resumable-upload `Range` header
    /// (for example, `"bytes=0-1048575"` returns `1048575`). Returns `nil` for missing or malformed headers.
    public static func parseUploadedRangeEnd(_ rangeHeader: String?) -> Int64? {
        guard let raw = rangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.lowercased().hasPrefix("bytes=0-") else {
            return nil
        }
        let endStr = raw.dropFirst("bytes=0-".count)
        guard !endStr.isEmpty,
              endStr.allSatisfy({ $0.isASCII && $0.isNumber }),
              let endByte = Int64(endStr),
              endByte >= 0 else {
            return nil
        }
        return endByte
    }
}
