import Foundation
import OrbitCore

enum ConfigStore {
    private(set) static var readOnlyDueToFailedBackup = false

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Orbit", isDirectory: true)
    }

    static var configURL: URL {
        supportDirectory.appendingPathComponent("config.json", isDirectory: false)
    }

    static func load() -> OrbitConfig {
        let fm = FileManager.default
        readOnlyDueToFailedBackup = false
        guard fm.fileExists(atPath: configURL.path) else {
            return OrbitConfig()
        }
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { dec in
                let container = try dec.singleValueContainer()
                let raw = try container.decode(String.self)
                guard let parsed = DriveHelpers.parseRFC3339(raw) else {
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "Invalid RFC 3339 date: \(raw)"
                    )
                }
                return parsed
            }
            return try decoder.decode(OrbitConfig.self, from: data)
        } catch {
            let nsError = error as NSError
            if (nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError)) ||
                (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXError.ENOENT.rawValue)) {
                return OrbitConfig()
            }
            // Preserve unreadable config without overwriting an earlier backup.
            var backupURL = supportDirectory.appendingPathComponent("config.json.bak")
            if fm.fileExists(atPath: backupURL.path) {
                let stamp = DriveHelpers.formatRFC3339(Date()).replacingOccurrences(of: ":", with: "-")
                backupURL = supportDirectory.appendingPathComponent("config.json.\(stamp)-\(UUID().uuidString.prefix(8)).bak")
            }
            do {
                try fm.copyItem(at: configURL, to: backupURL)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
                OrbitLogger.shared.log(.warning, category: "Config", "Could not read config.json (backed up to \(backupURL.lastPathComponent)): \(error.localizedDescription)")
            } catch let backupError {
                readOnlyDueToFailedBackup = true
                OrbitLogger.shared.log(.error, category: "Config", "Could not read config.json (\(error.localizedDescription)) and backup failed: \(backupError.localizedDescription). Keeping existing file untouched.")
            }
            return OrbitConfig()
        }
    }

    static func save(_ config: OrbitConfig) {
        guard !readOnlyDueToFailedBackup else {
            OrbitLogger.shared.log(.warning, category: "Config", "Skipping config save so unreadable config.json is not overwritten")
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .custom { date, enc in
                var container = enc.singleValueContainer()
                try container.encode(DriveHelpers.formatRFC3339(date))
            }
            let data = try encoder.encode(config)
            try data.write(to: configURL, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        } catch {
            OrbitLogger.shared.log(.error, category: "Config", "Failed to save config: \(error.localizedDescription)")
        }
    }
}
