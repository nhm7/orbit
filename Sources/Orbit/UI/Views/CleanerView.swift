import SwiftUI

struct CleanerView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var showCleanConfirm = false

    private var isAdvanced: Bool {
        store.configMode(for: .cleaner) == .advanced
    }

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
                explanation: "Frees disk space by removing old, unused download and temporary files. Running apps and account sign-ins are never touched."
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
                        Text("Detected Caches on This Mac")
                            .font(.headline)
                        Text("Only tools installed on this Mac are listed below. Selected items only remove files unused for at least \(store.config.cleaner.minUnusedDays) days.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if detectedTargets.isEmpty {
                        Text("No supported developer tool caches were found on this Mac.")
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

                    Toggle("Move removed files to Trash (safer, lets you recover them)", isOn: Binding(
                        get: { store.config.cleaner.moveToTrash },
                        set: { store.config.cleaner.moveToTrash = $0; store.saveAndApply(.cleaner) }
                    ))
                    .font(.subheadline)
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Advanced Schedule & Age")
                            .font(.headline)

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Only remove files unused for")
                                    .font(.subheadline.weight(.medium))
                                Text("Newer files are always left alone")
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
                            Text("Run automatic cleanup")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Interval", selection: Binding(
                                get: { store.config.cleaner.intervalHours },
                                set: { store.config.cleaner.intervalHours = $0; store.saveAndApply(.cleaner) }
                            )) {
                                Text("Daily").tag(24)
                                Text("Weekly").tag(168)
                                Text("Every 2 weeks").tag(336)
                                Text("Monthly").tag(720)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        Toggle("Only run scheduled cleanup when plugged in", isOn: Binding(
                            get: { store.config.cleaner.onlyOnACPower },
                            set: { store.config.cleaner.onlyOnACPower = $0; store.saveAndApply(.cleaner) }
                        ))
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .cleaner)
            }
        }
        .task {
            await store.cleaner.detectAvailableTargets()
        }
        .confirmationDialog(
            store.config.cleaner.moveToTrash ? "Move Unused Caches to Trash?" : "Permanently Delete Unused Caches?",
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
            Text("\(sizeText) across \(enabledDetectedCount) selected target\(enabledDetectedCount == 1 ? "" : "s") (unused for \(store.config.cleaner.minUnusedDays)+ days) will be \(action). Running apps are skipped.")
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(headlineText)
                .font(.headline)
            Text(store.config.cleaner.moveToTrash
                 ? "Removed files go to your Trash first."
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
                Label("Clean Unused", systemImage: "trash")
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
        return "Ready to scan unused caches"
    }
}
