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
        case .cloudSync: return "Google Drive ↔ iCloud Drive"
        case .power: return "Display & 24×7 server power"
        case .upgrade: return "Security-delayed updates"
        case .cleaner: return "Unused cache maintenance"
        }
    }

    var symbolName: String {
        switch self {
        case .cloudSync: return "arrow.triangle.2.circlepath.icloud"
        case .power: return "bolt.shield"
        case .upgrade: return "arrow.down.circle"
        case .cleaner: return "sparkles"
        }
    }

    var accentColor: Color {
        switch self {
        case .cloudSync: return OrbitTheme.syncBlue
        case .power: return OrbitTheme.powerAmber
        case .upgrade: return OrbitTheme.upgradeIndigo
        case .cleaner: return OrbitTheme.cleanerMint
        }
    }

    /// Sensible Apple HIG menu bar defaults: only quick-access tools appear initially.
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
}

enum ToolHealth: Equatable {
    case idle
    case active
    case working(String)
    case warning(String)
    case error(String)

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .active: return "Active"
        case .working(let msg): return msg
        case .warning(let msg): return msg
        case .error(let msg): return msg
        }
    }

    var color: Color {
        switch self {
        case .idle: return .secondary
        case .active: return OrbitTheme.cleanerMint
        case .working: return OrbitTheme.syncBlue
        case .warning: return OrbitTheme.powerAmber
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
            enabled: id == .power ? false : false,
            showInMenuBar: id.defaultShowInMenuBar,
            configMode: .basic
        )
    }
}

struct OrbitConfig: Codable, Equatable {
    var version: Int = 1
    var launchAtLogin: Bool = false
    var notificationsEnabled: Bool = true
    var showDockIconWhenWindowOpen: Bool = true
    var toolPreferences: [String: ToolPreferences] = [:]
    var cloudSync: CloudSyncConfig = .default
    var power: PowerConfig = .default
    var upgrade: UpgradeConfig = .default
    var cleaner: CleanerConfig = .default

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
