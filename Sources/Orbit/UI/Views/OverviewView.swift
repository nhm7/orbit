import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var store: OrbitStore

    private let columns = [
        GridItem(.adaptive(minimum: 270), spacing: 14)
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
            }

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(ToolID.allCases) { tool in
                    OverviewToolCard(tool: tool)
                }
            }

            OrbitCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Orbit Menu Quick Access")
                            .font(.headline)
                        Text("\(store.pinnedMenuBarTools.count) of \(ToolID.allCases.count) tools shown inside Orbit's menu bar popover.")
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

    var body: some View {
        OrbitCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 36)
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

                VStack(alignment: .leading, spacing: 3) {
                    Text(tool.title)
                        .font(.headline)
                    Text(tool.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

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
                    .help(store.isShownInMenuBar(tool) ? "Hide from Orbit Menu" : "Show in Orbit Menu")
                    .accessibilityLabel(store.isShownInMenuBar(tool) ? "Hide \(tool.title) from Orbit Menu" : "Show \(tool.title) in Orbit Menu")

                    Button("Open") {
                        store.selectedSidebarItem = .tool(tool)
                    }
                    .controlSize(.small)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            store.selectedSidebarItem = .tool(tool)
        }
        .onHover { isHovered = $0 }
        .brightness(isHovered ? 0.015 : 0)
    }
}
