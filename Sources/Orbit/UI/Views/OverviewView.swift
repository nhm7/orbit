import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var store: OrbitStore

    private let columns = [
        GridItem(.adaptive(minimum: 240), spacing: 14)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Overview")
                        .font(.largeTitle.weight(.bold))
                    Text("Small tools that run quietly around your Mac. Click any card to configure it.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: store.isOnACPower ? "powerplug.fill" : "battery.50")
                        .foregroundStyle(store.isOnACPower ? OrbitTheme.statusGreen : OrbitTheme.statusAmber)
                    Text(store.isOnACPower ? "Plugged In" : "On Battery")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
                .help("Some scheduled tasks wait until your Mac is plugged in to save battery.")
                .accessibilityElement(children: .combine)
            }

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(ToolID.allCases) { tool in
                    OverviewToolCard(tool: tool)
                }
            }

            OrbitCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Orbit Menu Bar")
                            .font(.headline)
                        Text("\(store.pinnedMenuBarTools.count) of \(ToolID.allCases.count) tools shown in Orbit Menu Bar.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Customize…") {
                        store.selectedSidebarItem = .settings
                    }
                }
            }
        }
        .onAppear {
            store.refreshPowerSource()
        }
    }
}

private struct OverviewToolCard: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID
    @State private var isHovered = false

    private var summaryText: String {
        switch tool {
        case .cloudSync:
            if let summary = store.cloudSync.lastSummary,
               summary.abortedMessage != nil || summary.errors > 0 || summary.totalChanges > 0 {
                return summary.compactDescription
            }
            return tool.subtitle
        case .power:
            if store.power.isAsserting {
                return store.power.activeSummary
            }
            return tool.subtitle
        case .upgrade:
            if let macLabel = store.upgrade.pendingMacOSUpdateLabel {
                return "macOS update: \(macLabel)"
            }
            let ready = store.upgrade.items.filter { if case .eligible = $0.status { return true }; return false }.count
            if ready > 0 {
                return "\(ready) update\(ready == 1 ? "" : "s") ready to install."
            }
            return tool.subtitle
        case .cleaner:
            let bytes = store.cleaner.reports
                .filter { store.config.cleaner.isTargetEnabled($0.id) }
                .reduce(Int64(0)) { $0 + $1.eligibleBytes }
            if bytes > 0 {
                let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                return "\(formatted) of old files ready to clean."
            }
            return tool.subtitle
        }
    }

    var body: some View {
        OrbitCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button {
                        store.selectedSidebarItem = .tool(tool)
                    } label: {
                        ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(tool.title)")

                    Spacer()

                    Toggle(store.isEnabled(tool) ? "On" : "Off", isOn: Binding(
                        get: { store.isEnabled(tool) },
                        set: { store.setEnabled($0, for: tool) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Enable \(tool.title)")
                    .help(store.isEnabled(tool) ? "Turn off \(tool.title)" : "Turn on \(tool.title)")
                }

                Button {
                    store.selectedSidebarItem = .tool(tool)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tool.title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Text(summaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack {
                    StatusPill(health: store.health(for: tool))
                    Spacer()
                    Button {
                        store.setShowInMenuBar(!store.isShownInMenuBar(tool), for: tool)
                    } label: {
                        Image(systemName: store.isShownInMenuBar(tool) ? "menubar.rectangle" : "menubar.arrow.up.rectangle")
                            .font(.caption)
                            .foregroundStyle(store.isShownInMenuBar(tool) ? tool.accentColor : .secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help(store.isShownInMenuBar(tool) ? "Hide from Orbit Menu Bar" : "Show in Orbit Menu Bar")
                    .accessibilityLabel(store.isShownInMenuBar(tool) ? "Hide \(tool.title) from Orbit Menu Bar" : "Show \(tool.title) in Orbit Menu Bar")

                    Button("Open") {
                        store.selectedSidebarItem = .tool(tool)
                    }
                    .controlSize(.small)
                }
            }
        }
        .onHover { isHovered = $0 }
        .brightness(isHovered ? 0.015 : 0)
    }
}
