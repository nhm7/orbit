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
                        Text("Only tools installed on this Mac are shown. Files used in the last \(store.config.cleaner.minUnusedDays) days are kept.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if detectedTargets.isEmpty {
                        Text("No supported tool caches were found on this Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                                Text("Based on the last access or modification date")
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
            let sizeText = store.cleaner.totalReclaimableBytes > 0
                ? ByteCountFormatter.string(fromByteCount: store.cleaner.totalReclaimableBytes, countStyle: .file)
                : "old unused files"
            let action = store.config.cleaner.moveToTrash ? "moved to Trash" : "permanently deleted"
            Text("\(sizeText) from \(enabledDetectedCount) selected item\(enabledDetectedCount == 1 ? "" : "s") (older than \(store.config.cleaner.minUnusedDays) days) will be \(action). Detected running apps are skipped.")
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(headlineText)
                .font(.headline)
            Text(store.config.cleaner.moveToTrash
                 ? "Removed files go to Trash first."
                 : "Removed files are deleted immediately.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button {
                Task { await store.cleaner.scan(config: store.config.cleaner) }
            } label: {
                Label("Scan", systemImage: "magnifyingglass")
            }
            .disabled(store.cleaner.health.isBusy || enabledDetectedCount == 0)

            Button {
                showCleanConfirm = true
            } label: {
                Label("Clean Old Files", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(OrbitTheme.cleanerTeal)
            .disabled(store.cleaner.health.isBusy || enabledDetectedCount == 0)
        }
    }

    @ViewBuilder
    private func reportLabel(_ report: CacheTargetReport) -> some View {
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
    }

    private var headlineText: String {
        if store.cleaner.lastActionWasClean && store.cleaner.totalReclaimableBytes == 0 {
            if store.cleaner.lastCleanedBytes > 0 {
                let formatted = ByteCountFormatter.string(fromByteCount: store.cleaner.lastCleanedBytes, countStyle: .file)
                return "Cleaned \(formatted)"
            }
            return "Everything is already clean"
        }
        if store.cleaner.totalReclaimableBytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: store.cleaner.totalReclaimableBytes, countStyle: .file)
            return "\(formatted) ready to remove"
        }
        return "Ready to scan"
    }
}
