import Foundation
import Darwin
import os
import OrbitCore

enum ConfigStore {
    private static let currentSchemaVersion = 1
    private struct ReadOnlyState: Sendable {
        var failedBackup = false
        var newerSchemaVersion: Int?
    }
    private static let readOnlyState = OSAllocatedUnfairLock<ReadOnlyState>(initialState: ReadOnlyState())

    static var readOnlyMessage: String? {
        let state = readOnlyState.withLock { $0 }
        if state.failedBackup {
            return "Orbit couldn't read or back up config.json, so changes aren't being saved. Check Settings or fix the file in Finder, then relaunch Orbit."
        }
        if let version = state.newerSchemaVersion {
            return "config.json uses a newer format (version \(version)) than this version of Orbit supports, so changes aren't being saved to avoid losing settings. Update Orbit to save changes."
        }
        return nil
    }

    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Orbit", isDirectory: true)
    }

    static var configURL: URL {
        supportDirectory.appendingPathComponent("config.json", isDirectory: false)
    }

    private static func makeDecoder() -> JSONDecoder {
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
        return decoder
    }

    private static func decodeSection<T: Decodable>(_ type: T.Type, from object: [String: Any], key: String, decoder: JSONDecoder, skipped: inout [String]) -> T? {
        guard let rawValue = object[key] else { return nil }
        guard JSONSerialization.isValidJSONObject(rawValue),
              let rawData = try? JSONSerialization.data(withJSONObject: rawValue) else {
            skipped.append(key)
            return nil
        }
        do {
            return try decoder.decode(type, from: rawData)
        } catch {
            skipped.append(key)
            return nil
        }
    }

    static func load() -> OrbitConfig {
        let fm = FileManager.default
        readOnlyState.withLock {
            $0.failedBackup = false
            $0.newerSchemaVersion = nil
        }
        guard fm.fileExists(atPath: configURL.path) else {
            return OrbitConfig()
        }
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = makeDecoder()
            if let direct = try? decoder.decode(OrbitConfig.self, from: data) {
                if direct.version > currentSchemaVersion {
                    readOnlyState.withLock { $0.newerSchemaVersion = direct.version }
                    OrbitLogger.shared.log(.warning, category: "Config", "config.json uses newer schema version \(direct.version); entering read-only mode to preserve settings")
                }
                return direct
            }

            // Per-section fallback so one corrupt field never wipes all tools (e.g. saved AC power snapshots).
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(domain: "ConfigStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Root JSON value is not an object"])
            }
            if let rawVersion = object["version"] as? NSNumber,
               CFGetTypeID(rawVersion) != CFBooleanGetTypeID(),
               rawVersion.intValue > currentSchemaVersion {
                readOnlyState.withLock { $0.newerSchemaVersion = rawVersion.intValue }
                OrbitLogger.shared.log(.warning, category: "Config", "config.json uses newer schema version \(rawVersion.intValue); entering read-only mode to preserve settings")
                return OrbitConfig()
            }
            var cfg = OrbitConfig()
            var skipped: [String] = []
            if let rawVersion = object["version"] as? NSNumber,
               CFGetTypeID(rawVersion) != CFBooleanGetTypeID() {
                cfg.version = rawVersion.intValue
            }
            if let n = object["notificationsEnabled"] as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() {
                cfg.notificationsEnabled = n.boolValue
            } else if object["notificationsEnabled"] != nil {
                skipped.append("notificationsEnabled")
            }
            if let d = object["showDockIconWhenWindowOpen"] as? NSNumber, CFGetTypeID(d) == CFBooleanGetTypeID() {
                cfg.showDockIconWhenWindowOpen = d.boolValue
            } else if object["showDockIconWhenWindowOpen"] != nil {
                skipped.append("showDockIconWhenWindowOpen")
            }
            if let rawPrefs = object["toolPreferences"] as? [String: Any] {
                var resolved: [String: ToolPreferences] = [:]
                for (key, value) in rawPrefs {
                    guard let entry = value as? [String: Any] else {
                        skipped.append("toolPreferences.\(key)")
                        continue
                    }
                    let defaultShow = ToolID(rawValue: key)?.defaultShowInMenuBar ?? false
                    let enabledVal: Bool
                    if let e = entry["enabled"] as? NSNumber, CFGetTypeID(e) == CFBooleanGetTypeID() {
                        enabledVal = e.boolValue
                    } else {
                        enabledVal = false
                        if entry["enabled"] != nil {
                            skipped.append("toolPreferences.\(key).enabled")
                        }
                    }
                    let showVal: Bool
                    if let s = entry["showInMenuBar"] as? NSNumber, CFGetTypeID(s) == CFBooleanGetTypeID() {
                        showVal = s.boolValue
                    } else {
                        showVal = defaultShow
                        if entry["showInMenuBar"] != nil {
                            skipped.append("toolPreferences.\(key).showInMenuBar")
                        }
                    }
                    resolved[key] = ToolPreferences(enabled: enabledVal, showInMenuBar: showVal)
                }
                cfg.toolPreferences = resolved
            } else if object["toolPreferences"] != nil {
                skipped.append("toolPreferences")
            }
            if let sync = decodeSection(CloudSyncConfig.self, from: object, key: "cloudSync", decoder: decoder, skipped: &skipped) {
                cfg.cloudSync = sync
            }
            if let power = decodeSection(PowerConfig.self, from: object, key: "power", decoder: decoder, skipped: &skipped) {
                cfg.power = power
            }
            if let upgrade = decodeSection(UpgradeConfig.self, from: object, key: "upgrade", decoder: decoder, skipped: &skipped) {
                cfg.upgrade = upgrade
            }
            if let cleaner = decodeSection(CleanerConfig.self, from: object, key: "cleaner", decoder: decoder, skipped: &skipped) {
                cfg.cleaner = cleaner
            }
            if !skipped.isEmpty {
                if let backupName = backupUnreadableConfig(data: data) {
                    OrbitLogger.shared.log(.warning, category: "Config", "Recovered valid config sections and defaulted invalid fields (\(skipped.joined(separator: ", "))) (backup: \(backupName))")
                } else {
                    readOnlyState.withLock { $0.failedBackup = true }
                    OrbitLogger.shared.log(.error, category: "Config", "Recovered valid config sections (\(skipped.joined(separator: ", "))) but backup failed. Entering read-only mode to keep existing file untouched.")
                }
            }
            return cfg
        } catch {
            if DriveHelpers.isNotFoundError(error) {
                return OrbitConfig()
            }
            // Preserve unreadable config atomically with 0o600 permissions without overwriting an earlier backup.
            do {
                let rawData = try Data(contentsOf: configURL)
                if let backupName = backupUnreadableConfig(data: rawData) {
                    OrbitLogger.shared.log(.warning, category: "Config", "Could not read config.json (backed up to \(backupName)): \(error.localizedDescription)")
                } else {
                    readOnlyState.withLock { $0.failedBackup = true }
                    OrbitLogger.shared.log(.error, category: "Config", "Could not read config.json (\(error.localizedDescription)) and backup failed. Keeping existing file untouched.")
                }
            } catch let backupError {
                readOnlyState.withLock { $0.failedBackup = true }
                OrbitLogger.shared.log(.error, category: "Config", "Could not read config.json (\(error.localizedDescription)) and backup failed: \(backupError.localizedDescription). Keeping existing file untouched.")
            }
            return OrbitConfig()
        }
    }

    private static func ensureSafeSupportDirectory() -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attrs = try fm.attributesOfItem(atPath: supportDirectory.path)
            guard attrs[.type] as? FileAttributeType != .typeSymbolicLink else {
                OrbitLogger.shared.log(.error, category: "Config", "Refusing to write inside a symbolic link Orbit support directory")
                return false
            }
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
            return true
        } catch {
            OrbitLogger.shared.log(.error, category: "Config", "Failed to prepare support directory: \(error.localizedDescription)")
            return false
        }
    }

    private static func backupUnreadableConfig(data: Data) -> String? {
        guard ensureSafeSupportDirectory() else { return nil }
        let fm = FileManager.default
        var backupURL = supportDirectory.appendingPathComponent("config.json.bak")
        if fm.fileExists(atPath: backupURL.path) {
            let stamp = DriveHelpers.formatRFC3339(Date()).replacingOccurrences(of: ":", with: "-")
            backupURL = supportDirectory.appendingPathComponent("config.json.\(stamp)-\(UUID().uuidString.prefix(8)).bak")
        }
        guard writeFileAtomically(data, to: backupURL) else { return nil }
        return backupURL.lastPathComponent
    }

    static func writeFileAtomically(_ data: Data, to destination: URL) -> Bool {
        let dir = destination.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { return false }
        let wroteAll: Bool = data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var total = 0
            while total < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: total), rawBuffer.count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                total += n
            }
            return true
        }
        let synced = wroteAll && (Darwin.fsync(fd) == 0)
        let closed = Darwin.close(fd) == 0
        guard synced && closed else {
            _ = Darwin.unlink(tempURL.path)
            return false
        }
        if Darwin.rename(tempURL.path, destination.path) != 0 {
            _ = Darwin.unlink(tempURL.path)
            return false
        }
        return true
    }

    @discardableResult
    static func save(_ config: OrbitConfig) -> Bool {
        let state = readOnlyState.withLock { $0 }
        guard !state.failedBackup, state.newerSchemaVersion == nil else {
            OrbitLogger.shared.log(.warning, category: "Config", "Skipping config save so existing config.json is not overwritten")
            return false
        }
        guard ensureSafeSupportDirectory() else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .custom { date, enc in
                var container = enc.singleValueContainer()
                try container.encode(DriveHelpers.formatRFC3339(date))
            }
            let data = try encoder.encode(config)
            guard writeFileAtomically(data, to: configURL) else {
                OrbitLogger.shared.log(.error, category: "Config", "Failed to save config.json atomically")
                return false
            }
            return true
        } catch {
            OrbitLogger.shared.log(.error, category: "Config", "Failed to save config: \(error.localizedDescription)")
            return false
        }
    }
}
