import Foundation
import CryptoKit
import Darwin
import OrbitCore

struct RemoteDriveFolder: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

struct RemoteDriveFile: Equatable, Sendable {
    let id: String
    let name: String
    let relativePath: String
    let parentID: String
    let mimeType: String
    let modifiedTime: Date
    let size: Int64
    let md5Checksum: String?
}

enum GoogleDriveAPIError: LocalizedError, Sendable {
    case httpError(Int, String)
    case invalidResponse
    case incompleteListing
    case unsafePath(String)
    case duplicateName(String)
    case localFileChanged
    case localReadFailed(String)
    case remoteFileChanged(String)
    case ambiguousUploadFailure(String)
    case rootFolderUnavailable

    var errorDescription: String? {
        switch self {
        case .httpError(let code, let message):
            return "Google Drive API error (\(code)): \(message)"
        case .invalidResponse:
            return "Received an unexpected response from Google Drive."
        case .incompleteListing:
            return "Google Drive returned an incomplete folder listing. Try syncing again."
        case .unsafePath(let name):
            return "A Drive item has an unsafe name: \(name)"
        case .duplicateName(let name):
            return "Drive has conflicting item names: \(name). Rename them before syncing."
        case .localFileChanged:
            return "A local file changed during sync; it was left in place."
        case .localReadFailed(let name):
            return "Could not verify the downloaded copy of '\(name)'; the existing file was left in place."
        case .remoteFileChanged(let name):
            return "'\(name)' changed on Google Drive during sync; it will retry next pass."
        case .ambiguousUploadFailure(let name):
            return "'\(name)' could not be verified after upload started; it may already have updated on Google Drive. Any conflict copy was kept."
        case .rootFolderUnavailable:
            return "The selected Google Drive folder was deleted, moved to Trash, or is no longer a folder. Choose a folder again."
        }
    }
}

/// Wraps an upload failure with whether any file-content PUT request was attempted.
struct DriveUploadError: LocalizedError, Sendable {
    let underlying: any Error
    let didAttemptBody: Bool

    var errorDescription: String? {
        underlying.localizedDescription
    }
}

/// Zero-dependency Google Drive REST API v3 client using streaming URLSession transfers,
/// query escaping, duplicate detection, 401 token refresh, retry/backoff, resumable HTTP 308 uploads, and safe path validation.
enum GoogleDriveClient {
    static let folderMimeType = "application/vnd.google-apps.folder"
    typealias TokenProvider = @Sendable () -> String
    typealias TokenRefresher = @Sendable (_ failedToken: String?) async throws -> String

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 600
        return URLSession(configuration: cfg)
    }()

    private static let transferSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg)
    }()

    // MARK: - Folder Browsing

    static func listFolders(
        parentID: String = "root",
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> [RemoteDriveFolder] {
        var folders: [RemoteDriveFolder] = []
        var pageToken: String?
        var seenPageTokens = Set<String>()
        let currentToken: TokenProvider = tokenProvider ?? { accessToken }
        let safeParent = DriveHelpers.escapeQueryLiteral(parentID)

        repeat {
            try Task.checkCancellation()
            guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            var items = [
                URLQueryItem(name: "q", value: "'\(safeParent)' in parents and mimeType = '\(folderMimeType)' and trashed = false"),
                URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name)"),
                URLQueryItem(name: "pageSize", value: "200")
            ]
            if let pageToken {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comps.queryItems = items
            guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }

            let (data, _) = try await authorizedRequest(url: url, accessToken: currentToken(), tokenRefresher: tokenRefresher)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [[String: Any]] else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if (json["incompleteSearch"] as? Bool) == true {
                throw GoogleDriveAPIError.incompleteListing
            }
            for f in files {
                if let id = f["id"] as? String,
                   !id.isEmpty,
                   let name = f["name"] as? String,
                   DriveHelpers.isSafeDriveEntryName(name) {
                    folders.append(RemoteDriveFolder(id: id, name: name))
                }
            }
            if let next = json["nextPageToken"] as? String, !next.isEmpty {
                guard seenPageTokens.insert(next).inserted else {
                    throw GoogleDriveAPIError.invalidResponse
                }
                pageToken = next
            } else {
                pageToken = nil
            }
        } while pageToken != nil

        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Recursive Tree Listing

    private static func resolveRootFolderID(
        rootFolderID: String,
        tokenProvider: TokenProvider,
        tokenRefresher: TokenRefresher?
    ) async throws -> String {
        let encodedID = DriveHelpers.encodePathSegment(rootFolderID)
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)?fields=id,trashed,mimeType") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        do {
            let (data, _) = try await authorizedRequest(url: url, accessToken: tokenProvider(), tokenRefresher: tokenRefresher)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let resolvedID = json["id"] as? String, !resolvedID.isEmpty else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if (json["trashed"] as? Bool) == true || (json["mimeType"] as? String) != folderMimeType {
                throw GoogleDriveAPIError.rootFolderUnavailable
            }
            return resolvedID
        } catch GoogleDriveAPIError.httpError(404, _) {
            throw GoogleDriveAPIError.rootFolderUnavailable
        }
    }

    static func listTree(
        rootFolderID: String,
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil,
        shouldExclude: (String) -> Bool
    ) async throws -> (files: [String: RemoteDriveFile], folderIDs: [String: String], nativePaths: Set<String>) {
        var filesMap: [String: RemoteDriveFile] = [:]
        var seenRegularPaths = Set<String>()
        var nativeCanonicalPaths = Set<String>()
        var nativePaths = Set<String>()
        let currentToken: TokenProvider = tokenProvider ?? { accessToken }

        let resolvedRootID = try await resolveRootFolderID(rootFolderID: rootFolderID, tokenProvider: currentToken, tokenRefresher: tokenRefresher)
        var folderIDs: [String: String] = ["": resolvedRootID]
        var visitedFolderIDs: Set<String> = [resolvedRootID]

        var queue: [(id: String, prefix: String)] = [(resolvedRootID, "")]
        var cursor = 0

        while cursor < queue.count {
            try Task.checkCancellation()
            let current = queue[cursor]
            cursor += 1
            let safeParent = DriveHelpers.escapeQueryLiteral(current.id)
            var pageToken: String?
            var seenPageTokens = Set<String>()

            repeat {
                try Task.checkCancellation()
                guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files") else {
                    throw GoogleDriveAPIError.invalidResponse
                }
                var items = [
                    URLQueryItem(name: "q", value: "'\(safeParent)' in parents and trashed = false"),
                    URLQueryItem(name: "fields", value: "nextPageToken,incompleteSearch,files(id,name,mimeType,modifiedTime,size,md5Checksum)"),
                    URLQueryItem(name: "pageSize", value: "1000")
                ]
                if let pageToken {
                    items.append(URLQueryItem(name: "pageToken", value: pageToken))
                }
                comps.queryItems = items
                guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }

                let (data, _) = try await authorizedRequest(url: url, accessToken: currentToken(), tokenRefresher: tokenRefresher)
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let entries = json["files"] as? [[String: Any]] else {
                    throw GoogleDriveAPIError.invalidResponse
                }
                if (json["incompleteSearch"] as? Bool) == true {
                    throw GoogleDriveAPIError.incompleteListing
                }

                for entry in entries {
                    guard let id = entry["id"] as? String,
                          !id.isEmpty,
                          let name = entry["name"] as? String,
                          let mimeType = entry["mimeType"] as? String else {
                        throw GoogleDriveAPIError.invalidResponse
                    }
                    // Filter excluded, native Google Docs/shortcuts, and sizeless items before validating local filename safety
                    // so Drive-only items (e.g. a Google Doc titled "2025/2026 Budget") never abort syncing ordinary files.
                    if shouldExclude(name) { continue }
                    let relativePath = current.prefix.isEmpty ? name : "\(current.prefix)/\(name)"
                    let canonicalPath = DriveHelpers.canonicalPath(relativePath)

                    if mimeType.hasPrefix("application/vnd.google-apps.") && mimeType != folderMimeType {
                        if DriveHelpers.isSafeDriveEntryName(name) {
                            if seenRegularPaths.contains(canonicalPath) {
                                throw GoogleDriveAPIError.duplicateName(relativePath)
                            }
                            nativeCanonicalPaths.insert(canonicalPath)
                            nativePaths.insert(relativePath)
                        }
                        continue
                    }

                    if mimeType != folderMimeType && (entry["size"] as? String) == nil {
                        if DriveHelpers.isSafeDriveEntryName(name) {
                            if seenRegularPaths.contains(canonicalPath) {
                                throw GoogleDriveAPIError.duplicateName(relativePath)
                            }
                            nativeCanonicalPaths.insert(canonicalPath)
                            nativePaths.insert(relativePath)
                        }
                        continue
                    }

                    guard DriveHelpers.isSafeDriveEntryName(name) else {
                        throw GoogleDriveAPIError.unsafePath(name)
                    }

                    guard !nativeCanonicalPaths.contains(canonicalPath),
                          seenRegularPaths.insert(canonicalPath).inserted else {
                        throw GoogleDriveAPIError.duplicateName(relativePath)
                    }

                    if mimeType == folderMimeType {
                        if visitedFolderIDs.insert(id).inserted {
                            folderIDs[relativePath] = id
                            queue.append((id, relativePath))
                        } else {
                            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Skipped multi-parented Drive folder \(relativePath) (already seen at another path)")
                        }
                        continue
                    }
                    guard let sizeString = entry["size"] as? String,
                          let modStr = entry["modifiedTime"] as? String,
                          let modifiedTime = DriveHelpers.parseRFC3339(modStr),
                          let size = Int64(sizeString), size >= 0 else {
                        throw GoogleDriveAPIError.invalidResponse
                    }
                    filesMap[relativePath] = RemoteDriveFile(
                        id: id, name: name, relativePath: relativePath, parentID: current.id,
                        mimeType: mimeType, modifiedTime: modifiedTime, size: size,
                        md5Checksum: entry["md5Checksum"] as? String
                    )
                }

                if let next = json["nextPageToken"] as? String, !next.isEmpty {
                    guard seenPageTokens.insert(next).inserted else {
                        throw GoogleDriveAPIError.invalidResponse
                    }
                    pageToken = next
                } else {
                    pageToken = nil
                }
            } while pageToken != nil
        }

        return (filesMap, folderIDs, nativePaths)
    }

    // MARK: - Changes API (Paginated)

    static func getStartPageToken(
        accessToken: String,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> String {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/changes/startPageToken") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken, tokenRefresher: tokenRefresher)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["startPageToken"] as? String,
              !token.isEmpty else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return token
    }

    static func checkForChanges(
        since startToken: String,
        accessToken: String,
        watchedFolderIDs: Set<String>? = nil,
        trackedFileIDs: Set<String>? = nil,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (hasChanges: Bool, newPageToken: String) {
        var pageToken: String? = startToken
        var seenPageTokens: Set<String> = [startToken]
        var finalToken = startToken
        var foundChanges = false
        let currentTokenProvider: TokenProvider = tokenProvider ?? { accessToken }
        let useScopeFilter = (watchedFolderIDs?.isEmpty == false) && !(watchedFolderIDs?.contains("root") ?? false)

        while let currentToken = pageToken {
            try Task.checkCancellation()
            guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/changes") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            comps.queryItems = [
                URLQueryItem(name: "pageToken", value: currentToken),
                URLQueryItem(name: "restrictToMyDrive", value: "true"),
                URLQueryItem(name: "fields", value: "nextPageToken,newStartPageToken,changes(fileId,removed,file(parents))"),
                URLQueryItem(name: "pageSize", value: "1000")
            ]
            guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }
            let (data, _) = try await authorizedRequest(url: url, accessToken: currentTokenProvider(), tokenRefresher: tokenRefresher)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let changes = json["changes"] as? [[String: Any]] else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if !useScopeFilter {
                if !changes.isEmpty {
                    foundChanges = true
                    break
                }
            } else if let watchedFolders = watchedFolderIDs {
                for change in changes {
                    let fileID = change["fileId"] as? String
                    let isRemoved = (change["removed"] as? Bool) == true
                    if let fileID, watchedFolders.contains(fileID) || (trackedFileIDs?.contains(fileID) == true) {
                        foundChanges = true
                        break
                    }
                    if isRemoved {
                        // Ignore deletions outside our tracked folders/files when tracked IDs are known.
                        if trackedFileIDs == nil {
                            foundChanges = true
                            break
                        }
                        continue
                    }
                    if let file = change["file"] as? [String: Any],
                       let parents = file["parents"] as? [String] {
                        if parents.contains(where: { watchedFolders.contains($0) }) {
                            foundChanges = true
                            break
                        }
                    } else {
                        // Conservative fallback when Drive omits file/parents metadata.
                        foundChanges = true
                        break
                    }
                }
                if foundChanges {
                    break
                }
            }
            if let next = json["nextPageToken"] as? String, !next.isEmpty {
                guard seenPageTokens.insert(next).inserted else {
                    throw GoogleDriveAPIError.invalidResponse
                }
                pageToken = next
            } else {
                if let newToken = json["newStartPageToken"] as? String, !newToken.isEmpty {
                    finalToken = newToken
                } else {
                    finalToken = currentToken
                }
                pageToken = nil
            }
        }
        return (foundChanges, finalToken)
    }

    // MARK: - Streaming File Operations

    private static func verifyNoSymlinkAncestors(of destination: URL, within rootURL: URL) throws {
        let rootPath = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let destParentPath = destination.deletingLastPathComponent().standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        if destParentPath == rootPath {
            var rootSt = stat()
            if lstat(rootPath, &rootSt) == 0, (rootSt.st_mode & S_IFMT) == S_IFLNK {
                throw GoogleDriveAPIError.unsafePath(destination.lastPathComponent)
            }
            return
        }
        guard destParentPath.hasPrefix(rootPrefix) else {
            throw GoogleDriveAPIError.unsafePath(destination.lastPathComponent)
        }
        var current = rootPath
        let relative = String(destParentPath.dropFirst(rootPrefix.count))
        for segment in relative.split(separator: "/") {
            current = current.hasSuffix("/") ? "\(current)\(segment)" : "\(current)/\(segment)"
            var st = stat()
            let rc = lstat(current, &st)
            if rc == 0 {
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK || mode != S_IFDIR {
                    throw GoogleDriveAPIError.unsafePath(destination.lastPathComponent)
                }
            } else if errno == ENOENT {
                break
            } else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
    }

    @discardableResult
    static func downloadFile(
        id: String,
        to destination: URL,
        rootURL: URL? = nil,
        modifiedTime: Date,
        accessToken: String,
        tokenRefresher: TokenRefresher? = nil,
        expectedLocal: SyncFileSnapshot? = nil,
        expectedSize: Int64? = nil,
        expectedMD5: String? = nil
    ) async throws -> Date {
        let encodedID = DriveHelpers.encodePathSegment(id)
        guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        comps.queryItems = [URLQueryItem(name: "alt", value: "media")]
        guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let fm = FileManager.default
        if let rootURL {
            try verifyNoSymlinkAncestors(of: destination, within: rootURL)
        }
        // Refuse to replace a symlink or directory at destination before downloading (using uncached lstat via attributesOfItem).
        if let attrs = try? fm.attributesOfItem(atPath: destination.path),
           let type = attrs[.type] as? FileAttributeType,
           type == .typeSymbolicLink || type == .typeDirectory {
            throw GoogleDriveAPIError.unsafePath(destination.lastPathComponent)
        }

        let (tempDownloadedURL, http) = try await downloadWithRetry(request, tokenRefresher: tokenRefresher)
        let dir = destination.deletingLastPathComponent()
        let staged = dir.appendingPathComponent(".\(UUID().uuidString).orbit-tmp")
        defer {
            try? fm.removeItem(at: tempDownloadedURL)
            try? fm.removeItem(at: staged)
        }

        // Re-check ancestors and destination right before staging in case they changed while downloading.
        if let rootURL {
            try verifyNoSymlinkAncestors(of: destination, within: rootURL)
        }
        if let attrs = try? fm.attributesOfItem(atPath: destination.path),
           let type = attrs[.type] as? FileAttributeType,
           type == .typeSymbolicLink || type == .typeDirectory {
            throw GoogleDriveAPIError.unsafePath(destination.lastPathComponent)
        }

        if let expectedSize, expectedSize >= 0 {
            let actualSize = Int64((try? fm.attributesOfItem(atPath: tempDownloadedURL.path)[.size] as? NSNumber)?.int64Value ?? -1)
            guard actualSize == expectedSize else {
                throw GoogleDriveAPIError.httpError(http.statusCode, "Downloaded size (\(actualSize)) did not match expected size (\(expectedSize)).")
            }
        }
        if let expectedMD5, !expectedMD5.isEmpty {
            let actualMD5 = computeMD5(of: tempDownloadedURL)
            try Task.checkCancellation()
            guard let actualMD5 else {
                throw GoogleDriveAPIError.localReadFailed(destination.lastPathComponent)
            }
            guard actualMD5.lowercased() == expectedMD5.lowercased() else {
                throw GoogleDriveAPIError.remoteFileChanged(destination.lastPathComponent)
            }
        }

        try Task.checkCancellation()
        guard try SyncFileSnapshot.capture(destination) == expectedLocal else {
            throw GoogleDriveAPIError.localFileChanged
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let rootURL {
            try verifyNoSymlinkAncestors(of: destination, within: rootURL)
        }
        try fm.moveItem(at: tempDownloadedURL, to: staged)
        var actualModified = modifiedTime
        do {
            try fm.setAttributes([.modificationDate: modifiedTime], ofItemAtPath: staged.path)
        } catch {
            if let attrDate = (try? fm.attributesOfItem(atPath: staged.path))?[.modificationDate] as? Date {
                actualModified = attrDate
            } else {
                actualModified = Date()
            }
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not set modification time on \(destination.lastPathComponent): \(error.localizedDescription)")
        }

        if expectedLocal != nil,
           let existingMode = (try? fm.attributesOfItem(atPath: destination.path))?[.posixPermissions] as? NSNumber {
            let mode = existingMode.intValue & 0o777
            try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: staged.path)
        }

        try Task.checkCancellation()
        if let rootURL {
            try verifyNoSymlinkAncestors(of: destination, within: rootURL)
        }
        guard try SyncFileSnapshot.capture(destination) == expectedLocal else {
            throw GoogleDriveAPIError.localFileChanged
        }
        if expectedLocal != nil {
            _ = try fm.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
        return actualModified
    }

    static func ensureFolderPath(
        _ relativeDir: String,
        rootFolderID: String,
        canonicalFolderCache: inout [String: String],
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> String {
        if relativeDir.isEmpty { return rootFolderID }
        let fullKey = DriveHelpers.canonicalPath(relativeDir)
        if let existing = canonicalFolderCache[fullKey] { return existing }

        let currentToken: TokenProvider = tokenProvider ?? { accessToken }
        let parts = relativeDir.split(separator: "/").map(String.init)
        var currentPath = ""
        var parentID = rootFolderID

        for part in parts {
            guard DriveHelpers.isSafeDriveEntryName(part) else {
                throw GoogleDriveAPIError.unsafePath(part)
            }
            currentPath = currentPath.isEmpty ? part : "\(currentPath)/\(part)"
            let partKey = DriveHelpers.canonicalPath(currentPath)
            if let existing = canonicalFolderCache[partKey] {
                parentID = existing
                continue
            }
            let createdID = try await createFolder(name: part, parentID: parentID, accessToken: currentToken(), tokenRefresher: tokenRefresher)
            canonicalFolderCache[partKey] = createdID
            parentID = createdID
        }
        return parentID
    }

    static func createFolder(
        name: String,
        parentID: String,
        accessToken: String,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> String {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files?fields=id") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        let metadata: [String: Any] = [
            "name": name,
            "mimeType": folderMimeType,
            "parents": [parentID]
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: metadata)

        // Do not retry non-idempotent folder creation on 5xx to avoid duplicates (401 refresh is safe because auth rejected before creation).
        let (data, _) = try await performWithRetry(request, maxAttempts: 1, tokenRefresher: tokenRefresher)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String,
              !id.isEmpty else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return id
    }

    private static func verifyRemoteUnchanged(
        fileID: String,
        name: String,
        expectedParentID: String,
        expectedModified: Date,
        expectedSize: Int64? = nil,
        expectedMD5: String? = nil,
        accessToken: String,
        tokenRefresher: TokenRefresher?
    ) async throws {
        let encodedID = DriveHelpers.encodePathSegment(fileID)
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)?fields=trashed,modifiedTime,name,parents,size,md5Checksum") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        let data: Data
        do {
            (data, _) = try await authorizedRequest(url: url, accessToken: accessToken, tokenRefresher: tokenRefresher)
        } catch GoogleDriveAPIError.httpError(404, _) {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleDriveAPIError.invalidResponse
        }
        if (json["trashed"] as? Bool) == true {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
        if let remoteName = json["name"] as? String, remoteName != name {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
        guard let parents = json["parents"] as? [String],
              parents.contains(expectedParentID) else {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
        if let expectedSize {
            guard let sizeStr = json["size"] as? String,
                  let remoteSize = Int64(sizeStr),
                  remoteSize == expectedSize else {
                throw GoogleDriveAPIError.remoteFileChanged(name)
            }
        }
        if let expectedMD5, !expectedMD5.isEmpty {
            guard let remoteMD5 = json["md5Checksum"] as? String, !remoteMD5.isEmpty,
                  remoteMD5.caseInsensitiveCompare(expectedMD5) == .orderedSame else {
                throw GoogleDriveAPIError.remoteFileChanged(name)
            }
        }
        guard let modStr = json["modifiedTime"] as? String,
              let remoteModified = DriveHelpers.parseRFC3339(modStr),
              abs(remoteModified.timeIntervalSince(expectedModified)) < 2.0 else {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
    }

    private enum UploadProgressResult {
        case completed((id: String?, modifiedTime: Date?, md5Checksum: String?, size: Int64?))
        case resumeAt(Int64)
        case expired
        case retry(Double)
    }

    private static func parseUploadedFileResponse(_ data: Data) -> (id: String?, modifiedTime: Date?, md5Checksum: String?, size: Int64?) {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let remoteID = json["id"] as? String
            let modDate = (json["modifiedTime"] as? String).flatMap(DriveHelpers.parseRFC3339)
            let md5 = json["md5Checksum"] as? String
            let size = (json["size"] as? String).flatMap(Int64.init)
            return (remoteID, modDate, md5, size)
        }
        return (nil, nil, nil, nil)
    }

    private static func requireUploadedFileResponse(_ data: Data) throws -> (id: String?, modifiedTime: Date?, md5Checksum: String?, size: Int64?) {
        let parsed = parseUploadedFileResponse(data)
        guard let id = parsed.id, !id.isEmpty else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return parsed
    }

    private static func startResumableSession(
        initURL: URL,
        method: String,
        metadata: [String: Any],
        mimeType: String,
        totalSize: Int64,
        tokenProvider: TokenProvider,
        tokenRefresher: TokenRefresher?
    ) async throws -> URL {
        var initRequest = URLRequest(url: initURL)
        initRequest.httpMethod = method
        initRequest.setValue("Bearer \(tokenProvider())", forHTTPHeaderField: "Authorization")
        initRequest.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initRequest.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        initRequest.setValue(String(totalSize), forHTTPHeaderField: "X-Upload-Content-Length")
        initRequest.httpBody = try JSONSerialization.data(withJSONObject: metadata)

        let (_, initResponse) = try await performWithRetry(initRequest, tokenRefresher: tokenRefresher)
        guard let sessionURLString = initResponse.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: sessionURLString),
              sessionURL.scheme?.lowercased() == "https",
              sessionURL.user == nil,
              sessionURL.password == nil,
              (sessionURL.port == nil || sessionURL.port == 443),
              let host = sessionURL.host?.lowercased(),
              host == "googleapis.com" || host.hasSuffix(".googleapis.com") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return sessionURL
    }

    private static func queryUploadProgress(
        sessionURL: URL,
        totalSize: Int64,
        attempt: Int,
        accessToken: String? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (result: UploadProgressResult, refreshedToken: String?) {
        var statusRequest = URLRequest(url: sessionURL)
        statusRequest.httpMethod = "PUT"
        statusRequest.setValue("0", forHTTPHeaderField: "Content-Length")
        statusRequest.setValue("bytes */\(totalSize)", forHTTPHeaderField: "Content-Range")
        if let accessToken, !accessToken.isEmpty {
            statusRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        var refreshedToken = false
        var latestToken: String?
        while true {
            try Task.checkCancellation()
            let (data, response) = try await transferSession.upload(for: statusRequest, from: Data())
            guard let http = response as? HTTPURLResponse else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if http.statusCode == 401, !refreshedToken, let tokenRefresher {
                refreshedToken = true
                let fresh = try await tokenRefresher(bearerToken(from: statusRequest))
                latestToken = fresh
                statusRequest.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
                continue
            }
            if (200...299).contains(http.statusCode) {
                return (.completed(try requireUploadedFileResponse(data)), latestToken)
            }
            if http.statusCode == 308 {
                guard let rangeHeader = http.value(forHTTPHeaderField: "Range") else {
                    return (.resumeAt(0), latestToken)
                }
                guard let endByte = DriveHelpers.parseUploadedRangeEnd(rangeHeader),
                      endByte < totalSize else {
                    throw GoogleDriveAPIError.invalidResponse
                }
                return (.resumeAt(endByte + 1), latestToken)
            }
            if http.statusCode == 404 || http.statusCode == 410 {
                return (.expired, latestToken)
            }
            if isRetryable(statusCode: http.statusCode, data: data) {
                return (.retry(retryDelaySeconds(attempt: attempt, response: http)), latestToken)
            }
            let msg = parseErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }
    }

    /// Uses Google Drive's resumable upload protocol with bounded 16 MiB chunks for large files,
    /// HTTP 308 byte-range recovery, transient error retries, and session restart on 404/410.
    @discardableResult
    static func uploadFile(
        localURL: URL,
        name: String,
        parentID: String,
        existingFileID: String?,
        expectedRemoteName: String? = nil,
        expectedRemoteModified: Date? = nil,
        expectedRemoteSize: Int64? = nil,
        expectedRemoteMD5: String? = nil,
        modifiedTime: Date,
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (id: String?, modifiedTime: Date?, md5Checksum: String?, size: Int64?) {
        let currentToken: TokenProvider = tokenProvider ?? { accessToken }
        let targetRemoteName = existingFileID != nil ? (expectedRemoteName ?? name) : name
        if let existingFileID, let expectedRemoteModified {
            do {
                try await verifyRemoteUnchanged(
                    fileID: existingFileID,
                    name: targetRemoteName,
                    expectedParentID: parentID,
                    expectedModified: expectedRemoteModified,
                    expectedSize: expectedRemoteSize,
                    expectedMD5: expectedRemoteMD5,
                    accessToken: currentToken(),
                    tokenRefresher: tokenRefresher
                )
            } catch {
                throw DriveUploadError(underlying: error, didAttemptBody: false)
            }
        }

        var metadata: [String: Any] = [
            "name": targetRemoteName,
            "modifiedTime": DriveHelpers.formatRFC3339(modifiedTime)
        ]

        let initURL: URL
        let method: String
        if let existingFileID {
            let encodedID = DriveHelpers.encodePathSegment(existingFileID)
            guard let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(encodedID)?uploadType=resumable&fields=id,modifiedTime,size,md5Checksum") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            initURL = url
            method = "PATCH"
        } else {
            metadata["parents"] = [parentID]
            guard let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,modifiedTime,size,md5Checksum") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            initURL = url
            method = "POST"
        }

        let mimeType = DriveHelpers.mimeType(forFilename: targetRemoteName)
        guard let totalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value,
              totalSize >= 0 else {
            throw GoogleDriveAPIError.localFileChanged
        }
        let chunkSize: Int64 = 16 * 1024 * 1024 // 16 MiB (64 × 256 KiB Drive granularity)
        let granularity: Int64 = 262_144
        let maxAttempts = 3
        let maxSessionRestarts = 1

        var sessionRestarts = 0
        var sessionURL: URL
        do {
            sessionURL = try await startResumableSession(
                initURL: initURL,
                method: method,
                metadata: metadata,
                mimeType: mimeType,
                totalSize: totalSize,
                tokenProvider: currentToken,
                tokenRefresher: tokenRefresher
            )
        } catch {
            throw DriveUploadError(underlying: error, didAttemptBody: false)
        }
        var offset: Int64 = 0
        var consecutiveFailures = 0
        var probeOnly = false
        var uploadBodyAttempted = false
        var putAccessToken: String?
        var refreshedPUTToken = false
        var chunkHandle: FileHandle?
        defer { try? chunkHandle?.close() }

        func restartSessionAfterExpiry() async throws -> URL {
            guard sessionRestarts < maxSessionRestarts else {
                throw DriveUploadError(
                    underlying: GoogleDriveAPIError.httpError(410, "Upload session expired."),
                    didAttemptBody: uploadBodyAttempted
                )
            }
            if let existingFileID, let expectedRemoteModified {
                do {
                    try await verifyRemoteUnchanged(
                        fileID: existingFileID,
                        name: targetRemoteName,
                        expectedParentID: parentID,
                        expectedModified: expectedRemoteModified,
                        expectedSize: expectedRemoteSize,
                        expectedMD5: expectedRemoteMD5,
                        accessToken: currentToken(),
                        tokenRefresher: tokenRefresher
                    )
                } catch GoogleDriveAPIError.remoteFileChanged(let changedName) where uploadBodyAttempted {
                    throw DriveUploadError(
                        underlying: GoogleDriveAPIError.ambiguousUploadFailure(changedName),
                        didAttemptBody: true
                    )
                } catch {
                    throw DriveUploadError(underlying: error, didAttemptBody: uploadBodyAttempted)
                }
            } else if uploadBodyAttempted {
                // Never start a second POST session for a new file after a PUT attempt; the first may have committed.
                throw DriveUploadError(
                    underlying: GoogleDriveAPIError.ambiguousUploadFailure(targetRemoteName),
                    didAttemptBody: true
                )
            }
            sessionRestarts += 1
            do {
                return try await startResumableSession(
                    initURL: initURL,
                    method: method,
                    metadata: metadata,
                    mimeType: mimeType,
                    totalSize: totalSize,
                    tokenProvider: currentToken,
                    tokenRefresher: tokenRefresher
                )
            } catch {
                throw DriveUploadError(underlying: error, didAttemptBody: uploadBodyAttempted)
            }
        }

        while true {
            try Task.checkCancellation()
            if probeOnly && totalSize > 0 {
                probeOnly = false
                do {
                    let progressResponse = try await queryUploadProgress(
                        sessionURL: sessionURL,
                        totalSize: totalSize,
                        attempt: max(1, consecutiveFailures + 1),
                        accessToken: putAccessToken,
                        tokenRefresher: tokenRefresher
                    )
                    if let fresh = progressResponse.refreshedToken {
                        putAccessToken = fresh
                        refreshedPUTToken = false
                    }
                    switch progressResponse.result {
                    case .completed(let parsed):
                        return parsed
                    case .resumeAt(let probed):
                        if probed >= totalSize {
                            consecutiveFailures += 1
                            guard consecutiveFailures < maxAttempts else {
                                throw GoogleDriveAPIError.httpError(308, "Upload did not finalize.")
                            }
                            let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                            try await Task.sleep(for: .seconds(delay))
                            probeOnly = true
                        } else {
                            if probed > offset {
                                consecutiveFailures = 0
                                refreshedPUTToken = false
                            }
                            offset = max(0, probed)
                        }
                    case .expired:
                        sessionURL = try await restartSessionAfterExpiry()
                        offset = 0
                        consecutiveFailures = 0
                        refreshedPUTToken = false
                    case .retry(let delay):
                        consecutiveFailures += 1
                        guard consecutiveFailures < maxAttempts else {
                            throw GoogleDriveAPIError.httpError(503, "Upload status check kept failing.")
                        }
                        try await Task.sleep(for: .seconds(delay))
                        probeOnly = true
                    }
                    continue
                } catch {
                    if isCancellationError(error) { throw error }
                    if isTransientNetworkError(error) && consecutiveFailures + 1 < maxAttempts {
                        consecutiveFailures += 1
                        let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                        try await Task.sleep(for: .seconds(delay))
                        probeOnly = true
                        continue
                    }
                    throw error
                }
            }

            let resultData: Data
            let resultHTTP: HTTPURLResponse
            do {
                if totalSize == 0 || (offset == 0 && totalSize <= chunkSize) {
                    var uploadRequest = URLRequest(url: sessionURL)
                    uploadRequest.httpMethod = "PUT"
                    uploadRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")
                    if let token = putAccessToken, !token.isEmpty {
                        uploadRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    }
                    uploadBodyAttempted = true
                    let (data, response) = try await transferSession.upload(for: uploadRequest, fromFile: localURL)
                    guard let http = response as? HTTPURLResponse else {
                        throw GoogleDriveAPIError.invalidResponse
                    }
                    resultData = data
                    resultHTTP = http
                } else {
                    let maxLen = min(chunkSize, totalSize - offset)
                    let alignedLen: Int64
                    if offset + maxLen < totalSize {
                        let floored = (maxLen / granularity) * granularity
                        alignedLen = floored > 0 ? floored : maxLen
                    } else {
                        alignedLen = maxLen
                    }
                    let len = Int(alignedLen)
                    let end = offset + alignedLen - 1
                    let chunk: Data
                    do {
                        if chunkHandle == nil {
                            chunkHandle = try FileHandle(forReadingFrom: localURL)
                        }
                        guard let handle = chunkHandle else {
                            throw GoogleDriveAPIError.localFileChanged
                        }
                        try handle.seek(toOffset: UInt64(offset))
                        guard let readData = try handle.read(upToCount: len), readData.count == len else {
                            throw GoogleDriveAPIError.localFileChanged
                        }
                        chunk = readData
                    } catch {
                        throw DriveUploadError(underlying: error, didAttemptBody: uploadBodyAttempted)
                    }
                    var chunkRequest = URLRequest(url: sessionURL)
                    chunkRequest.httpMethod = "PUT"
                    chunkRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")
                    chunkRequest.setValue("bytes \(offset)-\(end)/\(totalSize)", forHTTPHeaderField: "Content-Range")
                    if let token = putAccessToken, !token.isEmpty {
                        chunkRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    }
                    uploadBodyAttempted = true
                    let (data, response) = try await transferSession.upload(for: chunkRequest, from: chunk)
                    guard let http = response as? HTTPURLResponse else {
                        throw GoogleDriveAPIError.invalidResponse
                    }
                    resultData = data
                    resultHTTP = http
                }
            } catch {
                if isCancellationError(error) { throw error }
                if isTransientNetworkError(error) && consecutiveFailures + 1 < maxAttempts {
                    consecutiveFailures += 1
                    let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                    try await Task.sleep(for: .seconds(delay))
                    if totalSize > 0 {
                        probeOnly = true
                    }
                    continue
                }
                throw error
            }

            if (200...299).contains(resultHTTP.statusCode) {
                return try requireUploadedFileResponse(resultData)
            }
            if resultHTTP.statusCode == 401, !refreshedPUTToken, let tokenRefresher {
                refreshedPUTToken = true
                putAccessToken = try await tokenRefresher(putAccessToken)
                continue
            }
            if resultHTTP.statusCode == 308 {
                if totalSize > 0,
                   let endByte = DriveHelpers.parseUploadedRangeEnd(resultHTTP.value(forHTTPHeaderField: "Range")),
                   endByte < totalSize {
                    let nextOffset = endByte + 1
                    if nextOffset >= totalSize {
                        consecutiveFailures += 1
                        guard consecutiveFailures < maxAttempts else {
                            throw GoogleDriveAPIError.httpError(308, "Upload did not finalize.")
                        }
                        let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                        try await Task.sleep(for: .seconds(delay))
                        probeOnly = true
                        continue
                    }
                    if nextOffset > offset {
                        offset = nextOffset
                        consecutiveFailures = 0
                        refreshedPUTToken = false
                    } else {
                        consecutiveFailures += 1
                        guard consecutiveFailures < maxAttempts else {
                            throw GoogleDriveAPIError.httpError(308, "Upload did not make forward progress.")
                        }
                        let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                        try await Task.sleep(for: .seconds(delay))
                    }
                } else if totalSize > 0 && offset > 0 {
                    consecutiveFailures += 1
                    guard consecutiveFailures < maxAttempts else {
                        throw GoogleDriveAPIError.httpError(308, "Upload did not report progress.")
                    }
                    let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                    try await Task.sleep(for: .seconds(delay))
                    probeOnly = true
                } else {
                    consecutiveFailures += 1
                    guard consecutiveFailures < maxAttempts else {
                        throw GoogleDriveAPIError.httpError(308, "Upload did not make forward progress.")
                    }
                    let delay = min(30.0, Double(1 << (consecutiveFailures - 1)) + Double.random(in: 0...0.5))
                    try await Task.sleep(for: .seconds(delay))
                }
                continue
            }
            if (resultHTTP.statusCode == 404 || resultHTTP.statusCode == 410), sessionRestarts < maxSessionRestarts {
                sessionURL = try await restartSessionAfterExpiry()
                offset = 0
                consecutiveFailures = 0
                refreshedPUTToken = false
                continue
            }
            if isRetryable(statusCode: resultHTTP.statusCode, data: resultData) && consecutiveFailures + 1 < maxAttempts {
                consecutiveFailures += 1
                let delay = retryDelaySeconds(attempt: consecutiveFailures, response: resultHTTP)
                try await Task.sleep(for: .seconds(delay))
                if totalSize > 0 {
                    probeOnly = true
                }
                continue
            }
            if uploadBodyAttempted && existingFileID != nil && (resultHTTP.statusCode == 400 || resultHTTP.statusCode == 404) {
                throw GoogleDriveAPIError.ambiguousUploadFailure(targetRemoteName)
            }
            let msg = parseErrorMessage(from: resultData) ?? HTTPURLResponse.localizedString(forStatusCode: resultHTTP.statusCode)
            throw GoogleDriveAPIError.httpError(resultHTTP.statusCode, msg)
        }
    }

    static func computeMD5(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        var readFailed = false
        while true {
            if Task.isCancelled { return nil }
            let done: Bool = autoreleasepool {
                guard let chunk = try? handle.read(upToCount: 1_048_576) else {
                    readFailed = true
                    return true
                }
                if chunk.isEmpty { return true }
                hasher.update(data: chunk)
                return false
            }
            if readFailed || Task.isCancelled { return nil }
            if done { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - HTTP Helper with 401 Refresh & Backoff on 429 / 403 Rate Limit / 5xx / Transient URLErrors

    private static func authorizedRequest(
        url: URL,
        accessToken: String,
        tokenRefresher: TokenRefresher?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return try await performWithRetry(request, tokenRefresher: tokenRefresher)
    }

    private static func bearerToken(from request: URLRequest) -> String? {
        guard let value = request.value(forHTTPHeaderField: "Authorization"),
              value.hasPrefix("Bearer ") else { return nil }
        return String(value.dropFirst(7))
    }

    private static func downloadWithRetry(
        _ initialRequest: URLRequest,
        maxAttempts: Int = 3,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (URL, HTTPURLResponse) {
        var request = initialRequest
        var attempt = 0
        var refreshedToken = false
        while true {
            attempt += 1
            try Task.checkCancellation()
            let tempURL: URL
            let response: URLResponse
            do {
                (tempURL, response) = try await transferSession.download(for: request)
            } catch {
                if isCancellationError(error) { throw error }
                if isTransientNetworkError(error) && attempt < maxAttempts {
                    let delay = min(30, Double(1 << (attempt - 1)) + Double.random(in: 0...0.5))
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
                throw error
            }
            guard let http = response as? HTTPURLResponse else {
                try? FileManager.default.removeItem(at: tempURL)
                throw GoogleDriveAPIError.invalidResponse
            }
            if (200...299).contains(http.statusCode) {
                return (tempURL, http)
            }
            let errData = readPrefix(of: tempURL, maxBytes: 65_536)
            try? FileManager.default.removeItem(at: tempURL)
            if http.statusCode == 401, !refreshedToken, let tokenRefresher {
                refreshedToken = true
                let fresh = try await tokenRefresher(bearerToken(from: request))
                request.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
                attempt -= 1
                continue
            }
            if isRetryable(statusCode: http.statusCode, data: errData) && attempt < maxAttempts {
                let delay = retryDelaySeconds(attempt: attempt, response: http)
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            let msg = errData.flatMap(parseErrorMessage(from:)) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }
    }

    private static func performWithRetry(
        _ initialRequest: URLRequest,
        maxAttempts: Int = 3,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var request = initialRequest
        var attempt = 0
        var refreshedToken = false
        while true {
            attempt += 1
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if isCancellationError(error) { throw error }
                if isTransientNetworkError(error) && attempt < maxAttempts {
                    let delay = min(30, Double(1 << (attempt - 1)) + Double.random(in: 0...0.5))
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
                throw error
            }
            guard let http = response as? HTTPURLResponse else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if (200...299).contains(http.statusCode) {
                return (data, http)
            }
            if http.statusCode == 401, !refreshedToken, let tokenRefresher {
                refreshedToken = true
                let fresh = try await tokenRefresher(bearerToken(from: request))
                request.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
                attempt -= 1
                continue
            }
            if isRetryable(statusCode: http.statusCode, data: data) && attempt < maxAttempts {
                let delay = retryDelaySeconds(attempt: attempt, response: http)
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            let msg = parseErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }
    }

    static func isCancellationError(_ error: Error) -> Bool {
        if let uploadError = error as? DriveUploadError {
            return isCancellationError(uploadError.underlying)
        }
        if error is CancellationError || Task.isCancelled {
            return true
        }
        if let authError = error as? GoogleAuthError, case .cancelled = authError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        return false
    }

    private static func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    private static func isRetryable(statusCode: Int, data: Data?) -> Bool {
        if statusCode == 408 || statusCode == 429 || (500...504).contains(statusCode) {
            return true
        }
        if statusCode == 403, let data,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let errors = err["errors"] as? [[String: Any]] {
            return errors.contains { item in
                let reason = (item["reason"] as? String) ?? ""
                return reason == "rateLimitExceeded"
                    || reason == "userRateLimitExceeded"
                    || reason == "sharingRateLimitExceeded"
                    || reason == "backendError"
                    || reason == "internalError"
            }
        }
        return false
    }

    private static func retryDelaySeconds(attempt: Int, response: HTTPURLResponse) -> Double {
        if let retryAfter = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
           !retryAfter.isEmpty {
            if let seconds = Double(retryAfter), seconds > 0 {
                return min(30, seconds)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
                formatter.dateFormat = format
                if let date = formatter.date(from: retryAfter) {
                    let delta = date.timeIntervalSinceNow
                    if delta > 0 {
                        return min(30, delta)
                    }
                    break
                }
            }
        }
        let base = Double(1 << (attempt - 1))
        let jitter = Double.random(in: 0...0.5)
        return min(30, base + jitter)
    }

    private static func readPrefix(of url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }

    private static func parseErrorMessage(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = json["error"] as? [String: Any],
              let msg = err["message"] as? String else {
            return nil
        }
        return msg
    }
}
