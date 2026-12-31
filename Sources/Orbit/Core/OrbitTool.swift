import SwiftUI

enum ToolID: String, CaseIterable, Identifiable, Codable {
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
        case .cloudSync: return "Keep Google Drive & iCloud Drive matching"
        case .power: return "Prevent your Mac or screen from sleeping"
        case .upgrade: return "Update apps & tools after a safety wait"
        case .cleaner: return "Remove old, unused temporary caches"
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

enum ConfigMode: String, CaseIterable, Codable, Identifiable {
    case basic
    case advanced

    var id: String { rawValue }

    var label: String {
        switch self {
        case .basic: return "Basic"
        case .advanced: return "Advanced"
        }
    }

    var helpText: String {
        switch self {
        case .basic: return "Shows everyday settings only"
        case .advanced: return "Shows schedules, filters, and system options"
        }
    }
}

enum ToolHealth: Equatable {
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

struct ToolPreferences: Codable, Equatable {
    var enabled: Bool
    var showInMenuBar: Bool
    var configMode: ConfigMode

    static func defaults(for id: ToolID) -> ToolPreferences {
        ToolPreferences(
            enabled: false,
            showInMenuBar: id.defaultShowInMenuBar,
            configMode: .basic
        )
    }
}

struct OrbitConfig: Codable, Equatable {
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
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        showDockIconWhenWindowOpen = try c.decodeIfPresent(Bool.self, forKey: .showDockIconWhenWindowOpen) ?? true
        toolPreferences = try c.decodeIfPresent([String: ToolPreferences].self, forKey: .toolPreferences) ?? [:]
        cloudSync = try c.decodeIfPresent(CloudSyncConfig.self, forKey: .cloudSync) ?? .default
        power = try c.decodeIfPresent(PowerConfig.self, forKey: .power) ?? .default
        upgrade = try c.decodeIfPresent(UpgradeConfig.self, forKey: .upgrade) ?? .default
        cleaner = try c.decodeIfPresent(CleanerConfig.self, forKey: .cleaner) ?? .default
    }

    mutating func preferences(for id: ToolID) -> ToolPreferences {
        if let existing = toolPreferences[id.rawValue] {
            return existing
        }
        let fresh = ToolPreferences.defaults(for: id)
        toolPreferences[id.rawValue] = fresh
        return fresh
    }

    mutating func setPreferences(_ prefs: ToolPreferences, for id: ToolID) {
        toolPreferences[id.rawValue] = prefs
    }
}
