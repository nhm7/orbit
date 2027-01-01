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

    private var cancellables: Set<AnyCancellable> = []
    private var powerSourceMonitor: PowerSourceMonitor?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    init() {
        self.config = ConfigStore.load()

        // Forward nested ObservableObject updates so every SwiftUI view and MenuBarExtra stays live.
        let forward: () -> Void = { [weak self] in
            self?.objectWillChange.send()
        }
        cloudSync.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        cloudSync.auth.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        power.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        upgrade.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        cleaner.objectWillChange.sink { _ in forward() }.store(in: &cancellables)

        cloudSync.onChangePageTokenUpdate = { [weak self] token in
            guard let self, self.config.cloudSync.lastChangePageToken != token else { return }
            self.config.cloudSync.lastChangePageToken = token
            ConfigStore.save(self.config)
        }

        power.onTimerExpired = { [weak self] in
            guard let self else { return }
            var prefs = self.preferences(for: .power)
            prefs.enabled = false
            self.config.setPreferences(prefs, for: .power)
            self.config.power.activeUntil = nil
            ConfigStore.save(self.config)
        }

        power.onActiveUntilChanged = { [weak self] deadline in
            guard let self, self.config.power.activeUntil != deadline else { return }
            self.config.power.activeUntil = deadline
            ConfigStore.save(self.config)
        }

        power.onConfigPersist = { [weak self] updated in
            guard let self, self.config.power != updated else { return }
            self.config.power = updated
            ConfigStore.save(self.config)
        }

        upgrade.onConfigPersist = { [weak self] updated in
            guard let self, self.config.upgrade != updated else { return }
            self.config.upgrade = updated
            ConfigStore.save(self.config)
        }

        upgrade.notificationsEnabledProvider = { [weak self] in
            self?.config.notificationsEnabled ?? false
        }

        NotificationService.shared.onOpenSoftwareUpdate = { [weak self] in
            guard let self else { return }
            self.selectedSidebarItem = .tool(.upgrade)
            if let openMain = self.onOpenMainWindow {
                openMain()
            }
            self.upgrade.openMacOSSoftwareUpdateSettings()
        }

        powerSourceMonitor = PowerSourceMonitor { [weak self] isAC in
            guard let self, self.isOnACPower != isAC else { return }
            self.isOnACPower = isAC
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPowerSource()
            }
        }

        if config.notificationsEnabled {
            NotificationService.shared.requestAuthorizationIfNeeded()
        }

        applyAllServices(preservePowerDeadline: true)

        Task {
            await upgrade.detectInstalledSources()
            await cleaner.detectAvailableTargets()
        }
    }

    var onOpenMainWindow: (() -> Void)?

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func refreshPowerSource() {
        let current = EnergyScheduler.isOnACPower()
        if isOnACPower != current {
            isOnACPower = current
        }
    }

    func updateDockIconVisibility(windowOpen: Bool) {
        let shouldShow = windowOpen && config.showDockIconWhenWindowOpen
        let policy: NSApplication.ActivationPolicy = shouldShow ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    func saveAndApply(_ tool: ToolID? = nil, preservePowerDeadline: Bool = false) {
        ConfigStore.save(config)
        if let tool {
            applyService(tool, preservePowerDeadline: preservePowerDeadline)
        } else {
            applyAllServices(preservePowerDeadline: preservePowerDeadline)
        }
    }

    func applyAllServices(preservePowerDeadline: Bool = false) {
        for id in ToolID.allCases {
            applyService(id, preservePowerDeadline: preservePowerDeadline)
        }
    }

    func applyService(_ id: ToolID, preservePowerDeadline: Bool = false) {
        let prefs = preferences(for: id)
        switch id {
        case .cloudSync:
            cloudSync.apply(enabled: prefs.enabled, config: config.cloudSync)
        case .power:
            power.apply(enabled: prefs.enabled, config: config.power, preserveExistingDeadline: preservePowerDeadline)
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

    /// Raw service health, including manual runs triggered while automatic mode is Off.
    func serviceHealth(for id: ToolID) -> ToolHealth {
        switch id {
        case .cloudSync: return cloudSync.health
        case .power: return power.health
        case .upgrade: return upgrade.health
        case .cleaner: return cleaner.health
        }
    }

    func isBusy(for id: ToolID) -> Bool {
        serviceHealth(for: id).isBusy
    }

    func health(for id: ToolID) -> ToolHealth {
        let raw = serviceHealth(for: id)
        if isEnabled(id) { return raw }
        switch raw {
        case .working, .warning, .error:
            return raw
        case .off, .idle, .active:
            return .off
        }
    }

    var needsAttention: Bool {
        ToolID.allCases.contains {
            switch health(for: $0) {
            case .warning, .error: return true
            default: return false
            }
        }
    }

    var hasAnyActiveTool: Bool {
        ToolID.allCases.contains { id in
            switch id {
            case .power: return isEnabled(.power) && power.isAsserting
            case .cloudSync: return isEnabled(.cloudSync) && cloudSync.isWatching
            case .upgrade, .cleaner: return isEnabled(id)
            }
        }
    }

    var hasAnyBusyTool: Bool {
        ToolID.allCases.contains { isBusy(for: $0) }
    }

    var pinnedMenuBarTools: [ToolID] {
        ToolID.allCases.filter { isShownInMenuBar($0) }
    }

    /// Shared warning text for quitting via menu bar, Cmd-Q, or the Dock.
    func quitConfirmationMessage() -> String? {
        let busyTools = ToolID.allCases.filter { isBusy(for: $0) }.map(\.title)
        guard !busyTools.isEmpty || power.isAsserting else { return nil }
        var reasons: [String] = []
        if !busyTools.isEmpty {
            reasons.append("\(busyTools.joined(separator: ", ")) \(busyTools.count == 1 ? "is" : "are") currently running")
        }
        if power.isAsserting {
            reasons.append("Keep Awake is active")
        }
        let pronoun = (reasons.count > 1 || busyTools.count > 1) ? "them" : "it"
        return reasons.joined(separator: " and ") + ". Quitting stops \(pronoun)."
    }

    func shutdown() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        powerSourceMonitor?.stop()
        powerSourceMonitor = nil
        cloudSync.stop()
        power.stop()
        upgrade.stop()
        cleaner.stop()
        ProcessRunner.terminateAllActive()
        OrbitLogger.shared.flush()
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
