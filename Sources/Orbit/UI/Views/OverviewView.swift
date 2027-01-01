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
            if let summary = store.cloudSync.lastSummary,
               summary.abortedMessage != nil || summary.errors > 0 || summary.totalChanges > 0 {
                return summary.compactDescription
            }
            return tool.subtitle
        case .power:
            if store.isEnabled(.power) || store.power.isAsserting {
                return store.power.activeSummary
            }
            return tool.subtitle
        case .upgrade:
            let scoped = store.upgrade.enabledItems
            let failedCount = scoped.filter { if case .failed = $0.status { return true }; return false }.count
            let ready = store.upgrade.installableEligibleItems.count
            let waiting = scoped.filter { if case .coolingDown = $0.status { return true }; return false }.count
            var parts: [String] = []
            if failedCount > 0 {
                parts.append(failedCount == 1 ? "1 update failed" : "\(failedCount) updates failed")
            }
            if ready > 0 {
                parts.append("\(ready) update\(ready == 1 ? "" : "s") ready")
            }
            if let macLabel = store.upgrade.pendingMacOSUpdateLabel, store.config.upgrade.checkMacOSUpdates {
                let downloaded = store.upgrade.isMacOSUpdateDownloaded ? " · downloaded" : ""
                parts.append(parts.isEmpty ? "macOS update: \(macLabel)\(downloaded)" : "macOS update available\(downloaded)")
            }
            if !parts.isEmpty {
                return parts.joined(separator: " · ")
            }
            if waiting > 0 {
                return "\(waiting) update\(waiting == 1 ? "" : "s") still in wait period."
            }
            return tool.subtitle
        case .cleaner:
            return ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: tool.subtitle, fallbackWhenEmpty: "No old files found.")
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
