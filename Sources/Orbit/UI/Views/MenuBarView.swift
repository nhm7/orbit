import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var store: OrbitStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 7) {
                    Image(nsImage: OrbitMenuBarIcon.image(active: store.hasAnyActiveTool))
                        .frame(width: 16, height: 16)
                    Text("Orbit")
                        .font(.headline)
                }
                Spacer()
                if !store.pinnedMenuBarTools.isEmpty {
                    Text("\(store.pinnedMenuBarTools.count) shown")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)

            if store.pinnedMenuBarTools.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No tools selected for quick access")
                        .font(.subheadline.weight(.medium))
                    Text("Pick the tools you want right here inside Orbit's menu bar popover.")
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
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit Orbit")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Stops Keep Awake, Cloud Sync, and scheduled checks")
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 332)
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
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            quickActionButton

            Toggle("", isOn: Binding(
                get: { store.isEnabled(tool) },
                set: { store.setEnabled($0, for: tool) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .accessibilityLabel("Enable \(tool.title)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private var statusDetail: String {
        guard store.isEnabled(tool) else { return "Off" }
        switch tool {
        case .cloudSync:
            return store.cloudSync.lastSummary?.compactDescription ?? store.cloudSync.health.label
        case .power:
            return store.power.health.label
        case .upgrade:
            let count = store.upgrade.items.filter { if case .eligible = $0.status { return true }; return false }.count
            return count > 0 ? "\(count) ready to update" : store.upgrade.health.label
        case .cleaner:
            let bytes = store.cleaner.totalReclaimableBytes
            if store.cleaner.lastActionWasClean && bytes == 0 && store.cleaner.lastCleanedBytes > 0 {
                return "Cleaned \(ByteCountFormatter.string(fromByteCount: store.cleaner.lastCleanedBytes, countStyle: .file))"
            }
            return bytes > 0
                ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " ready"
                : store.cleaner.health.label
        }
    }

    @ViewBuilder
    private var quickActionButton: some View {
        let busy = store.health(for: tool).isBusy
        switch tool {
        case .cloudSync:
            Button {
                Task { await store.cloudSync.syncNow() }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(busy)
            .help("Sync Now")
            .accessibilityLabel("Sync Cloud folders now")
        case .upgrade:
            Button {
                Task { await store.upgrade.checkForUpdates() }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.down.circle").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(busy)
            .help("Check for Updates")
            .accessibilityLabel("Check for updates")
        case .cleaner:
            Button {
                Task { await store.cleaner.scan() }
            } label: {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "magnifyingglass").font(.caption)
                }
            }
            .buttonStyle(.borderless)
            .disabled(busy)
            .help("Scan Unused Caches")
            .accessibilityLabel("Scan unused caches")
        case .power:
            EmptyView()
        }
    }
}
