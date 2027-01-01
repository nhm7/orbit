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

    static var readOnlyDueToFailedBackup: Bool {
        readOnlyState.withLock { $0.failedBackup }
    }

    static var readOnlyDueToNewerVersion: Int? {
        readOnlyState.withLock { $0.newerSchemaVersion }
    }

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
                    }
                    let showVal: Bool
                    if let s = entry["showInMenuBar"] as? NSNumber, CFGetTypeID(s) == CFBooleanGetTypeID() {
                        showVal = s.boolValue
                    } else {
                        showVal = defaultShow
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
                let backupNote = backupUnreadableConfig(data: data)
                let note = backupNote.map { " (backup: \($0))" } ?? ""
                OrbitLogger.shared.log(.warning, category: "Config", "Recovered valid config sections and defaulted invalid fields (\(skipped.joined(separator: ", ")))\(note)")
            }
            return cfg
        } catch {
            if DriveHelpers.isNotFoundError(error) {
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
                readOnlyState.withLock { $0.failedBackup = true }
                OrbitLogger.shared.log(.error, category: "Config", "Could not read config.json (\(error.localizedDescription)) and backup failed: \(backupError.localizedDescription). Keeping existing file untouched.")
            }
            return OrbitConfig()
        }
    }

    private static func backupUnreadableConfig(data: Data) -> String? {
        let fm = FileManager.default
        var backupURL = supportDirectory.appendingPathComponent("config.json.bak")
        if fm.fileExists(atPath: backupURL.path) {
            let stamp = DriveHelpers.formatRFC3339(Date()).replacingOccurrences(of: ":", with: "-")
            backupURL = supportDirectory.appendingPathComponent("config.json.\(stamp)-\(UUID().uuidString.prefix(8)).bak")
        }
        guard writeFileAtomically(data, to: backupURL) else { return nil }
        return backupURL.lastPathComponent
    }

    private static func writeFileAtomically(_ data: Data, to destination: URL) -> Bool {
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
        let closed = Darwin.close(fd) == 0
        guard wroteAll && closed else {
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
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if let attrs = try? fm.attributesOfItem(atPath: supportDirectory.path),
               attrs[.type] as? FileAttributeType != .typeSymbolicLink {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: supportDirectory.path)
            } else {
                OrbitLogger.shared.log(.error, category: "Config", "Refusing to write config.json through a symbolic link directory")
                return false
            }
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
