import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject private var store: OrbitStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: "circle.dashed.inset.filled")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OrbitTheme.orbitAccent)
                    Text("Orbit")
                        .font(.headline)
                }
                Spacer()
                Text(store.pinnedMenuBarTools.isEmpty ? "Minimal" : "\(store.pinnedMenuBarTools.count) pinned")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            if store.pinnedMenuBarTools.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No tools pinned to Menu Bar")
                        .font(.subheadline.weight(.medium))
                    Text("Pin quick-access tools from Settings or any tool page.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            } else {
                VStack(spacing: 8) {
                    ForEach(store.pinnedMenuBarTools) { tool in
                        MenuBarToolRow(tool: tool)
                    }
                }
            }

            Divider()

            HStack {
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

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 296)
    }

    private func openMainWindow(tab: SidebarItem? = nil) {
        if let tab {
            store.selectedSidebarItem = tab
        }
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}

private struct MenuBarToolRow: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID

    var body: some View {
        HStack(spacing: 10) {
            ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(tool.title)
                    .font(.subheadline.weight(.medium))
                Text(statusDetail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            quickActionButton

            Toggle("", isOn: Binding(
                get: { store.isEnabled(tool) },
                set: { store.setEnabled($0, for: tool) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    private var statusDetail: String {
        switch tool {
        case .cloudSync:
            return store.cloudSync.lastSummary?.compactDescription ?? store.cloudSync.health.label
        case .power:
            return store.power.isAsserting ? store.config.power.preset.title : "Off"
        case .upgrade:
            let count = store.upgrade.items.filter { if case .eligible = $0.status { return true }; return false }.count
            return count > 0 ? "\(count) ready" : store.upgrade.health.label
        case .cleaner:
            let bytes = store.cleaner.totalReclaimableBytes
            return bytes > 0
                ? ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + " ready"
                : store.cleaner.health.label
        }
    }

    @ViewBuilder
    private var quickActionButton: some View {
        switch tool {
        case .cloudSync:
            Button {
                Task { await store.cloudSync.syncNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Sync Now")
        case .upgrade:
            Button {
                Task { await store.upgrade.checkForUpdates() }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Check Updates")
        case .cleaner:
            Button {
                Task { await store.cleaner.scan() }
            } label: {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Scan Caches")
        case .power:
            EmptyView()
        }
    }
}
