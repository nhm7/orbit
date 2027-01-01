import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var store: OrbitStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 7) {
                    Image(nsImage: OrbitMenuBarIcon.image(active: store.hasAnyActiveTool, needsAttention: store.needsAttention))
                        .frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text("Orbit")
                        .font(.headline)
                }
                Spacer()
            }
            .padding(.horizontal, 4)

            if store.configReadOnlyMessage != nil {
                Button {
                    openMainWindow(tab: .settings)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.trianglebadge.exclamationmark")
                            .foregroundStyle(OrbitTheme.statusAmber)
                            .accessibilityHidden(true)
                        Text("Settings are read-only — changes won't be saved.")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(OrbitTheme.statusAmber)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(OrbitTheme.statusAmber.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Settings to view details")
            }

            if store.pinnedMenuBarTools.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No tools selected for quick access")
                        .font(.subheadline.weight(.medium))
                    Text("Choose which tools appear in this menu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Choose Tools…") {
                        openMainWindow(tab: .settings)
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            } else {
                VStack(spacing: 8) {
                    ForEach(store.pinnedMenuBarTools) { tool in
                        MenuBarToolRow(tool: tool) {
                            openMainWindow(tab: .tool(tool))
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 12) {
                Button {
                    openMainWindow()
                } label: {
                    Label("Open Orbit", systemImage: "macwindow")
                }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.medium))

                Spacer()

                Button {
                    store.requestOpenMainWindow(tab: .settings)
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings")

                Divider()
                    .frame(height: 14)

                Button {
                    DispatchQueue.main.async {
                        NSApp.terminate(nil)
                    }
                } label: {
                    Text("Quit Orbit")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Stops Keep Awake, Cloud Sync, Upgrades, and Cleaner. Any 24×7 macOS power settings you enabled stay active.")
                .accessibilityHint("Stops Keep Awake, Cloud Sync, Upgrades, and Cleaner. Any 24×7 macOS power settings you enabled stay active.")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 400)
    }

    private func openMainWindow(tab: SidebarItem? = nil) {
        store.requestOpenMainWindow(tab: tab)
    }
}

private struct MenuBarToolRow: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 28)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(statusDetail)
                            .font(.caption2)
                            .foregroundStyle(statusColor)
                            .lineLimit(3)
                            .help(statusDetail)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(tool.title) in the main window")

            Spacer(minLength: 4)

            quickActionButton

            VStack(alignment: .trailing, spacing: 1) {
                Toggle("", isOn: Binding(
                    get: { store.isEnabled(tool) },
                    set: { newValue in
                        if newValue && tool == .cloudSync && !store.config.cloudSync.dryRun && store.cloudSync.auth.isSignedIn && store.cloudSync.iCloudFolderValid {
                            store.requestOpenMainWindow(tab: .tool(.cloudSync))
                        } else if newValue && tool == .cleaner && !store.config.cleaner.moveToTrash {
                            store.requestOpenMainWindow(tab: .tool(.cleaner))
                        } else if newValue && tool == .upgrade && store.config.upgrade.autoUpgradeEnabled && store.config.upgrade.cooldownHours < 1 {
                            store.requestOpenMainWindow(tab: .tool(.upgrade))
                        } else {
                            store.setEnabled(newValue, for: tool)
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("\(tool.title): \(tool.activationLabel)")
                .accessibilityHint(toggleHelp)
                .help(toggleHelp)
                Text(tool == .power ? (store.isEnabled(.power) ? "On" : "Off") : (store.isEnabled(tool) ? "Auto" : "Off"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .onAppear {
            if tool == .cloudSync {
                store.cloudSync.refreshICloudFolderValidity(path: store.config.cloudSync.iCloudDrivePath)
            }
        }
        .onChange(of: store.config.cloudSync.iCloudDrivePath) { _, newPath in
            if tool == .cloudSync {
                store.cloudSync.refreshICloudFolderValidity(path: newPath)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if tool == .cloudSync {
                store.cloudSync.refreshICloudFolderValidity(path: store.config.cloudSync.iCloudDrivePath)
            }
        }
    }

    private var toggleHelp: String {
        if !store.isEnabled(tool) && tool == .cloudSync && !store.config.cloudSync.dryRun && store.cloudSync.auth.isSignedIn && store.cloudSync.iCloudFolderValid {
            return "Opens Cloud Sync so you can confirm starting live sync"
        }
        if !store.isEnabled(tool) && tool == .cleaner && !store.config.cleaner.moveToTrash {
            return "Opens Cleaner so you can confirm automatic permanent deletion"
        }
        if !store.isEnabled(tool) && tool == .upgrade && store.config.upgrade.autoUpgradeEnabled && store.config.upgrade.cooldownHours < 1 {
            return "Opens Upgrades so you can confirm automatic installs with no waiting period"
        }
        return store.isEnabled(tool) ? "Turn off \(tool.activationLabel.lowercased())" : "Turn on \(tool.activationLabel.lowercased())"
    }

    private var statusColor: Color {
        switch store.health(for: tool) {
        case .warning: return OrbitTheme.statusAmber
        case .error: return OrbitTheme.alertCoral
        default: return .secondary
        }
    }

    private var statusDetail: String {
        let rawHealth = store.serviceHealth(for: tool)
        switch tool {
        case .cloudSync:
            if rawHealth.isBusy { return rawHealth.label }
            if case .warning(let msg) = rawHealth, msg == "Sign in needed" || msg == "Choose iCloud folder" {
                return msg
            }
            if let summary = store.cloudSync.lastSummary,
               summary.abortedMessage != nil || summary.errors > 0 {
                return summary.compactDescription
            }
            let currentDryRun = store.config.cloudSync.dryRun
            let mode = currentDryRun ? "Test mode" : "Live"
            if !store.isEnabled(tool) {
                switch rawHealth {
                case .warning(let msg), .error(let msg): return msg
                default:
                    if let summary = store.cloudSync.lastSummary {
                        return formattedCloudSyncSummary(summary, currentDryRun: currentDryRun, prefixWhenOff: true)
                    }
                    return "Off · \(mode)"
                }
            }
            if case .warning(let msg) = rawHealth { return msg }
            if case .error(let msg) = rawHealth { return msg }
            if let summary = store.cloudSync.lastSummary {
                return formattedCloudSyncSummary(summary, currentDryRun: currentDryRun, prefixWhenOff: false)
            }
            return currentDryRun ? rawHealth.label : "Live · \(rawHealth.label)"
        case .power:
            guard store.isEnabled(tool) else {
                switch rawHealth {
                case .warning(let msg), .error(let msg): return msg
                default: return "Off"
                }
            }
            if let until = store.power.activeUntil, until > Date() {
                return "\(rawHealth.label) · until \(until.formatted(date: .omitted, time: .shortened))"
            }
            return rawHealth.label
        case .upgrade:
            return ToolSummaryFormatter.upgradeSummary(store: store, compact: true, fallback: "Off")
        case .cleaner:
            let base = ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: "Off", fallbackWhenEmpty: "No old files found")
            if !store.config.cleaner.moveToTrash && !rawHealth.isBusy {
                return "\(base) · Deletes permanently"
            }
            return base
        }
    }

    private func formattedCloudSyncSummary(_ summary: SyncSummary, currentDryRun: Bool, prefixWhenOff: Bool) -> String {
        let modePrefix = prefixWhenOff ? "Off · " : ""
        if summary.wasDryRun == currentDryRun {
            if summary.wasDryRun {
                return "\(modePrefix)\(summary.compactDescription)"
            }
            return "\(modePrefix)Live · \(summary.compactDescription)"
        }
        // User switched Test/Live mode after the last run; clarify which mode produced the summary.
        let body = summary.wasDryRun
            ? summary.compactDescription
            : "Last live sync: \(summary.compactDescription)"
        let currentMode = currentDryRun ? "Test mode" : "Live"
        return "\(modePrefix)\(currentMode) · \(body)"
    }

    private var hasEnabledUpgradeSource: Bool {
        let enabled = store.config.upgrade.enabledSourceIDs
        return store.upgrade.installedSources.contains { enabled.contains($0.rawValue) }
    }

    private var hasEnabledCleanerTarget: Bool {
        store.cleaner.availableTargets.contains { store.config.cleaner.isTargetEnabled($0) }
    }

    private static let powerPresets: [(label: String, minutes: Int)] = [
        ("Until turned off", 0),
        ("30 min", 30),
        ("1 hour", 60),
        ("2 hours", 120),
        ("4 hours", 240),
        ("8 hours", 480)
    ]

    private var currentPowerPresetLabel: String {
        guard store.isEnabled(.power) else { return "Off" }
        let minutes = store.config.power.durationMinutes
        if let match = Self.powerPresets.first(where: { $0.minutes == minutes }) {
            return match.label
        }
        return "\(minutes) min"
    }

    @ViewBuilder
    private var quickActionButton: some View {
        let busy = store.isBusy(for: tool)
        switch tool {
        case .cloudSync:
            let disabledReason: String? = busy
                ? "Sync is already running"
                : (!store.cloudSync.auth.isSignedIn
                    ? "Sign in to Google Drive first"
                    : (!store.cloudSync.iCloudFolderValid ? "Choose an iCloud Drive folder first" : nil))
            Button {
                store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
                Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text(store.config.cloudSync.dryRun ? "Test" : "Sync")
                        .font(.caption2.weight(.medium))
                }
            }
            .controlSize(.small)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? (store.config.cloudSync.dryRun ? "Test Sync Now" : "Sync Now"))
            .accessibilityLabel(busy ? "Syncing cloud folders" : (store.config.cloudSync.dryRun ? "Test cloud sync now" : "Sync cloud folders now"))
            .accessibilityHint(disabledReason ?? "")
        case .upgrade:
            let disabledReason: String? = busy
                ? "Update check is already running"
                : (!hasEnabledUpgradeSource ? "Select at least one update source first" : nil)
            Button {
                Task { await store.upgrade.checkForUpdates(config: store.config.upgrade) }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("Check")
                        .font(.caption2.weight(.medium))
                }
            }
            .controlSize(.small)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? "Check for Updates")
            .accessibilityLabel(busy ? "Checking for updates" : "Check for updates")
            .accessibilityHint(disabledReason ?? "")
        case .cleaner:
            let disabledReason: String? = busy
                ? "Cleaner is already running"
                : (!hasEnabledCleanerTarget ? "Select at least one supported cache target first" : nil)
            Button {
                Task { await store.cleaner.scan(config: store.config.cleaner) }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("Scan")
                        .font(.caption2.weight(.medium))
                }
            }
            .controlSize(.small)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? "Scan Unused Caches")
            .accessibilityLabel(busy ? "Scanning unused caches" : "Scan unused caches")
            .accessibilityHint(disabledReason ?? "")
        case .power:
            Menu {
                ForEach(Self.powerPresets, id: \.minutes) { preset in
                    Button {
                        store.config.power.durationMinutes = preset.minutes
                        var prefs = store.preferences(for: .power)
                        prefs.enabled = true
                        store.config.setPreferences(prefs, for: .power)
                        store.saveAndApply(.power)
                    } label: {
                        if store.isEnabled(.power) && store.config.power.durationMinutes == preset.minutes {
                            Label(preset.label, systemImage: "checkmark")
                        } else {
                            Text(preset.label)
                        }
                    }
                }
            } label: {
                Text("Timer")
                    .font(.caption2.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help("Start Keep Awake for a set duration")
            .accessibilityLabel("Keep Awake duration presets")
            .accessibilityValue(currentPowerPresetLabel)
        }
    }
}
