import Foundation
import CryptoKit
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
    case remoteFileChanged(String)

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
        case .remoteFileChanged(let name):
            return "'\(name)' changed on Google Drive during sync; it will retry next pass."
        }
    }
}

/// Zero-dependency Google Drive REST API v3 client using streaming URLSession transfers,
/// query escaping, duplicate detection, 401 token refresh, retry/backoff, and safe path validation.
enum GoogleDriveClient {
    static let folderMimeType = "application/vnd.google-apps.folder"
    typealias TokenProvider = @Sendable () -> String
    typealias TokenRefresher = @Sendable () async throws -> String

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 600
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
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name)"),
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

    static func listTree(
        rootFolderID: String,
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil,
        shouldExclude: (String) -> Bool
    ) async throws -> (files: [String: RemoteDriveFile], folderIDs: [String: String], nativePaths: Set<String>) {
        var filesMap: [String: RemoteDriveFile] = [:]
        var folderIDs: [String: String] = ["": rootFolderID]
        var seenRegularPaths = Set<String>()
        var nativeCanonicalPaths = Set<String>()
        var nativePaths = Set<String>()
        var visitedFolderIDs: Set<String> = [rootFolderID]
        let currentToken: TokenProvider = tokenProvider ?? { accessToken }

        var queue: [(id: String, prefix: String)] = [(rootFolderID, "")]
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
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (hasChanges: Bool, newPageToken: String) {
        var pageToken: String? = startToken
        var seenPageTokens: Set<String> = [startToken]
        var finalToken = startToken
        var foundChanges = false
        let currentTokenProvider: TokenProvider = tokenProvider ?? { accessToken }

        while let currentToken = pageToken {
            try Task.checkCancellation()
            guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/changes") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            comps.queryItems = [
                URLQueryItem(name: "pageToken", value: currentToken),
                URLQueryItem(name: "restrictToMyDrive", value: "true"),
                URLQueryItem(name: "fields", value: "nextPageToken,newStartPageToken,changes(fileId)"),
                URLQueryItem(name: "pageSize", value: "100")
            ]
            guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }
            let (data, _) = try await authorizedRequest(url: url, accessToken: currentTokenProvider(), tokenRefresher: tokenRefresher)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GoogleDriveAPIError.invalidResponse
            }
            let changes = (json["changes"] as? [[String: Any]]) ?? []
            if !changes.isEmpty {
                foundChanges = true
                // Caller triggers a full sync and ignores newPageToken when hasChanges is true.
                break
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

    static func downloadFile(
        id: String,
        to destination: URL,
        modifiedTime: Date,
        accessToken: String,
        tokenRefresher: TokenRefresher? = nil,
        expectedLocal: SyncFileSnapshot? = nil,
        expectedSize: Int64? = nil,
        expectedMD5: String? = nil
    ) async throws {
        let encodedID = DriveHelpers.encodePathSegment(id)
        guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        comps.queryItems = [URLQueryItem(name: "alt", value: "media")]
        guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (tempDownloadedURL, http) = try await downloadWithRetry(request, tokenRefresher: tokenRefresher)
        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        let staged = dir.appendingPathComponent(".\(UUID().uuidString).orbit-tmp")
        defer {
            try? fm.removeItem(at: tempDownloadedURL)
            try? fm.removeItem(at: staged)
        }

        // Refuse to replace a symlink or directory at destination (using uncached lstat via attributesOfItem).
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
            guard let actualMD5, actualMD5.lowercased() == expectedMD5.lowercased() else {
                throw GoogleDriveAPIError.remoteFileChanged(destination.lastPathComponent)
            }
        }

        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.moveItem(at: tempDownloadedURL, to: staged)
        do {
            try fm.setAttributes([.modificationDate: modifiedTime], ofItemAtPath: staged.path)
        } catch {
            OrbitLogger.shared.log(.warning, category: "Cloud Sync", "Could not set modification time on \(destination.lastPathComponent): \(error.localizedDescription)")
        }

        try Task.checkCancellation()
        guard try SyncFileSnapshot.capture(destination) == expectedLocal else {
            throw GoogleDriveAPIError.localFileChanged
        }
        if expectedLocal != nil {
            _ = try fm.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
    }

    static func ensureFolderPath(
        _ relativeDir: String,
        rootFolderID: String,
        folderCache: inout [String: String],
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> String {
        if relativeDir.isEmpty { return rootFolderID }
        if let existing = folderCache[relativeDir] { return existing }

        let currentToken: TokenProvider = tokenProvider ?? { accessToken }
        let parts = relativeDir.split(separator: "/").map(String.init)
        var currentPath = ""
        var parentID = rootFolderID

        for part in parts {
            guard DriveHelpers.isSafeDriveEntryName(part) else {
                throw GoogleDriveAPIError.unsafePath(part)
            }
            currentPath = currentPath.isEmpty ? part : "\(currentPath)/\(part)"
            if let existing = folderCache[currentPath] {
                parentID = existing
                continue
            }
            let createdID = try await createFolder(name: part, parentID: parentID, accessToken: currentToken(), tokenRefresher: tokenRefresher)
            folderCache[currentPath] = createdID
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
        expectedModified: Date,
        accessToken: String,
        tokenRefresher: TokenRefresher?
    ) async throws {
        let encodedID = DriveHelpers.encodePathSegment(fileID)
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)?fields=trashed,modifiedTime") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken, tokenRefresher: tokenRefresher)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleDriveAPIError.invalidResponse
        }
        if (json["trashed"] as? Bool) == true {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
        guard let modStr = json["modifiedTime"] as? String,
              let remoteModified = DriveHelpers.parseRFC3339(modStr),
              abs(remoteModified.timeIntervalSince(expectedModified)) < 2.0 else {
            throw GoogleDriveAPIError.remoteFileChanged(name)
        }
    }

    /// Uses Google Drive's resumable upload protocol with `URLSession.upload(for:fromFile:)`
    /// so large files never load into RAM.
    @discardableResult
    static func uploadFile(
        localURL: URL,
        name: String,
        parentID: String,
        existingFileID: String?,
        expectedRemoteModified: Date? = nil,
        modifiedTime: Date,
        accessToken: String,
        tokenProvider: TokenProvider? = nil,
        tokenRefresher: TokenRefresher? = nil
    ) async throws -> (id: String?, modifiedTime: Date?, md5Checksum: String?, size: Int64?) {
        let currentToken: TokenProvider = tokenProvider ?? { accessToken }
        if let existingFileID, let expectedRemoteModified {
            try await verifyRemoteUnchanged(
                fileID: existingFileID,
                name: name,
                expectedModified: expectedRemoteModified,
                accessToken: currentToken(),
                tokenRefresher: tokenRefresher
            )
        }

        var metadata: [String: Any] = [
            "name": name,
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

        let mimeType = DriveHelpers.mimeType(forFilename: name)
        var initRequest = URLRequest(url: initURL)
        initRequest.httpMethod = method
        initRequest.setValue("Bearer \(currentToken())", forHTTPHeaderField: "Authorization")
        initRequest.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initRequest.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        if let size = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.int64Value, size >= 0 {
            initRequest.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        }
        initRequest.httpBody = try JSONSerialization.data(withJSONObject: metadata)

        let (_, initResponse) = try await performWithRetry(initRequest, tokenRefresher: tokenRefresher)
        guard let sessionURLString = initResponse.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: sessionURLString),
              sessionURL.scheme?.lowercased() == "https",
              let host = sessionURL.host?.lowercased(),
              host == "googleapis.com" || host.hasSuffix(".googleapis.com") else {
            throw GoogleDriveAPIError.invalidResponse
        }

        var uploadRequest = URLRequest(url: sessionURL)
        uploadRequest.httpMethod = "PUT"
        uploadRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")

        var attempt = 0
        let maxAttempts = 3
        while true {
            attempt += 1
            try Task.checkCancellation()
            let (data, response) = try await session.upload(for: uploadRequest, fromFile: localURL)
            guard let http = response as? HTTPURLResponse else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if (200...299).contains(http.statusCode) {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let remoteID = json["id"] as? String
                    let modDate = (json["modifiedTime"] as? String).flatMap(DriveHelpers.parseRFC3339)
                    let md5 = json["md5Checksum"] as? String
                    let size = (json["size"] as? String).flatMap(Int64.init)
                    return (remoteID, modDate, md5, size)
                }
                return (nil, nil, nil, nil)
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

    static func computeMD5(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            if Task.isCancelled { return nil }
            guard let chunk = try? handle.read(upToCount: 65_536) else { return nil }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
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
                (tempURL, response) = try await session.download(for: request)
            } catch {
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
                let fresh = try await tokenRefresher()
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
                let fresh = try await tokenRefresher()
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
        if statusCode == 429 || (500...504).contains(statusCode) {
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
           let seconds = Double(retryAfter), seconds > 0 {
            return min(30, seconds)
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
