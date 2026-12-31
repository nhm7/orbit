import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var store: OrbitStore

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Orbit")
                        .font(.largeTitle.weight(.bold))
                    Text("Lightweight macOS utilities designed for minimal energy impact.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: EnergyScheduler.isOnACPower() ? "powerplug.fill" : "battery.75")
                        .foregroundStyle(EnergyScheduler.isOnACPower() ? OrbitTheme.cleanerMint : OrbitTheme.powerAmber)
                    Text(EnergyScheduler.isOnACPower() ? "AC Power" : "Battery")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
            }

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(ToolID.allCases) { tool in
                    OverviewToolCard(tool: tool)
                }
            }

            OrbitCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Menu Bar Footprint")
                            .font(.headline)
                        Text("\(store.pinnedMenuBarTools.count) of \(ToolID.allCases.count) tools pinned for quick access.")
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
    }
}

private struct OverviewToolCard: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID

    var body: some View {
        OrbitCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 34)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { store.isEnabled(tool) },
                        set: { store.setEnabled($0, for: tool) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(tool.title)
                        .font(.headline)
                    Text(tool.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    StatusPill(health: store.health(for: tool))
                    Spacer()
                    Button {
                        store.setShowInMenuBar(!store.isShownInMenuBar(tool), for: tool)
                    } label: {
                        Image(systemName: store.isShownInMenuBar(tool) ? "pin.fill" : "pin")
                            .font(.caption)
                            .foregroundStyle(store.isShownInMenuBar(tool) ? tool.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(store.isShownInMenuBar(tool) ? "Unpin from Menu Bar" : "Pin to Menu Bar")

                    Button("Open") {
                        store.selectedSidebarItem = .tool(tool)
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
