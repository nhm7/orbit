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
            if store.power.isAsserting {
                return store.power.activeSummary
            }
            return tool.subtitle
        case .upgrade:
            let ready = store.upgrade.enabledItems.filter { if case .eligible = $0.status { return true }; return false }.count
            if let macLabel = store.upgrade.pendingMacOSUpdateLabel, store.config.upgrade.checkMacOSUpdates {
                return ready > 0
                    ? "\(ready) update\(ready == 1 ? "" : "s") ready · macOS update available"
                    : "macOS update: \(macLabel)"
            }
            if ready > 0 {
                return "\(ready) update\(ready == 1 ? "" : "s") ready to install."
            }
            let waiting = store.upgrade.enabledItems.filter { if case .coolingDown = $0.status { return true }; return false }.count
            if waiting > 0 {
                return "\(waiting) update\(waiting == 1 ? "" : "s") still in wait period."
            }
            return tool.subtitle
        case .cleaner:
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
                let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                return "\(formatted) of old files ready to clean."
            }
            return tool.subtitle
        }
    }

    var body: some View {
        OrbitCard {
            VStack(alignment: .leading, spacing: 12) {
                ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 36)

                VStack(alignment: .leading, spacing: 3) {
                    Text(tool.title)
                        .font(.headline)
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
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
        .frame(maxHeight: .infinity)
    }
}
