import SwiftUI

struct OverviewView: View {
    @EnvironmentObject private var store: OrbitStore

    private let columns = [
        GridItem(.adaptive(minimum: 320), spacing: 14)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Overview")
                        .font(.largeTitle.weight(.bold))
                    Text("Choose a tool to see its settings and actions.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: store.isOnACPower ? "powerplug.fill" : "battery.50")
                        .foregroundStyle(store.isOnACPower ? OrbitTheme.statusGreen : OrbitTheme.statusAmber)
                        .accessibilityHidden(true)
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
        }
        .onAppear {
            store.refreshPowerSource()
        }
    }
}

private struct OverviewToolCard: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID

    private var summaryText: String {
        switch tool {
        case .cloudSync:
            if let summary = store.cloudSync.lastSummary {
                return ToolSummaryFormatter.cloudSyncSummary(summary, currentDryRun: store.config.cloudSync.dryRun, prefixWhenOff: false)
            }
            return tool.subtitle
        case .power:
            if store.isEnabled(.power) || store.power.isAsserting {
                return store.power.activeSummary
            }
            return tool.subtitle
        case .upgrade:
            return ToolSummaryFormatter.upgradeSummary(store: store, compact: false, fallback: tool.subtitle)
        case .cleaner:
            let base = ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: tool.subtitle, fallbackWhenEmpty: "No old files found.")
            if !store.config.cleaner.moveToTrash && !store.isBusy(for: .cleaner) {
                return ToolSummaryFormatter.appendingPermanentDeleteNote(base)
            }
            return base
        }
    }

    var body: some View {
        OrbitCard(fillHeight: true) {
            VStack(alignment: .leading, spacing: 12) {
                ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 36)

                VStack(alignment: .leading, spacing: 3) {
                    Text(tool.title)
                        .font(.headline)
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 0)

                HStack {
                    StatusPill(health: store.health(for: tool))
                    Spacer()
                    Button("Open") {
                        store.selectedSidebarItem = .tool(tool)
                    }
                    .controlSize(.small)
                    .accessibilityLabel("Open \(tool.title)")
                }
            }
        }
    }
}
