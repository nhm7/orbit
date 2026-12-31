import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var store: OrbitStore
    @Environment(\.openWindow) private var openWindow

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
                    openMainWindow(tab: .settings)
                } label: {
                    Image(systemName: "gearshape")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Settings")
                .accessibilityLabel("Settings")

                Divider()
                    .frame(height: 14)

                Button {
                    if store.hasAnyBusyTool || store.power.isAsserting {
                        confirmQuit()
                    } else {
                        NSApp.terminate(nil)
                    }
                } label: {
                    Text("Quit Orbit")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Stops Keep Awake, Cloud Sync, Upgrades, and Cleaner. Permanent 24×7 macOS power settings stay active.")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 344)
    }

    private func confirmQuit() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = store.hasAnyBusyTool
            ? "Quit Orbit while a tool is running?"
            : "Quit Orbit while Keep Awake is active?"
        alert.informativeText = store.power.isAsserting
            ? "Quitting stops Keep Awake immediately (permanent 24×7 power settings stay active)\(store.hasAnyBusyTool ? " and interrupts the task currently in progress" : "")."
            : "Quitting now will interrupt the sync, update check, or cleanup currently in progress."
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSApp.terminate(nil)
        }
    }

    private func openMainWindow(tab: SidebarItem? = nil) {
        if let tab {
            store.selectedSidebarItem = tab
        }
        openWindow(id: "main")
        NSApp.activate()
    }
}

private struct MenuBarToolRow: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var iCloudReady = false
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
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(tool.title) in the main window")

            Spacer(minLength: 4)

            quickActionButton

            Toggle("", isOn: Binding(
                get: { store.isEnabled(tool) },
                set: { store.setEnabled($0, for: tool) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .accessibilityLabel("\(tool.title): \(tool.activationLabel)")
            .help(tool.activationLabel)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .onAppear {
            refreshICloudReady()
        }
        .onChange(of: store.config.cloudSync.iCloudDrivePath) { _, _ in
            refreshICloudReady()
        }
    }

    private func refreshICloudReady() {
        guard tool == .cloudSync else { return }
        let path = store.config.cloudSync.iCloudDrivePath
        iCloudReady = !path.isEmpty && FileManager.default.fileExists(atPath: path)
    }

    private var statusColor: Color {
        switch store.serviceHealth(for: tool) {
        case .warning: return OrbitTheme.statusAmber
        case .error: return OrbitTheme.alertCoral
        default: return .secondary
        }
    }

    private var statusDetail: String {
        let rawHealth = store.serviceHealth(for: tool)
        if !store.isEnabled(tool) {
            switch rawHealth {
            case .working(let msg):
                return msg
            case .warning(let msg), .error(let msg):
                if tool != .cleaner && tool != .upgrade {
                    return msg
                }
            default:
                break
            }
        }

        switch tool {
        case .cloudSync:
            if rawHealth.isBusy { return rawHealth.label }
            guard store.isEnabled(tool) else { return "Off" }
            if case .warning(let msg) = rawHealth { return msg }
            if case .error(let msg) = rawHealth { return msg }
            if let summary = store.cloudSync.lastSummary {
                return summary.compactDescription
            }
            return rawHealth.label
        case .power:
            return store.isEnabled(tool) ? rawHealth.label : "Off"
        case .upgrade:
            if rawHealth.isBusy { return rawHealth.label }
            let count = store.upgrade.enabledItems.filter { if case .eligible = $0.status { return true }; return false }.count
            if case .warning(let msg) = rawHealth {
                return count > 0 ? "\(count) ready · \(msg)" : msg
            }
            if case .error(let msg) = rawHealth { return msg }
            if count > 0 { return "\(count) ready to update" }
            if store.config.upgrade.checkMacOSUpdates, let macLabel = store.upgrade.pendingMacOSUpdateLabel {
                let downloaded = store.config.upgrade.lastDownloadedMacOSUpdateLabel == macLabel ? " · downloaded" : ""
                return "macOS update available\(downloaded)"
            }
            return store.isEnabled(tool) ? rawHealth.label : "Off"
        case .cleaner:
            return ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: "Off")
        }
    }

    private var hasEnabledUpgradeSource: Bool {
        let enabled = store.config.upgrade.enabledSourceIDs
        return store.upgrade.installedSources.contains { enabled.contains($0.rawValue) }
    }

    private var hasEnabledCleanerTarget: Bool {
        store.cleaner.availableTargets.contains { store.config.cleaner.isTargetEnabled($0) }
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
                    : (!iCloudReady ? "Choose an iCloud Drive folder first" : nil))
            Button {
                Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? (store.config.cloudSync.dryRun ? "Test Sync Now" : "Sync Now"))
            .accessibilityLabel(busy ? "Syncing cloud folders" : (store.config.cloudSync.dryRun ? "Test cloud sync now" : "Sync Cloud folders now"))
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
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? "Check for Updates")
            .accessibilityLabel(busy ? "Checking for updates" : "Check for updates")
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
                    Image(systemName: "magnifyingglass").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? "Scan Unused Caches")
            .accessibilityLabel(busy ? "Scanning unused caches" : "Scan unused caches")
        case .power:
            EmptyView()
        }
    }
}
