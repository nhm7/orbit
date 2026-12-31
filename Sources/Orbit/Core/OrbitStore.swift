import SwiftUI
import Combine
import AppKit

@MainActor
final class OrbitStore: ObservableObject {
    @Published var config: OrbitConfig
    @Published var selectedSidebarItem: SidebarItem = .overview
    @Published var isOnACPower: Bool = EnergyScheduler.isOnACPower()

    let cloudSync = CloudSyncService()
    let power = PowerManager()
    let upgrade = UpgradeService()
    let cleaner = CleanerService()
    let logger = OrbitLogger.shared

    private var cancellables: Set<AnyCancellable> = []

    init() {
        self.config = ConfigStore.load()

        // Forward nested ObservableObject updates so every SwiftUI view and MenuBarExtra stays live.
        let forward: () -> Void = { [weak self] in
            self?.objectWillChange.send()
        }
        cloudSync.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        power.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        upgrade.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        cleaner.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        logger.objectWillChange.sink { _ in forward() }.store(in: &cancellables)

        power.onTimerExpired = { [weak self] in
            guard let self else { return }
            var prefs = self.preferences(for: .power)
            prefs.enabled = false
            self.config.setPreferences(prefs, for: .power)
            ConfigStore.save(self.config)
        }

        upgrade.onMacOSUpdateSeenChange = { [weak self] label, firstSeen in
            guard let self else { return }
            self.config.upgrade.firstSeenMacOSUpdateLabel = label
            self.config.upgrade.firstSeenMacOSUpdate = firstSeen
            ConfigStore.save(self.config)
        }

        upgrade.notificationsEnabledProvider = { [weak self] in
            self?.config.notificationsEnabled ?? false
        }

        if config.notificationsEnabled {
            NotificationService.shared.requestAuthorizationIfNeeded()
        }

        applyAllServices()

        Task {
            await upgrade.detectInstalledSources()
            await cleaner.detectAvailableTargets()
        }
    }

    func refreshPowerSource() {
        isOnACPower = EnergyScheduler.isOnACPower()
    }

    func updateDockIconVisibility(windowOpen: Bool) {
        let shouldShow = windowOpen && config.showDockIconWhenWindowOpen
        let policy: NSApplication.ActivationPolicy = shouldShow ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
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
        guard isEnabled(id) else { return .off }
        switch id {
        case .cloudSync: return cloudSync.health
        case .power: return power.health
        case .upgrade: return upgrade.health
        case .cleaner: return cleaner.health
        }
    }

    var hasAnyActiveTool: Bool {
        ToolID.allCases.contains { isEnabled($0) }
    }

    var pinnedMenuBarTools: [ToolID] {
        ToolID.allCases.filter { isShownInMenuBar($0) }
    }

    func shutdown() {
        cloudSync.stop()
        power.stop()
        upgrade.stop()
        cleaner.stop()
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

    var navigationTitle: String {
        switch self {
        case .overview: return "Overview"
        case .tool(let tool): return tool.title
        case .activity: return "Activity Log"
        case .settings: return "Settings"
        }
    }
}
