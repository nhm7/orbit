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
}

enum GoogleDriveAPIError: LocalizedError {
    case httpError(Int, String)
    case invalidResponse
    case unsafeName
    case duplicateName
    case localFileChanged

    var errorDescription: String? {
        switch self {
        case .httpError(let code, let message):
            return "Google Drive API error (\(code)): \(message)"
        case .invalidResponse:
            return "Received an unexpected response from Google Drive."
        case .unsafeName:
            return "A Google Drive item has a name that cannot be safely used on this Mac."
        case .duplicateName:
            return "Google Drive contains items with the same name in one folder. Rename them before syncing."
        case .localFileChanged:
            return "A local file changed during sync. It was left in place; try syncing again."
        }
    }
}

/// Zero-dependency Google Drive REST API v3 client using URLSession.
enum GoogleDriveClient {
    static let folderMimeType = "application/vnd.google-apps.folder"

    // MARK: - Folder Browsing

    static func listFolders(parentID: String = "root", accessToken: String) async throws -> [RemoteDriveFolder] {
        var folders: [RemoteDriveFolder] = []
        var pageToken: String?

        repeat {
            var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            let safeParent = parentID.replacingOccurrences(of: "'", with: "\\'")
            var items = [
                URLQueryItem(name: "q", value: "'\(safeParent)' in parents and mimeType = '\(folderMimeType)' and trashed = false"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name)"),
                URLQueryItem(name: "pageSize", value: "200"),
                URLQueryItem(name: "orderBy", value: "name")
            ]
            if let pageToken {
                items.append(URLQueryItem(name: "pageToken", value: pageToken))
            }
            comps.queryItems = items

            let (data, _) = try await authorizedRequest(url: comps.url!, accessToken: accessToken)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let files = json["files"] as? [[String: Any]] else {
                throw GoogleDriveAPIError.invalidResponse
            }
            for f in files {
                if let id = f["id"] as? String, let name = f["name"] as? String {
                    folders.append(RemoteDriveFolder(id: id, name: name))
                }
            }
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil

        return folders
    }

    // MARK: - Recursive Tree Listing

    static func listTree(
        rootFolderID: String,
        accessToken: String,
        shouldExclude: (String) -> Bool
    ) async throws -> (files: [String: RemoteDriveFile], folderIDs: [String: String]) {
        var filesMap: [String: RemoteDriveFile] = [:]
        var folderIDs: [String: String] = ["": rootFolderID]
        var seenPaths = Set<String>()

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoStd = ISO8601DateFormatter()

        var queue: [(id: String, prefix: String)] = [(rootFolderID, "")]

        while !queue.isEmpty {
            let current = queue.removeFirst()
            var pageToken: String?

            repeat {
                var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
                let safeParent = current.id.replacingOccurrences(of: "'", with: "\\'")
                var items = [
                    URLQueryItem(name: "q", value: "'\(safeParent)' in parents and trashed = false"),
                    URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,modifiedTime,size)"),
                    URLQueryItem(name: "pageSize", value: "1000")
                ]
                if let pageToken {
                    items.append(URLQueryItem(name: "pageToken", value: pageToken))
                }
                comps.queryItems = items

                let (data, _) = try await authorizedRequest(url: comps.url!, accessToken: accessToken)
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let entries = json["files"] as? [[String: Any]] else {
                    throw GoogleDriveAPIError.invalidResponse
                }

                for entry in entries {
                    guard let id = entry["id"] as? String,
                          let name = entry["name"] as? String,
                          let mimeType = entry["mimeType"] as? String else { continue }

                    if shouldExclude(name) { continue }

                    guard SyncRules.isSafePathComponent(name) else { throw GoogleDriveAPIError.unsafeName }
                    let relativePath = current.prefix.isEmpty ? name : "\(current.prefix)/\(name)"
                    guard seenPaths.insert(relativePath.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw GoogleDriveAPIError.duplicateName }

                    if mimeType == folderMimeType {
                        folderIDs[relativePath] = id
                        queue.append((id, relativePath))
                        continue
                    }

                    // Skip native Google Docs/Sheets/Slides (not downloadable as raw files)
                    if mimeType.hasPrefix("application/vnd.google-apps.") {
                        continue
                    }

                    let modStr = (entry["modifiedTime"] as? String) ?? ""
                    let modifiedTime = isoFrac.date(from: modStr) ?? isoStd.date(from: modStr) ?? Date()
                    let size = (entry["size"] as? String).flatMap(Int64.init) ?? 0

                    filesMap[relativePath] = RemoteDriveFile(
                        id: id,
                        name: name,
                        relativePath: relativePath,
                        parentID: current.id,
                        mimeType: mimeType,
                        modifiedTime: modifiedTime,
                        size: size
                    )
                }

                pageToken = json["nextPageToken"] as? String
            } while pageToken != nil
        }

        return (filesMap, folderIDs)
    }

    // MARK: - Changes API (Lightweight Background Polling)

    static func getStartPageToken(accessToken: String) async throws -> String {
        let url = URL(string: "https://www.googleapis.com/drive/v3/changes/startPageToken")!
        let (data, _) = try await authorizedRequest(url: url, accessToken: accessToken)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["startPageToken"] as? String else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return token
    }

    static func checkForChanges(since pageToken: String, accessToken: String) async throws -> (hasChanges: Bool, newPageToken: String) {
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/changes")!
        comps.queryItems = [
            URLQueryItem(name: "pageToken", value: pageToken),
            URLQueryItem(name: "fields", value: "newStartPageToken,changes(fileId)"),
            URLQueryItem(name: "pageSize", value: "10")
        ]
        let (data, _) = try await authorizedRequest(url: comps.url!, accessToken: accessToken)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleDriveAPIError.invalidResponse
        }
        let changes = (json["changes"] as? [[String: Any]]) ?? []
        let newToken = (json["newStartPageToken"] as? String) ?? pageToken
        return (!changes.isEmpty, newToken)
    }

    // MARK: - File Operations

    static func downloadFile(
        id: String, to destination: URL, modifiedTime: Date, accessToken: String,
        expectedLocalDate: Date? = nil, expectedLocalSize: Int64? = nil
    ) async throws {
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        comps.queryItems = [URLQueryItem(name: "alt", value: "media")]
        let (data, _) = try await authorizedRequest(url: comps.url!, accessToken: accessToken)

        let fm = FileManager.default
        let dir = destination.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).orbit-tmp")
        defer { try? fm.removeItem(at: tmp) }
        try data.write(to: tmp, options: [.atomic])
        let values = try? destination.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
        if let expectedLocalDate, let expectedLocalSize {
            guard values?.isRegularFile == true, values?.contentModificationDate == expectedLocalDate,
                  Int64(values?.fileSize ?? -1) == expectedLocalSize else {
                throw GoogleDriveAPIError.localFileChanged
            }
        } else if fm.fileExists(atPath: destination.path) {
            throw GoogleDriveAPIError.localFileChanged
        }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: destination)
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
        let url = URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!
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

        let (data, _) = try await perform(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw GoogleDriveAPIError.invalidResponse
        }
        return id
    }

    static func uploadFile(
        localURL: URL,
        name: String,
        parentID: String,
        existingFileID: String?,
        modifiedTime: Date,
        accessToken: String
    ) async throws {
        let fileData = try Data(contentsOf: localURL)
        let boundary = "OrbitBoundary-\(UUID().uuidString)"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var metadata: [String: Any] = [
            "name": name,
            "modifiedTime": iso.string(from: modifiedTime)
        ]
        let url: URL
        let method: String
        if let existingFileID {
            url = URL(string: "https://www.googleapis.com/upload/drive/v3/files/\(existingFileID)?uploadType=multipart&fields=id")!
            method = "PATCH"
        } else {
            metadata["parents"] = [parentID]
            url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id")!
            method = "POST"
        }

        let metaData = try JSONSerialization.data(withJSONObject: metadata)
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metaData)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        _ = try await perform(request)
    }

    static func trashFile(id: String, accessToken: String) async throws {
        let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(id)")!
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["trashed": true])
        _ = try await perform(request)
    }

    // MARK: - HTTP Helper

    private static func authorizedRequest(url: URL, accessToken: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return try await perform(request)
    }

    private static func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveAPIError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = parseErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GoogleDriveAPIError.httpError(http.statusCode, msg)
        }
        return (data, http)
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
