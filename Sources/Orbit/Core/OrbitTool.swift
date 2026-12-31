import SwiftUI

enum ToolID: String, CaseIterable, Identifiable, Codable, Sendable {
    case cloudSync
    case power
    case upgrade
    case cleaner

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cloudSync: return "Cloud Sync"
        case .power: return "Keep Awake"
        case .upgrade: return "Upgrades"
        case .cleaner: return "Cleaner"
        }
    }

    var subtitle: String {
        switch self {
        case .cloudSync: return "Keep Google Drive & iCloud Drive in sync"
        case .power: return "Stop your Mac or screen from sleeping"
        case .upgrade: return "Update apps & tools after a short wait"
        case .cleaner: return "Remove old, unused temporary files"
        }
    }

    var symbolName: String {
        switch self {
        case .cloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .power: return "cup.and.saucer"
        case .upgrade: return "arrow.down.circle"
        case .cleaner: return "internaldrive"
        }
    }

    var accentColor: Color {
        switch self {
        case .cloudSync: return OrbitTheme.syncBlue
        case .power: return OrbitTheme.powerOrange
        case .upgrade: return OrbitTheme.upgradeIndigo
        case .cleaner: return OrbitTheme.cleanerTeal
        }
    }

    /// Sensible defaults: only quick-access tools start inside Orbit's menu bar popover.
    var defaultShowInMenuBar: Bool {
        switch self {
        case .cloudSync: return true
        case .power: return true
        case .upgrade: return false
        case .cleaner: return false
        }
    }
}

enum ToolHealth: Equatable, Sendable {
    case off
    case idle
    case active(String = "Active")
    case working(String)
    case warning(String)
    case error(String)

    var label: String {
        switch self {
        case .off: return "Off"
        case .idle: return "Waiting"
        case .active(let msg): return msg
        case .working(let msg): return msg
        case .warning(let msg): return msg
        case .error(let msg): return msg
        }
    }

    var color: Color {
        switch self {
        case .off: return .secondary
        case .idle: return .secondary
        case .active: return OrbitTheme.statusGreen
        case .working: return OrbitTheme.syncBlue
        case .warning: return OrbitTheme.statusAmber
        case .error: return OrbitTheme.alertCoral
        }
    }

    var isBusy: Bool {
        if case .working = self { return true }
        return false
    }
}

struct ToolPreferences: Codable, Equatable, Sendable {
    var enabled: Bool
    var showInMenuBar: Bool

    enum CodingKeys: String, CodingKey {
        case enabled
        case showInMenuBar
    }

    init(enabled: Bool, showInMenuBar: Bool) {
        self.enabled = enabled
        self.showInMenuBar = showInMenuBar
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? false
    }

    static func defaults(for id: ToolID) -> ToolPreferences {
        ToolPreferences(
            enabled: false,
            showInMenuBar: id.defaultShowInMenuBar
        )
    }
}

struct OrbitConfig: Codable, Equatable, Sendable {
    var version: Int = 1
    var notificationsEnabled: Bool = true
    var showDockIconWhenWindowOpen: Bool = true
    var toolPreferences: [String: ToolPreferences] = [:]
    var cloudSync: CloudSyncConfig = .default
    var power: PowerConfig = .default
    var upgrade: UpgradeConfig = .default
    var cleaner: CleanerConfig = .default

    enum CodingKeys: String, CodingKey {
        case version
        case notificationsEnabled
        case showDockIconWhenWindowOpen
        case toolPreferences
        case cloudSync
        case power
        case upgrade
        case cleaner
    }

    init() {}

    init(from decoder: Decoder) throws {
        struct PartialToolPreferences: Decodable {
            var enabled: Bool?
            var showInMenuBar: Bool?
        }

        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        showDockIconWhenWindowOpen = try c.decodeIfPresent(Bool.self, forKey: .showDockIconWhenWindowOpen) ?? true
        if let rawPrefs = try c.decodeIfPresent([String: PartialToolPreferences].self, forKey: .toolPreferences) {
            var resolved: [String: ToolPreferences] = [:]
            for (key, value) in rawPrefs {
                let defaultShow = ToolID(rawValue: key)?.defaultShowInMenuBar ?? false
                resolved[key] = ToolPreferences(
                    enabled: value.enabled ?? false,
                    showInMenuBar: value.showInMenuBar ?? defaultShow
                )
            }
            toolPreferences = resolved
        } else {
            toolPreferences = [:]
        }
        cloudSync = try c.decodeIfPresent(CloudSyncConfig.self, forKey: .cloudSync) ?? .default
        power = try c.decodeIfPresent(PowerConfig.self, forKey: .power) ?? .default
        upgrade = try c.decodeIfPresent(UpgradeConfig.self, forKey: .upgrade) ?? .default
        cleaner = try c.decodeIfPresent(CleanerConfig.self, forKey: .cleaner) ?? .default
    }

    mutating func setPreferences(_ prefs: ToolPreferences, for id: ToolID) {
        toolPreferences[id.rawValue] = prefs
    }
}
