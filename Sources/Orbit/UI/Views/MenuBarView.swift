import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var store: OrbitStore
    @Environment(\.openWindow) private var openWindow
    @State private var showQuitConfirm = false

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
                        showQuitConfirm = true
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
        .frame(width: 332)
        .confirmationDialog(
            store.hasAnyBusyTool ? "Quit Orbit while a tool is running?" : "Quit Orbit while Keep Awake is active?",
            isPresented: $showQuitConfirm,
            titleVisibility: .visible
        ) {
            Button("Quit Anyway", role: .destructive) {
                NSApp.terminate(nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(store.power.isAsserting
                 ? "Quitting stops Keep Awake immediately (permanent 24×7 power settings stay active)\(store.hasAnyBusyTool ? " and interrupts the task currently in progress" : "")."
                 : "Quitting now will interrupt the sync, update check, or cleanup currently in progress.")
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
            if let summary = store.cloudSync.lastSummary {
                return summary.compactDescription
            }
            return rawHealth.label
        case .power:
            return store.isEnabled(tool) ? rawHealth.label : "Off"
        case .upgrade:
            if rawHealth.isBusy { return rawHealth.label }
            let count = store.upgrade.enabledItems.filter { if case .eligible = $0.status { return true }; return false }.count
            if count > 0 { return "\(count) ready to update" }
            if case .warning(let msg) = rawHealth { return msg }
            if case .error(let msg) = rawHealth { return msg }
            return store.isEnabled(tool) ? rawHealth.label : "Off"
        case .cleaner:
            if rawHealth.isBusy { return rawHealth.label }
            if store.cleaner.lastRunWasCancelled {
                return store.cleaner.lastActionWasClean ? "Cleanup cancelled; some files may have been removed." : "Scan cancelled."
            }
            if store.cleaner.lastActionWasClean {
                if store.cleaner.lastCleanedBytes > 0 {
                    let verb = store.cleaner.lastCleanedMovedToTrash == true ? "Moved to Trash" : "Cleaned"
                    return "\(verb) \(ByteCountFormatter.string(fromByteCount: store.cleaner.lastCleanedBytes, countStyle: .file))"
                }
                let errorCount = store.cleaner.reports.reduce(0) { $0 + $1.errorCount }
                return errorCount > 0 ? "Some files couldn't be removed." : "Scan again to check for old files."
            }
            let selected = Set(store.cleaner.availableTargets.filter { store.config.cleaner.isTargetEnabled($0) })
            guard store.cleaner.lastScannedMinDays == store.config.cleaner.minUnusedDays,
                  store.cleaner.lastScannedTargets == selected else { return "Scan to check for old files." }
            let bytes = store.cleaner.reports
                .filter { store.config.cleaner.isTargetEnabled($0.id) }
                .reduce(Int64(0)) { $0 + $1.remainingBytes }
            if bytes > 0 {
                return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " ready"
            }
            return store.isEnabled(tool) ? rawHealth.label : "Off"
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
            let iCloudReady = !store.config.cloudSync.iCloudDrivePath.isEmpty
                && FileManager.default.fileExists(atPath: store.config.cloudSync.iCloudDrivePath)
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
            .disabled(busy || !store.cloudSync.auth.isSignedIn || !iCloudReady)
            .help(store.config.cloudSync.dryRun ? "Test Sync Now" : "Sync Now")
            .accessibilityLabel(busy ? "Syncing cloud folders" : (store.config.cloudSync.dryRun ? "Test cloud sync now" : "Sync Cloud folders now"))
        case .upgrade:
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
            .disabled(busy || !hasEnabledUpgradeSource)
            .help("Check for Updates")
            .accessibilityLabel(busy ? "Checking for updates" : "Check for updates")
        case .cleaner:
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
            .disabled(busy || !hasEnabledCleanerTarget)
            .help("Scan Unused Caches")
            .accessibilityLabel(busy ? "Scanning unused caches" : "Scan unused caches")
        case .power:
            EmptyView()
        }
    }
}
