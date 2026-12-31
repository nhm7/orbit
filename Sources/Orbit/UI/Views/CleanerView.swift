import SwiftUI

struct CleanerView: View {
    @EnvironmentObject private var store: OrbitStore

    private var isAdvanced: Bool {
        store.configMode(for: .cleaner) == .advanced
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(tool: .cleaner)

            OrbitCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(reclaimHeadline)
                            .font(.headline)
                        Text("Removes only files unused for at least \(store.config.cleaner.minUnusedDays) days and skips active tools.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await store.cleaner.scan(config: store.config.cleaner) }
                    } label: {
                        Label("Scan", systemImage: "magnifyingglass")
                    }
                    .disabled(store.cleaner.health.isBusy)

                    Button {
                        Task { await store.cleaner.cleanNow(config: store.config.cleaner, dryRun: false) }
                    } label: {
                        Label("Clean Unused", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OrbitTheme.cleanerMint)
                    .disabled(store.cleaner.health.isBusy)
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Cache Targets")
                        .font(.headline)

                    ForEach(CacheTargetID.allCases) { target in
                        let report = store.cleaner.reports.first(where: { $0.id == target })
                        HStack(alignment: .center, spacing: 12) {
                            Toggle("", isOn: Binding(
                                get: { store.config.cleaner.isTargetEnabled(target) },
                                set: {
                                    store.config.cleaner.setTarget(target, enabled: $0)
                                    store.saveAndApply(.cleaner)
                                }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()

                            VStack(alignment: .leading, spacing: 1) {
                                Text(target.title)
                                    .font(.subheadline.weight(.medium))
                                Text(target.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if let report {
                                if report.skippedBecauseBusy {
                                    Text("In use — skipped")
                                        .font(.caption)
                                        .foregroundStyle(OrbitTheme.powerAmber)
                                } else {
                                    Text(ByteCountFormatter.string(fromByteCount: report.eligibleBytes, countStyle: .file))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 3)

                        if target != CacheTargetID.allCases.last {
                            Divider()
                        }
                    }
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Advanced Retention & Safety")
                            .font(.headline)

                        Stepper("Minimum unused age: \(store.config.cleaner.minUnusedDays) days", value: Binding(
                            get: { store.config.cleaner.minUnusedDays },
                            set: { store.config.cleaner.minUnusedDays = $0; store.saveAndApply(.cleaner) }
                        ), in: 3...90)

                        Stepper("Background interval: \(store.config.cleaner.intervalHours) hours", value: Binding(
                            get: { store.config.cleaner.intervalHours },
                            set: { store.config.cleaner.intervalHours = $0; store.saveAndApply(.cleaner) }
                        ), in: 6...720, step: 6)

                        Toggle("Only run scheduled cleanup on AC power", isOn: Binding(
                            get: { store.config.cleaner.onlyOnACPower },
                            set: { store.config.cleaner.onlyOnACPower = $0; store.saveAndApply(.cleaner) }
                        ))

                        Toggle("Move deleted cache files to Trash instead of removing directly", isOn: Binding(
                            get: { store.config.cleaner.moveToTrash },
                            set: { store.config.cleaner.moveToTrash = $0; store.saveAndApply(.cleaner) }
                        ))
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .cleaner)
            }
        }
    }

    private var reclaimHeadline: String {
        if store.cleaner.totalReclaimableBytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: store.cleaner.totalReclaimableBytes, countStyle: .file)
            return "\(formatted) eligible to clean"
        }
        if store.cleaner.lastCleanedBytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: store.cleaner.lastCleanedBytes, countStyle: .file)
            return "Last cleaned \(formatted)"
        }
        return "Ready to scan unused caches"
    }
}
