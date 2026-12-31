import SwiftUI
import AppKit

@MainActor
final class OrbitStore: ObservableObject {
    @Published var config: OrbitConfig
    @Published var selectedSidebarItem: SidebarItem = .overview

    let cloudSync = CloudSyncService()
    let power = PowerManager()
    let upgrade = UpgradeService()
    let cleaner = CleanerService()
    let logger = OrbitLogger.shared

    init() {
        self.config = ConfigStore.load()
        applyAllServices()
    }

    func saveAndApply(_ tool: ToolID? = nil) {
        ConfigStore.save(config)
        if let tool {
            applyService(tool)
        } else {
            applyAllServices()
        }
    }

    func applyAllServices() {
        for id in ToolID.allCases {
            applyService(id)
        }
    }

    func applyService(_ id: ToolID) {
        let prefs = preferences(for: id)
        switch id {
        case .cloudSync:
            cloudSync.apply(enabled: prefs.enabled, config: config.cloudSync)
        case .power:
            power.apply(enabled: prefs.enabled, config: config.power)
        case .upgrade:
            upgrade.apply(enabled: prefs.enabled, config: config.upgrade)
        case .cleaner:
            cleaner.apply(enabled: prefs.enabled, config: config.cleaner)
        }
    }

    func preferences(for id: ToolID) -> ToolPreferences {
        config.toolPreferences[id.rawValue] ?? ToolPreferences.defaults(for: id)
    }

    func isEnabled(_ id: ToolID) -> Bool {
        preferences(for: id).enabled
    }

    func setEnabled(_ enabled: Bool, for id: ToolID) {
        var prefs = preferences(for: id)
        prefs.enabled = enabled
        config.setPreferences(prefs, for: id)
        saveAndApply(id)
    }

    func isShownInMenuBar(_ id: ToolID) -> Bool {
        preferences(for: id).showInMenuBar
    }

    func setShowInMenuBar(_ show: Bool, for id: ToolID) {
        var prefs = preferences(for: id)
        prefs.showInMenuBar = show
        config.setPreferences(prefs, for: id)
        ConfigStore.save(config)
    }

    func configMode(for id: ToolID) -> ConfigMode {
        preferences(for: id).configMode
    }

    func setConfigMode(_ mode: ConfigMode, for id: ToolID) {
        var prefs = preferences(for: id)
        prefs.configMode = mode
        config.setPreferences(prefs, for: id)
        ConfigStore.save(config)
    }

    func health(for id: ToolID) -> ToolHealth {
        switch id {
        case .cloudSync: return cloudSync.health
        case .power: return power.health
        case .upgrade: return upgrade.health
        case .cleaner: return cleaner.health
        }
    }

    var pinnedMenuBarTools: [ToolID] {
        ToolID.allCases.filter { isShownInMenuBar($0) }
    }

    func shutdown() {
        cloudSync.stopWatching()
        power.releaseAssertions()
    }
}

enum SidebarItem: Hashable, Identifiable {
    case overview
    case tool(ToolID)
    case activity
    case settings

    var id: String {
        switch self {
        case .overview: return "overview"
        case .tool(let tool): return "tool.\(tool.rawValue)"
        case .activity: return "activity"
        case .settings: return "settings"
        }
    }
}
