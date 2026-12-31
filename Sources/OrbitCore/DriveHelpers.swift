import Foundation

public enum DriveHelpers {
    /// Escapes a value for inclusion inside single-quoted Google Drive API `q` literals.
    /// Backslashes must be escaped before single quotes.
    public static func escapeQueryLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    /// Rejects Google Drive file/folder names that could cause path traversal or phantom subfolders.
    public static func isSafeDriveEntryName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        if name.contains("/") || name.contains("\0") { return false }
        return true
    }

    /// Joins `relativePath` onto `root` and verifies parent resolution stays inside `root` without
    /// following a symlink on the final path component (so callers can reject symlink targets).
    public static func resolveSafeChildURL(root: URL, relativePath: String) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty, segments.allSatisfy(isSafeDriveEntryName) else { return nil }

        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootResolved.path.hasSuffix("/") ? rootResolved.path : rootResolved.path + "/"

        let parentSegments = segments.dropLast()
        let parentURL = parentSegments.reduce(rootResolved) { $0.appendingPathComponent($1) }
            .resolvingSymlinksInPath()
            .standardizedFileURL
        guard parentURL.path == rootResolved.path || parentURL.path.hasPrefix(rootPrefix) else {
            return nil
        }

        let candidate = parentURL.appendingPathComponent(segments[segments.count - 1]).standardizedFileURL
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }

    /// Percent-encodes a single URL path segment strictly (RFC 3986 unreserved characters only).
    public static func encodePathSegment(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Encodes key-value pairs strictly per `application/x-www-form-urlencoded` (including `+`, `&`, `=`).
    public static func encodeFormURLEncoded(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return params
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
    }

    /// Parses an HTTP/1.x GET request line from the local OAuth loopback server into path + query items.
    public static func parseHTTPRequestLine(_ line: String) -> (path: String, queryItems: [URLQueryItem])? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0] == "GET",
              parts[2].hasPrefix("HTTP/1.") else { return nil }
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
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: raw) { return date }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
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

    /// Formats a local iCloud Drive path into a readable label while keeping nested folder names.
    public static func friendlyICloudDisplayName(for path: String) -> String {
        guard !path.isEmpty else { return "Not chosen yet" }
        let components = URL(fileURLWithPath: path).pathComponents
        if let idx = components.firstIndex(of: "com~apple~CloudDocs") {
            let remainder = components[(idx + 1)...].filter { !$0.isEmpty && $0 != "/" }
            return remainder.isEmpty ? "iCloud Drive" : "iCloud Drive / \(remainder.joined(separator: "/"))"
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}
