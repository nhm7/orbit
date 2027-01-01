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
                .help("Stops Keep Awake, Cloud Sync, Upgrades, and Cleaner. Permanent 24×7 macOS power settings stay active.")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 360)
    }

    private func openMainWindow(tab: SidebarItem? = nil) {
        store.requestOpenMainWindow(tab: tab)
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
                            .lineLimit(2)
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
                    set: { store.setEnabled($0, for: tool) }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("\(tool.title): \(tool.activationLabel)")
                .help(store.isEnabled(tool) ? "Turn off \(tool.activationLabel.lowercased())" : "Turn on \(tool.activationLabel.lowercased())")
                if tool != .power {
                    Text(store.isEnabled(tool) ? "Auto" : "Manual")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshICloudReady()
        }
    }

    private func refreshICloudReady() {
        guard tool == .cloudSync else { return }
        let path = store.config.cloudSync.iCloudDrivePath
        guard !path.isEmpty else {
            iCloudReady = false
            return
        }
        Task {
            let exists = await Task.detached(priority: .utility) {
                CloudSyncService.isValidDirectory(atPath: path)
            }.value
            if store.config.cloudSync.iCloudDrivePath == path {
                iCloudReady = exists
            }
        }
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
            if let summary = store.cloudSync.lastSummary,
               summary.abortedMessage != nil || summary.errors > 0 {
                return summary.compactDescription
            }
            if !store.isEnabled(tool) {
                switch rawHealth {
                case .warning(let msg), .error(let msg): return msg
                default: return "Off"
                }
            }
            if case .warning(let msg) = rawHealth { return msg }
            if case .error(let msg) = rawHealth { return msg }
            if let summary = store.cloudSync.lastSummary {
                return summary.compactDescription
            }
            return rawHealth.label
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
            return ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: "Off", fallbackWhenEmpty: "No old files found")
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
                store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
                Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: store.config.cloudSync.dryRun ? "eye" : "arrow.clockwise").font(.caption)
                }
            }
            .buttonStyle(.borderless)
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
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
            }
            .buttonStyle(.borderless)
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
                    Image(systemName: "magnifyingglass").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(disabledReason != nil)
            .help(disabledReason ?? "Scan Unused Caches")
            .accessibilityLabel(busy ? "Scanning unused caches" : "Scan unused caches")
            .accessibilityHint(disabledReason ?? "")
        case .power:
            EmptyView()
        }
    }
}
