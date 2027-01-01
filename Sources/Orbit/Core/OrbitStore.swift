import SwiftUI
import Combine
import AppKit

@MainActor
final class OrbitStore: ObservableObject {
    @Published var config: OrbitConfig
    @Published var selectedSidebarItem: SidebarItem = .overview
    @Published var isOnACPower: Bool = EnergyScheduler.isOnACPower()
    @Published private(set) var configReadOnlyMessage: String?

    enum PendingConfirmation: Equatable {
        case enableLiveCloudSync
        case enablePermanentAutoCleanup
        case enableUpgradeAutoChecksNoWait
    }

    struct ActivityLogFilterRequest: Equatable {
        let id = UUID()
        let category: String?
    }

    // Lifted transient UI drafts & disclosures so tab switches never drop edits or progress.
    @Published var pendingConfirmation: PendingConfirmation?
    @Published var activityLogFilterRequest: ActivityLogFilterRequest?
    @Published var cloudSyncClientIDDraft: String = ""
    @Published var cloudSyncClientSecretDraft: String = ""
    @Published var cloudSyncAuthError: String?
    @Published var cloudSyncExclusionsDraft: String = ""
    @Published var cloudSyncExclusionsDirty: Bool = false
    @Published var cloudSyncDetectFeedback: String?
    @Published var cloudSyncShowMoreOptions: Bool = false
    @Published var cloudSyncShowOAuthSetup: Bool = false
    var cloudSyncDraftsLoaded: Bool = false
    @Published var powerShowPermanentSettings: Bool = false
    @Published var powerShowTerminalCommand: Bool = false
    @Published var cleanerShowMoreOptions: Bool = false
    @Published var upgradeShowMoreOptions: Bool = false
    @Published var deselectedUpgradeIDs: Set<String> = []

    let cloudSync = CloudSyncService()
    let power = PowerManager()
    let upgrade = UpgradeService()
    let cleaner = CleanerService()

    private var cancellables: Set<AnyCancellable> = []
    private var powerSourceMonitor: PowerSourceMonitor?
    private var startupTask: Task<Void, Never>?
    private var pendingOpenMainWindow = false
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    init() {
        self.config = ConfigStore.load()
        self.configReadOnlyMessage = ConfigStore.readOnlyMessage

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
            guard let self else { return false }
            if self.config.power == updated { return true }
            var candidate = self.config
            candidate.power = updated
            guard ConfigStore.save(candidate) else { return false }
            self.config = candidate
            return true
        }

        upgrade.onConfigPersist = { [weak self] updated in
            guard let self else { return false }
            if self.config.upgrade == updated { return true }
            var candidate = self.config
            candidate.upgrade = updated
            guard ConfigStore.save(candidate) else { return false }
            self.config = candidate
            return true
        }

        upgrade.onItemsUpdated = { [weak self] _, succeededSources in
            guard let self else { return }
            let validIDs = Set(self.upgrade.installableEligibleItems.map(\.id))
            self.deselectedUpgradeIDs = self.deselectedUpgradeIDs.filter { id in
                if validIDs.contains(id) { return true }
                guard let source = UpgradeService.source(forItemID: id) else { return false }
                return !succeededSources.contains(source)
            }
        }

        upgrade.notificationsEnabledProvider = { [weak self] in
            self?.config.notificationsEnabled ?? false
        }

        NotificationService.shared.onOpenSoftwareUpdate = { [weak self] in
            guard let self else { return }
            self.requestOpenMainWindow(tab: .tool(.upgrade))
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
            MainActor.assumeIsolated {
                self?.refreshPowerSource()
                self?.cloudSync.handleSystemWake()
            }
        }

        applyAllServices(preservePowerDeadline: true)

        startupTask = Task { [weak self] in
            guard let self else { return }
            await self.upgrade.detectInstalledSources()
            guard !Task.isCancelled else { return }
            await self.cleaner.detectAvailableTargets()
        }
    }

    var onOpenMainWindow: (() -> Void)? {
        didSet {
            if pendingOpenMainWindow, let open = onOpenMainWindow {
                pendingOpenMainWindow = false
                open()
            }
        }
    }

    func requestOpenMainWindow(tab: SidebarItem? = nil) {
        if let tab {
            selectedSidebarItem = tab
        }
        if let onOpenMainWindow {
            onOpenMainWindow()
        } else {
            pendingOpenMainWindow = true
        }
    }

    var canRefreshActiveTool: Bool {
        switch selectedSidebarItem {
        case .tool(.cloudSync):
            return !isBusy(for: .cloudSync) && cloudSync.auth.isSignedIn && cloudSync.iCloudFolderValid
        case .tool(.power):
            return true
        case .tool(.upgrade):
            let enabled = config.upgrade.enabledSourceIDs
            return !isBusy(for: .upgrade) && upgrade.installedSources.contains(where: { enabled.contains($0.rawValue) })
        case .tool(.cleaner):
            return !isBusy(for: .cleaner) && cleaner.availableTargets.contains(where: { config.cleaner.isTargetEnabled($0) })
        case .overview, .activity, .settings:
            return true
        }
    }

    func refreshActiveTool() {
        switch selectedSidebarItem {
        case .tool(.cloudSync):
            guard !isBusy(for: .cloudSync),
                  cloudSync.auth.isSignedIn,
                  cloudSync.iCloudFolderValid else { return }
            applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
            var previewConfig = config.cloudSync
            previewConfig.dryRun = true
            Task { await cloudSync.syncNow(overrideConfig: previewConfig) }
        case .tool(.power):
            refreshPowerSource()
            if powerShowPermanentSettings {
                Task { await power.refreshSystemPowerSnapshot() }
            }
        case .tool(.upgrade):
            guard !isBusy(for: .upgrade) else { return }
            let enabled = config.upgrade.enabledSourceIDs
            guard upgrade.installedSources.contains(where: { enabled.contains($0.rawValue) }) else { return }
            Task { await upgrade.checkForUpdates(config: config.upgrade) }
        case .tool(.cleaner):
            guard !isBusy(for: .cleaner),
                  cleaner.availableTargets.contains(where: { config.cleaner.isTargetEnabled($0) }) else { return }
            Task { await cleaner.scan(config: config.cleaner) }
        case .overview:
            refreshPowerSource()
        case .activity:
            OrbitLogger.shared.refreshLogFileExists()
        case .settings:
            NotificationService.shared.refreshAuthorizationStatus()
        }
    }

    @discardableResult
    private func commitCloudSyncExclusionsDraftIfDirty() -> Bool {
        guard cloudSyncExclusionsDirty else { return false }
        let parsed = cloudSyncExclusionsDraft
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let changed = (parsed != config.cloudSync.excludePatterns)
        config.cloudSync.excludePatterns = parsed
        cloudSyncExclusionsDirty = false
        cloudSyncExclusionsDraft = parsed
            .filter { !$0.contains("\r") && !$0.contains("\n") }
            .joined(separator: ", ")
        return changed
    }

    func applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: Bool = false) {
        guard commitCloudSyncExclusionsDraftIfDirty() else { return }
        ConfigStore.save(config)
        cloudSync.apply(enabled: isEnabled(.cloudSync), config: config.cloudSync, skipInitialSync: skipInitialSync)
    }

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
        if id == .cloudSync && enabled {
            _ = commitCloudSyncExclusionsDraftIfDirty()
        }
        if id == .upgrade && enabled && config.notificationsEnabled && config.upgrade.checkMacOSUpdates {
            NotificationService.shared.requestAuthorizationIfNeeded()
        }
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
            if isBusy(for: id) { return true }
            switch id {
            case .power: return isEnabled(.power) && power.isAsserting
            case .cloudSync: return isEnabled(.cloudSync) && cloudSync.isWatching
            case .upgrade, .cleaner: return isEnabled(id)
            }
        }
    }

    var pinnedMenuBarTools: [ToolID] {
        ToolID.allCases.filter { isShownInMenuBar($0) }
    }

    func openActivityLog(category: String?) {
        activityLogFilterRequest = ActivityLogFilterRequest(category: category)
        selectedSidebarItem = .activity
    }

    /// Shared warning text for quitting via menu bar, Cmd-Q, or the Dock.
    func quitConfirmationMessage() -> String? {
        var busyTools = ToolID.allCases.filter { isBusy(for: $0) }.map(\.title)
        if upgrade.isDownloadingMacOS && !busyTools.contains(ToolID.upgrade.title) {
            busyTools.append("macOS update download")
        }
        let applyingPower = power.isApplyingSystemProfile
        let signingIn = cloudSync.auth.isSigningIn
        guard !busyTools.isEmpty || power.isAsserting || applyingPower || signingIn else { return nil }
        var reasons: [String] = []
        if !busyTools.isEmpty {
            let formattedTools = ListFormatter.localizedString(byJoining: busyTools)
            reasons.append("\(formattedTools) \(busyTools.count == 1 ? "is" : "are") currently running")
        }
        if applyingPower {
            reasons.append("macOS 24×7 power settings are being updated")
        }
        if signingIn {
            reasons.append("Google Drive sign-in is in progress")
        }
        if power.isAsserting {
            reasons.append("Keep Awake is active")
        }
        let pronoun = (reasons.count > 1 || busyTools.count > 1) ? "them" : "it"
        let pmsetNote = power.isAsserting ? " Any 24×7 macOS power settings you enabled stay active." : ""
        return ListFormatter.localizedString(byJoining: reasons) + ". Quitting stops \(pronoun)." + pmsetNote
    }

    func shutdown() {
        startupTask?.cancel()
        startupTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        powerSourceMonitor?.stop()
        powerSourceMonitor = nil
        cloudSync.auth.cancelSignIn()
        cloudSync.stop()
        power.stop()
        upgrade.stop()
        cleaner.stop()
        ProcessRunner.terminateAllActiveAndWait()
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
