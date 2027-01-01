import Foundation

/// Single synced file baseline recorded after a verified unchanged check or successful transfer.
/// Deliberately excludes inode/device so iCloud eviction, APFS clones, or restores do not trigger false conflicts.
public struct SyncManifestEntry: Codable, Equatable, Sendable {
    public var relativePath: String
    public var remoteID: String
    public var remoteModified: Date
    public var remoteSize: Int64
    public var remoteMD5: String?
    public var localModified: Date
    public var localSize: Int64

    public init(
        relativePath: String,
        remoteID: String,
        remoteModified: Date,
        remoteSize: Int64,
        remoteMD5: String? = nil,
        localModified: Date,
        localSize: Int64
    ) {
        self.relativePath = relativePath
        self.remoteID = remoteID
        self.remoteModified = remoteModified
        self.remoteSize = remoteSize
        self.remoteMD5 = remoteMD5
        self.localModified = localModified
        self.localSize = localSize
    }
}

public enum SyncManifestDirection: String, Sendable {
    case bidirectional
    case googleToICloud
    case iCloudToGoogle
}

public enum SyncManifestAction: Equatable, Sendable {
    case noChange
    case upload
    case download
    case conflict(remoteWins: Bool)
}

public enum SyncManifestLoadResult: Sendable {
    case loaded(SyncManifest)
    case missing
    case unsupportedVersion(Int)
    case corrupt(Error, backupURL: URL?)
}

/// Persistent baseline manifest enabling 3-way dual-edit conflict detection beyond 2 minutes
/// and avoiding redundant MD5 reads for unchanged files. Stored outside synced folders.
public struct SyncManifest: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var rootFolderID: String
    public var localRootPath: String
    public var accountEmail: String?
    public var accountID: String?
    public var updatedAt: Date
    public var entries: [String: SyncManifestEntry]

    public init(
        version: Int = Self.currentVersion,
        rootFolderID: String,
        localRootPath: String,
        accountEmail: String? = nil,
        accountID: String? = nil,
        updatedAt: Date = Date(),
        entries: [String: SyncManifestEntry] = [:]
    ) {
        self.version = version
        self.rootFolderID = rootFolderID
        self.localRootPath = localRootPath
        self.accountEmail = accountEmail
        self.accountID = accountID
        self.updatedAt = updatedAt
        self.entries = entries
    }

    public static func localMatchesBaseline(
        size: Int64,
        modified: Date,
        baseline: SyncManifestEntry
    ) -> Bool {
        size == baseline.localSize && abs(modified.timeIntervalSince(baseline.localModified)) < 2.0
    }

    public static func remoteMatchesBaseline(
        id: String,
        size: Int64,
        modified: Date,
        md5: String?,
        baseline: SyncManifestEntry
    ) -> Bool {
        guard id == baseline.remoteID,
              size == baseline.remoteSize,
              abs(modified.timeIntervalSince(baseline.remoteModified)) < 2.0 else {
            return false
        }
        if let md5, !md5.isEmpty, let baseMD5 = baseline.remoteMD5, !baseMD5.isEmpty {
            return md5.lowercased() == baseMD5.lowercased()
        }
        return true
    }

    /// Classifies how to reconcile a file present on both sides using an optional baseline entry.
    /// - When a baseline exists and both sides changed relative to it, bidirectional sync preserves a conflict
    ///   copy even when modifications are more than 2 minutes apart.
    /// - When no baseline exists and MD5 is unavailable (`md5Matches == nil`), differing timestamps/sizes
    ///   conservatively count as differing content within the 2-minute window.
    public static func classify(
        localChangedFromBaseline: Bool?,
        remoteChangedFromBaseline: Bool?,
        sameSize: Bool,
        timeDelta: TimeInterval,
        md5Matches: Bool?,
        direction: SyncManifestDirection,
        moveConflictsAside: Bool
    ) -> SyncManifestAction {
        if let localChanged = localChangedFromBaseline, let remoteChanged = remoteChangedFromBaseline {
            if !localChanged && !remoteChanged {
                return .noChange
            }
            if md5Matches == true {
                return .noChange
            }
            switch direction {
            case .googleToICloud:
                return .download
            case .iCloudToGoogle:
                return .upload
            case .bidirectional:
                if localChanged && remoteChanged {
                    let remoteWins = timeDelta >= 0
                    return moveConflictsAside ? .conflict(remoteWins: remoteWins) : (remoteWins ? .download : .upload)
                }
                return remoteChanged ? .download : .upload
            }
        }

        let sameContent: Bool
        if let md5Matches {
            sameContent = md5Matches
        } else {
            sameContent = sameSize && abs(timeDelta) < 2.0
        }
        if sameContent {
            return .noChange
        }

        switch direction {
        case .googleToICloud:
            return .download
        case .iCloudToGoogle:
            return .upload
        case .bidirectional:
            let remoteWins = timeDelta >= 0
            if moveConflictsAside && abs(timeDelta) < 120 {
                return .conflict(remoteWins: remoteWins)
            }
            return remoteWins ? .download : .upload
        }
    }

    public static func load(
        from url: URL,
        expectedRootFolderID: String,
        expectedLocalRootPath: String,
        expectedAccountID: String? = nil,
        expectedAccountEmail: String? = nil
    ) -> SyncManifestLoadResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return .missing
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if DriveHelpers.isNotFoundError(error) {
                return .missing
            }
            return .corrupt(error, backupURL: nil)
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { dec in
                let container = try dec.singleValueContainer()
                let raw = try container.decode(String.self)
                guard let parsed = DriveHelpers.parseRFC3339(raw) else {
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "Invalid RFC 3339 date in manifest: \(raw)"
                    )
                }
                return parsed
            }
            let manifest = try decoder.decode(SyncManifest.self, from: data)
            if manifest.version > currentVersion {
                return .unsupportedVersion(manifest.version)
            }
            guard manifest.version == currentVersion else {
                let err = NSError(
                    domain: "SyncManifest",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Unsupported manifest version \(manifest.version)"]
                )
                let backup = backupCorruptFile(at: url)
                return .corrupt(err, backupURL: backup)
            }
            guard manifest.rootFolderID == expectedRootFolderID,
                  manifest.localRootPath == expectedLocalRootPath else {
                return .missing
            }
            let hasStoredID = manifest.accountID.map { !$0.isEmpty } ?? false
            let hasStoredEmail = manifest.accountEmail.map { !$0.isEmpty } ?? false
            let hasExpectedID = expectedAccountID.map { !$0.isEmpty } ?? false
            let hasExpectedEmail = expectedAccountEmail.map { !$0.isEmpty } ?? false

            if hasStoredID && hasExpectedID {
                guard manifest.accountID == expectedAccountID else {
                    return .missing
                }
            } else if hasStoredEmail && hasExpectedEmail {
                guard manifest.accountEmail?.caseInsensitiveCompare(expectedAccountEmail!) == .orderedSame else {
                    return .missing
                }
            } else if hasStoredID || hasStoredEmail {
                // Fail closed: never reuse an account-owned baseline when caller identity cannot verify it.
                return .missing
            }
            return .loaded(manifest)
        } catch {
            struct VersionHeader: Decodable { let version: Int }
            if let header = try? JSONDecoder().decode(VersionHeader.self, from: data),
               header.version > currentVersion {
                return .unsupportedVersion(header.version)
            }
            let backup = backupCorruptFile(at: url)
            return .corrupt(error, backupURL: backup)
        }
    }

    public func save(to url: URL, writer: ((Data, URL) -> Bool)? = nil) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(DriveHelpers.formatRFC3339(date))
        }
        let data = try encoder.encode(self)
        if let writer {
            guard writer(data, url) else {
                throw NSError(
                    domain: "SyncManifest",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to write manifest atomically to \(url.lastPathComponent)"]
                )
            }
            return
        }
        try Self.writePrivateData(data, to: url)
    }

    private static func writePrivateData(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempURL) }
        guard fm.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw NSError(
                domain: "SyncManifest",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Could not create temporary manifest file"]
            )
        }
        if fm.fileExists(atPath: url.path) {
            _ = try fm.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: url)
        }
    }

    private static func backupCorruptFile(at url: URL) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        do {
            let data = try Data(contentsOf: url)
            let prefix = url.lastPathComponent + "."
            if let existing = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for candidate in existing where candidate.lastPathComponent.hasPrefix(prefix) && candidate.pathExtension == "bak" {
                    if let existingData = try? Data(contentsOf: candidate), existingData == data {
                        return dir.appendingPathComponent(candidate.lastPathComponent)
                    }
                }
            }
            var backupURL = dir.appendingPathComponent(url.lastPathComponent + ".bak")
            if fm.fileExists(atPath: backupURL.path) {
                let stamp = DriveHelpers.formatRFC3339(Date()).replacingOccurrences(of: ":", with: "-")
                backupURL = dir.appendingPathComponent("\(url.lastPathComponent).\(stamp)-\(UUID().uuidString.prefix(8)).bak")
            }
            guard fm.createFile(atPath: backupURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                return nil
            }
            return backupURL
        } catch {
            return nil
        }
    }
}
