import Foundation

enum ConfigStore {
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
        guard fm.fileExists(atPath: configURL.path) else {
            return OrbitConfig()
        }
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(OrbitConfig.self, from: data)
        } catch {
            // Preserve unreadable config without overwriting an earlier backup.
            var backupURL = supportDirectory.appendingPathComponent("config.json.bak")
            if fm.fileExists(atPath: backupURL.path) {
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                backupURL = supportDirectory.appendingPathComponent("config.json.\(stamp).bak")
            }
            try? fm.copyItem(at: configURL, to: backupURL)
            OrbitLogger.shared.log(.warning, category: "Config", "Could not read config.json (backed up to \(backupURL.lastPathComponent)): \(error.localizedDescription)")
            return OrbitConfig()
        }
    }

    static func save(_ config: OrbitConfig) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(config)
            try data.write(to: configURL, options: [.atomic])
        } catch {
            OrbitLogger.shared.log(.error, category: "Config", "Failed to save config: \(error.localizedDescription)")
        }
    }
}
