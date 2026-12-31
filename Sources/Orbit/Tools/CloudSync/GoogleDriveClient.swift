import Foundation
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
    let isAmbiguousDuplicate: Bool
}

enum GoogleDriveAPIError: LocalizedError {
    case httpError(Int, String)
    case invalidResponse
    case unsafePath(String)

    var errorDescription: String? {
        switch self {
        case .httpError(let code, let message):
            return "Google Drive API error (\(code)): \(message)"
        case .invalidResponse:
            return "Received an unexpected response from Google Drive."
        case .unsafePath(let name):
            return "Skipped unsafe Drive filename: \(name)"
        }
    }
}

/// Zero-dependency Google Drive REST API v3 client using streaming URLSession transfers,
/// query escaping, duplicate detection, retry/backoff on 429/5xx, and safe path validation.
enum GoogleDriveClient {
    static let folderMimeType = "application/vnd.google-apps.folder"

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 45
        cfg.timeoutIntervalForResource = 600
        return URLSession(configuration: cfg)
    }()

    // MARK: - Folder Browsing

    static func listFolders(parentID: String = "root", accessToken: String) async throws -> [RemoteDriveFolder] {
        var folders: [RemoteDriveFolder] = []
        var pageToken: String?
        let safeParent = DriveHelpers.escapeQueryLiteral(parentID)

        repeat {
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

            let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [[String: Any]] else {
                throw GoogleDriveAPIError.invalidResponse
            }
            for f in files {
                if let id = f["id"] as? String,
                   let name = f["name"] as? String,
                   DriveHelpers.isSafeDriveEntryName(name) {
                    folders.append(RemoteDriveFolder(id: id, name: name))
                }
            }
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil

        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Recursive Tree Listing

    static func listTree(
        rootFolderID: String,
        accessToken: String,
        shouldExclude: (String) -> Bool
    ) async throws -> (files: [String: RemoteDriveFile], folderIDs: [String: String], warnings: [String]) {
        var filesMap: [String: RemoteDriveFile] = [:]
        var folderIDs: [String: String] = ["": rootFolderID]
        var warnings: [String] = []

        var queue: [(id: String, prefix: String)] = [(rootFolderID, "")]
        var cursor = 0

        while cursor < queue.count {
            let current = queue[cursor]
            cursor += 1
            let safeParent = DriveHelpers.escapeQueryLiteral(current.id)
            var pageToken: String?

            repeat {
                guard var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files") else {
                    throw GoogleDriveAPIError.invalidResponse
                }
                var items = [
                    URLQueryItem(name: "q", value: "'\(safeParent)' in parents and trashed = false"),
                    URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,modifiedTime,size)"),
                    URLQueryItem(name: "pageSize", value: "1000")
                ]
                if let pageToken {
                    items.append(URLQueryItem(name: "pageToken", value: pageToken))
                }
                comps.queryItems = items
                guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }

                let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken)
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let entries = json["files"] as? [[String: Any]] else {
                    throw GoogleDriveAPIError.invalidResponse
                }

                for entry in entries {
                    guard let id = entry["id"] as? String,
                          let name = entry["name"] as? String,
                          let mimeType = entry["mimeType"] as? String else { continue }

                    guard DriveHelpers.isSafeDriveEntryName(name) else {
                        warnings.append("Skipped unsafe Drive name: \(name)")
                        continue
                    }
                    if shouldExclude(name) { continue }

                    guard SyncRules.isSafePathComponent(name) else { throw GoogleDriveAPIError.unsafeName }
                    let relativePath = current.prefix.isEmpty ? name : "\(current.prefix)/\(name)"
                    guard seenPaths.insert(relativePath.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw GoogleDriveAPIError.duplicateName }

                    if mimeType == folderMimeType {
                        if folderIDs[relativePath] == nil {
                            folderIDs[relativePath] = id
                            queue.append((id, relativePath))
                        } else {
                            warnings.append("Duplicate Drive folder skipped: \(relativePath)")
                        }
                        continue
                    }

                    // Skip native Google Docs/Sheets/Slides (not downloadable as raw files)
                    if mimeType.hasPrefix("application/vnd.google-apps.") {
                        continue
                    }

                    guard let modStr = entry["modifiedTime"] as? String,
                          let modifiedTime = DriveHelpers.parseRFC3339(modStr) else {
                        warnings.append("Skipped file with missing timestamp: \(relativePath)")
                        continue
                    }
                    let size = (entry["size"] as? String).flatMap(Int64.init) ?? 0

                    let file = RemoteDriveFile(
                        id: id,
                        name: name,
                        relativePath: relativePath,
                        parentID: current.id,
                        mimeType: mimeType,
                        modifiedTime: modifiedTime,
                        size: size,
                        isAmbiguousDuplicate: false
                    )

                    if let existing = filesMap[relativePath] {
                        warnings.append("Duplicate Drive filename detected: \(relativePath)")
                        let newest = file.modifiedTime >= existing.modifiedTime ? file : existing
                        filesMap[relativePath] = RemoteDriveFile(
                            id: newest.id,
                            name: newest.name,
                            relativePath: newest.relativePath,
                            parentID: newest.parentID,
                            mimeType: newest.mimeType,
                            modifiedTime: newest.modifiedTime,
                            size: newest.size,
                            isAmbiguousDuplicate: true
                        )
                    } else {
                        filesMap[relativePath] = file
                    }
                }

                pageToken = json["nextPageToken"] as? String
            } while pageToken != nil
        }

        return (filesMap, folderIDs, warnings)
    }

    // MARK: - Changes API (Paginated)

    static func getStartPageToken(accessToken: String) async throws -> String {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/changes/startPageToken") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["startPageToken"] as? String else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return token
    }

    static func checkForChanges(since startToken: String, accessToken: String) async throws -> (hasChanges: Bool, newPageToken: String) {
        var pageToken: String? = startToken
        var finalToken = startToken
        var foundChanges = false

        while let currentToken = pageToken {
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
            let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw GoogleDriveAPIError.invalidResponse
            }
            let changes = (json["changes"] as? [[String: Any]]) ?? []
            if !changes.isEmpty {
                foundChanges = true
            }
            if let next = json["nextPageToken"] as? String, !next.isEmpty {
                pageToken = next
            } else {
                finalToken = (json["newStartPageToken"] as? String) ?? currentToken
                pageToken = nil
            }
        }
        return (foundChanges, finalToken)
    }

    // MARK: - Streaming File Operations

    static func downloadFile(id: String, to destination: URL, modifiedTime: Date, accessToken: String) async throws {
        guard let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        comps.queryItems = [URLQueryItem(name: "alt", value: "media")]
        guard let url = comps.url else { throw GoogleDriveAPIError.invalidResponse }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let (tempDownloadedURL, response) = try await session.download(for: request)
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: tempDownloadedURL)
            throw GoogleDriveAPIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let errData = try? Data(contentsOf: tempDownloadedURL)
            try? FileManager.default.removeItem(at: tempDownloadedURL)
            let msg = errData.flatMap(parseErrorMessage(from:)) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }

        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let staged = dir.appendingPathComponent(".\(UUID().uuidString).orbit-tmp")
        defer {
            try? fm.removeItem(at: tempDownloadedURL)
            try? fm.removeItem(at: staged)
        }
        try fm.moveItem(at: tempDownloadedURL, to: staged)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: destination)
        }
        try? fm.setAttributes([.modificationDate: modifiedTime], ofItemAtPath: destination.path)
    }

    static func ensureFolderPath(
        _ relativeDir: String,
        rootFolderID: String,
        folderCache: inout [String: String],
        accessToken: String
    ) async throws -> String {
        if relativeDir.isEmpty { return rootFolderID }
        if let existing = folderCache[relativeDir] { return existing }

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
            let createdID = try await createFolder(name: part, parentID: parentID, accessToken: accessToken)
            folderCache[currentPath] = createdID
            parentID = createdID
        }
        return parentID
    }

    static func createFolder(name: String, parentID: String, accessToken: String) async throws -> String {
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

        let (data, _) = try await performWithRetry(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return id
    }

    /// Uses Google Drive's resumable upload protocol with `URLSession.upload(for:fromFile:)`
    /// so large files never load into RAM.
    @discardableResult
    static func uploadFile(
        localURL: URL,
        name: String,
        parentID: String,
        existingFileID: String?,
        modifiedTime: Date,
        accessToken: String
    ) async throws -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var metadata: [String: Any] = [
            "name": name,
            "modifiedTime": iso.string(from: modifiedTime)
        ]

        let initURL: URL
        let method: String
        if let existingFileID {
            guard let encodedID = existingFileID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(encodedID)?uploadType=resumable&fields=id,modifiedTime,size") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            initURL = url
            method = "PATCH"
        } else {
            metadata["parents"] = [parentID]
            guard let url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,modifiedTime,size") else {
                throw GoogleDriveAPIError.invalidResponse
            }
            initURL = url
            method = "POST"
        }

        let mimeType = DriveHelpers.mimeType(forFilename: name)
        var initRequest = URLRequest(url: initURL)
        initRequest.httpMethod = method
        initRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        initRequest.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initRequest.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        initRequest.httpBody = try JSONSerialization.data(withJSONObject: metadata)

        let (_, initResponse) = try await performWithRetry(initRequest)
        guard let sessionURLString = initResponse.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: sessionURLString) else {
            throw GoogleDriveAPIError.invalidResponse
        }

        var uploadRequest = URLRequest(url: sessionURL)
        uploadRequest.httpMethod = "PUT"
        uploadRequest.setValue(mimeType, forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.upload(for: uploadRequest, fromFile: localURL)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveAPIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = parseErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modStr = json["modifiedTime"] as? String {
            return DriveHelpers.parseRFC3339(modStr)
        }
        return nil
    }

    static func trashFile(id: String, accessToken: String) async throws {
        guard let encodedID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(encodedID)") else {
            throw GoogleDriveAPIError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["trashed": true])
        _ = try await performWithRetry(request)
    }

    // MARK: - HTTP Helper with Backoff on 429 / 5xx

    private static func authorizedRequest(url: URL, accessToken: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return try await performWithRetry(request)
    }

    private static func performWithRetry(_ request: URLRequest, maxAttempts: Int = 3) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw GoogleDriveAPIError.invalidResponse
            }
            if (200...299).contains(http.statusCode) {
                return (data, http)
            }
            let retryable = http.statusCode == 429 || (500...503).contains(http.statusCode)
            if retryable && attempt < maxAttempts {
                let delaySeconds = Double(1 << (attempt - 1))
                try? await Task.sleep(for: .seconds(delaySeconds))
                continue
            }
            let msg = parseErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }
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
