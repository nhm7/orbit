import SwiftUI

struct CleanerView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var showCleanConfirm = false
    @State private var showMoreOptions = false

    private var detectedTargets: [CacheTargetID] {
        store.cleaner.availableTargets
    }

    private var enabledDetectedCount: Int {
        detectedTargets.filter { store.config.cleaner.isTargetEnabled($0) }.count
    }

    private var selectedReclaimableBytes: Int64 {
        store.cleaner.reports
            .filter { store.config.cleaner.isTargetEnabled($0.id) }
            .reduce(Int64(0)) { $0 + (store.cleaner.lastActionWasClean ? $1.remainingBytes : $1.eligibleBytes) }
    }

    private var isScanStale: Bool {
        guard let lastMin = store.cleaner.lastScannedMinDays else { return false }
        let selected = Set(detectedTargets.filter { store.config.cleaner.isTargetEnabled($0) })
        return lastMin != store.config.cleaner.minUnusedDays || store.cleaner.lastScannedTargets != selected
    }

    private var isBusy: Bool {
        store.isBusy(for: .cleaner)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .cleaner,
                explanation: "Finds old cache files from supported tools. Orbit skips tools it detects as running. Turning Cleaner on also schedules automatic cleanup."
            )

            OrbitCard {
                ViewThatFits {
                    HStack(spacing: 12) {
                        summaryBlock
                        Spacer()
                        actionButtons
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        summaryBlock
                        actionButtons
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("What to clean")
                            .font(.headline)
                        Text("Only Claude Code temporary files and Cargo downloads are supported. Other caches are left alone. Files modified in the last \(store.config.cleaner.minUnusedDays) days are kept.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if detectedTargets.isEmpty {
                        HStack {
                            Text("No supported tool caches were found on this Mac.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Re-detect") {
                                Task { await store.cleaner.detectAvailableTargets() }
                            }
                            .controlSize(.small)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ForEach(detectedTargets) { target in
                            let isChecked = store.config.cleaner.isTargetEnabled(target)
                            let report = store.cleaner.reports.first(where: { $0.id == target })
                            HStack(alignment: .center, spacing: 12) {
                                Toggle("", isOn: Binding(
                                    get: { isChecked },
                                    set: {
                                        store.config.cleaner.setTarget(target, enabled: $0)
                                        store.saveAndApply(.cleaner)
                                    }
                                ))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .accessibilityLabel("Clean \(target.title)")

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(target.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(isChecked ? .primary : .secondary)
                                    Text(target.description)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if isChecked, let report {
                                    reportLabel(report)
                                }
                            }
                            .padding(.vertical, 3)

                            if target != detectedTargets.last {
                                Divider()
                            }
                        }
                    }

                    Divider()

                    Toggle(isOn: Binding(
                        get: { store.config.cleaner.moveToTrash },
                        set: { store.config.cleaner.moveToTrash = $0; store.saveAndApply(.cleaner) }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Move files to Trash instead of deleting right away")
                                .font(.subheadline)
                            Text("Safer — lets you recover files if you ever need them.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            OrbitCard {
                DisclosureGroup("More options", isExpanded: $showMoreOptions) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Only clean files older than")
                                    .font(.subheadline.weight(.medium))
                                Text("Based on the file’s last modification date")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Unused age", selection: Binding(
                                get: { store.config.cleaner.minUnusedDays },
                                set: { store.config.cleaner.minUnusedDays = $0; store.saveAndApply(.cleaner) }
                            )) {
                                Text("7 days").tag(7)
                                Text("14 days").tag(14)
                                Text("30 days").tag(30)
                                Text("60 days").tag(60)
                                Text("90 days").tag(90)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack {
                            Text("Automatic cleanup interval")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Interval", selection: Binding(
                                get: { store.config.cleaner.intervalHours },
                                set: { store.config.cleaner.intervalHours = $0; store.saveAndApply(.cleaner) }
                            )) {
                                Text("Once a day").tag(24)
                                Text("Once a week").tag(168)
                                Text("Every 2 weeks").tag(336)
                                Text("Once a month").tag(720)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        Toggle("Only clean when plugged into power", isOn: Binding(
                            get: { store.config.cleaner.onlyOnACPower },
                            set: { store.config.cleaner.onlyOnACPower = $0; store.saveAndApply(.cleaner) }
                        ))
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
            }

            OrbitCard {
                MenuBarPinToggle(tool: .cleaner)
            }
        }
        .task {
            await store.cleaner.detectAvailableTargets()
        }
        .confirmationDialog(
            store.config.cleaner.moveToTrash ? "Move Old Files to Trash?" : "Delete Old Files Permanently?",
            isPresented: $showCleanConfirm,
            titleVisibility: .visible
        ) {
            Button(
                store.config.cleaner.moveToTrash ? "Move to Trash" : "Delete Permanently",
                role: store.config.cleaner.moveToTrash ? nil : .destructive
            ) {
                Task { await store.cleaner.cleanNow(config: store.config.cleaner, dryRun: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let sizeText = selectedReclaimableBytes > 0
                ? ByteCountFormatter.string(fromByteCount: selectedReclaimableBytes, countStyle: .file)
                : "old unused files"
            let action = store.config.cleaner.moveToTrash ? "moved to Trash" : "permanently deleted"
            Text("\(sizeText) from \(enabledDetectedCount) selected item\(enabledDetectedCount == 1 ? "" : "s") last modified more than \(store.config.cleaner.minUnusedDays) days ago will be \(action). The amount can change after a scan. Tools detected as running at the start are skipped.")
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(headlineText)
                .font(.headline)
            if store.cleaner.lastRunWasCancelled {
                Text(store.cleaner.lastActionWasClean
                     ? "Cleanup cancelled. Some files may have been removed. Scan again to check."
                     : "Scan cancelled. Scan again to see what can be removed.")
                    .font(.caption)
                    .foregroundStyle(OrbitTheme.statusAmber)
            } else if isScanStale {
                Text("Selection or age filter changed — scan again to refresh estimates.")
                    .font(.caption)
                    .foregroundStyle(OrbitTheme.statusAmber)
            } else if let lastRun = store.cleaner.lastRunAt {
                let verb = store.cleaner.lastActionWasClean ? "Last cleaned" : "Last scanned"
                Text("\(verb) \(lastRun.formatted(date: .abbreviated, time: .shortened)) · \(store.config.cleaner.moveToTrash ? "moves to Trash first" : "deletes immediately").")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(store.config.cleaner.moveToTrash
                     ? "Removed files go to Trash first."
                     : "Removed files are deleted immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            if isBusy {
                Button("Cancel") {
                    store.cleaner.cancelActiveRun()
                }
                .controlSize(.small)
            }

            Button {
                Task { await store.cleaner.scan(config: store.config.cleaner) }
            } label: {
                if isBusy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Working…")
                    }
                } else {
                    Label("Scan", systemImage: "magnifyingglass")
                }
            }
            .disabled(isBusy || enabledDetectedCount == 0)

            Button {
                showCleanConfirm = true
            } label: {
                Label("Clean Old Files", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(OrbitTheme.cleanerTeal)
            .disabled(isBusy || enabledDetectedCount == 0 || selectedReclaimableBytes == 0 || isScanStale || store.cleaner.lastActionWasClean || store.cleaner.lastRunWasCancelled)
        }
    }

    @ViewBuilder
    private func reportLabel(_ report: CacheTargetReport) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            if report.skippedBecauseBusy {
                Text("In use — skipped")
                    .font(.caption)
                    .foregroundStyle(OrbitTheme.statusAmber)
            } else if store.cleaner.lastActionWasClean {
                if report.cleanedBytes > 0 {
                    Text("Cleaned \(ByteCountFormatter.string(fromByteCount: report.cleanedBytes, countStyle: .file))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(OrbitTheme.statusGreen)
                } else {
                    Text("Nothing old")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(ByteCountFormatter.string(fromByteCount: report.eligibleBytes, countStyle: .file))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if report.errorCount > 0 {
                Text("\(report.errorCount) error\(report.errorCount == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(OrbitTheme.alertCoral)
            }
        }
    }

    private var headlineText: String {
        if store.cleaner.lastRunWasCancelled { return "Cancelled" }
        let selectedReports = store.cleaner.reports.filter { store.config.cleaner.isTargetEnabled($0.id) }
        if selectedReclaimableBytes == 0 && selectedReports.contains(where: { $0.skippedBecauseBusy || $0.errorCount > 0 }) {
            return "Some items were skipped"
        }
        if store.cleaner.lastActionWasClean && selectedReclaimableBytes == 0 {
            if store.cleaner.lastCleanedBytes > 0 {
                let formatted = ByteCountFormatter.string(fromByteCount: store.cleaner.lastCleanedBytes, countStyle: .file)
                return "Cleaned \(formatted)"
            }
            return "Everything is already clean"
        }
        if store.cleaner.lastActionWasClean && selectedReclaimableBytes > 0 {
            return "Some files were not removed — scan again"
        }
        if selectedReclaimableBytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: selectedReclaimableBytes, countStyle: .file)
            return "\(formatted) ready to remove"
        }
        if store.cleaner.lastRunAt != nil {
            return "Nothing old to remove"
        }
        return "Ready to scan"
    }
}
