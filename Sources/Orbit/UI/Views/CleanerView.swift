import SwiftUI

struct CleanerView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var showCleanConfirm = false
    @State private var showPermanentDeleteConfirm = false
    @State private var isRedetecting = false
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
            .reduce(Int64(0)) { $0 + $1.remainingBytes }
    }

    private var isScanStale: Bool {
        guard let lastMin = store.cleaner.lastScannedMinDays else { return false }
        let selected = Set(detectedTargets.filter { store.config.cleaner.isTargetEnabled($0) })
        return lastMin != max(1, store.config.cleaner.minUnusedDays) || store.cleaner.lastScannedTargets != selected
    }

    private var isBusy: Bool {
        store.isBusy(for: .cleaner)
    }

    private var dayThresholdLabel: String {
        let days = max(1, store.config.cleaner.minUnusedDays)
        return days == 1 ? "1 day" : "\(days) days"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .cleaner,
                explanation: "Finds old cache files from supported tools. Orbit skips tools it detects as running. Turning Automatic cleanup on schedules recurring cleanup."
            )

            OrbitCard {
                ViewThatFits {
                    HStack(spacing: 12) {
                        summaryBlock
                        Spacer()
                        actionButtons.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        summaryBlock
                        actionButtons
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("What to clean")
                                .font(.headline)
                            Text("Only Claude Code temporary files and Cargo downloads are supported. Other caches are left alone. Files modified in the last \(dayThresholdLabel) are kept.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            guard !isRedetecting else { return }
                            isRedetecting = true
                            Task {
                                await store.cleaner.detectAvailableTargets()
                                isRedetecting = false
                            }
                        } label: {
                            if isRedetecting {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("Re-detect")
                            }
                        }
                        .controlSize(.small)
                        .disabled(isBusy || isRedetecting)
                        .accessibilityLabel(isRedetecting ? "Re-detecting cache targets" : "Re-detect cache targets")
                        .help("Check which supported cache folders exist on this Mac")
                    }

                    if detectedTargets.isEmpty {
                        let checkedPaths = CacheTargetID.allCases
                            .flatMap(\.paths)
                            .map { $0.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") }
                            .joined(separator: ", ")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No supported tool caches were found on this Mac.")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text("Orbit checks \(checkedPaths).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ForEach(detectedTargets) { target in
                            let isChecked = store.config.cleaner.isTargetEnabled(target)
                            let report = store.cleaner.reports.first(where: { $0.id == target })
                            HStack(alignment: .center, spacing: 12) {
                                Toggle(isOn: Binding(
                                    get: { isChecked },
                                    set: {
                                        store.config.cleaner.setTarget(target, enabled: $0)
                                        store.saveAndApply(.cleaner)
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(target.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isChecked ? .primary : .secondary)
                                        Text(target.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(target.paths.map { $0.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") }.joined(separator: " · "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .disabled(isBusy)

                                Spacer()

                                if isChecked, let report {
                                    reportLabel(report)
                                        .opacity(isScanStale ? 0.45 : 1.0)
                                        .accessibilityHint(isScanStale ? "Outdated — scan again to refresh" : "")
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
                        set: { newValue in
                            if !newValue && store.config.cleaner.moveToTrash {
                                showPermanentDeleteConfirm = true
                            } else {
                                store.config.cleaner.moveToTrash = newValue
                                store.saveAndApply(.cleaner)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Move files to Trash instead of deleting right away")
                                .font(.subheadline)
                            Text(store.config.cleaner.moveToTrash
                                 ? "Safer — lets you recover files if you ever need them."
                                 : "Warning: files will be deleted permanently, including during automatic cleanup.")
                                .font(.caption)
                                .foregroundStyle(store.config.cleaner.moveToTrash ? Color.secondary : OrbitTheme.statusAmber)
                        }
                    }
                    .disabled(isBusy)
                    if store.isEnabled(.cleaner) && store.config.cleaner.onlyOnACPower && !store.isOnACPower {
                        Text("On battery power — scheduled automatic cleanup will wait until plugged in.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                                let presets = [1, 7, 14, 30, 60, 90]
                                Text("1 day").tag(1)
                                Text("7 days").tag(7)
                                Text("14 days").tag(14)
                                Text("30 days").tag(30)
                                Text("60 days").tag(60)
                                Text("90 days").tag(90)
                                if !presets.contains(store.config.cleaner.minUnusedDays) {
                                    Text("Custom (\(store.config.cleaner.minUnusedDays) days)").tag(store.config.cleaner.minUnusedDays)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Only clean files older than")
                            .fixedSize()
                            .disabled(isBusy)
                        }

                        HStack {
                            Text("Automatic cleanup interval")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Interval", selection: Binding(
                                get: { store.config.cleaner.intervalHours },
                                set: { store.config.cleaner.intervalHours = $0; store.saveAndApply(.cleaner) }
                            )) {
                                let presets = [6, 24, 168, 336, 720]
                                Text("Every 6 hours").tag(6)
                                Text("Once a day").tag(24)
                                Text("Once a week").tag(168)
                                Text("Every 2 weeks").tag(336)
                                Text("Once a month").tag(720)
                                if !presets.contains(store.config.cleaner.intervalHours) {
                                    Text("Custom (\(store.config.cleaner.intervalHours) hours)").tag(store.config.cleaner.intervalHours)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Automatic cleanup interval")
                            .fixedSize()
                            .disabled(isBusy)
                        }

                        Toggle("Only clean when plugged into power", isOn: Binding(
                            get: { store.config.cleaner.onlyOnACPower },
                            set: { store.config.cleaner.onlyOnACPower = $0; store.saveAndApply(.cleaner) }
                        ))
                        .disabled(isBusy)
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
            "Delete Files Permanently Instead of Using Trash?",
            isPresented: $showPermanentDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Use Permanent Delete", role: .destructive) {
                store.config.cleaner.moveToTrash = false
                store.saveAndApply(.cleaner)
            }
            Button("Keep Using Trash", role: .cancel) {}
        } message: {
            Text("Both manual and scheduled automatic cleanups will immediately erase eligible files with no way to recover them from Trash.")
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
            let actionableCount = store.cleaner.reports.filter {
                store.config.cleaner.isTargetEnabled($0.id) && !$0.skippedBecauseBusy && $0.remainingBytes > 0
            }.count
            let categoryCount = actionableCount > 0 ? actionableCount : enabledDetectedCount
            let sizeText = selectedReclaimableBytes > 0
                ? ByteCountFormatter.string(fromByteCount: selectedReclaimableBytes, countStyle: .file)
                : "old unused files"
            let action = store.config.cleaner.moveToTrash ? "moved to Trash" : "permanently deleted"
            Text("\(sizeText) of files last modified more than \(dayThresholdLabel) ago across \(categoryCount) tool categor\(categoryCount == 1 ? "y" : "ies") will be \(action). The amount can change after a scan. Tools detected as running at the start are skipped.")
        }
    }

    private var summaryBlock: some View {
        let hasErrors = store.cleaner.reports
            .filter { store.config.cleaner.isTargetEnabled($0.id) }
            .contains { $0.errorCount > 0 }
        return VStack(alignment: .leading, spacing: 2) {
            Text(headlineText)
                .font(.headline)
            HStack(spacing: 8) {
                if store.cleaner.lastRunWasCancelled {
                    Text(store.cleaner.lastActionWasClean
                         ? "Partial results shown. Some files may have been removed — scan again to check."
                         : "Partial results shown. Scan again to see what can be removed.")
                        .font(.caption)
                        .foregroundStyle(OrbitTheme.statusAmber)
                } else if isScanStale {
                    Text("Selection or age filter changed — scan again to refresh estimates.")
                        .font(.caption)
                        .foregroundStyle(OrbitTheme.statusAmber)
                } else if let lastRun = store.cleaner.lastRunAt {
                    Text(lastRunText(for: lastRun))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(store.config.cleaner.moveToTrash
                         ? "Removed files go to Trash first."
                         : "Removed files are deleted immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if hasErrors {
                    Button("View Log") {
                        store.selectedSidebarItem = .activity
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .accessibilityLabel("View Cleaner log")
                }
            }
        }
    }

    private func lastRunText(for lastRun: Date) -> String {
        let verb: String
        let modeNote: String
        if store.cleaner.lastActionWasClean {
            switch store.cleaner.lastCleanedMovedToTrash {
            case true:
                verb = "Last moved to Trash"
                modeNote = "moved to Trash"
            case false:
                verb = "Last cleaned"
                modeNote = "deleted immediately"
            case nil:
                verb = "Last cleanup"
                modeNote = "result incomplete"
            }
        } else {
            verb = "Last scanned"
            modeNote = store.config.cleaner.moveToTrash ? "moves to Trash first" : "deletes immediately"
        }
        return "\(verb) \(lastRun.formatted(date: .abbreviated, time: .shortened)) · \(modeNote)."
    }

    private var cleanedVerb: String {
        switch store.cleaner.lastCleanedMovedToTrash {
        case true: return "Trashed"
        case false: return "Cleaned"
        case nil: return "Removed"
        }
    }

    private var actionButtons: some View {
        let scanDisabledReason: String? = isBusy
            ? "Cleaner is currently running"
            : (enabledDetectedCount == 0 ? "Select at least one supported cache target below" : nil)
        let cleanDisabledReason: String? = isBusy
            ? "Cleaner is currently running"
            : (enabledDetectedCount == 0
                ? "Select at least one supported cache target below"
                : (store.cleaner.lastScannedMinDays == nil
                    ? "Scan first to check for eligible files"
                    : (store.cleaner.lastRunWasCancelled || isScanStale || store.cleaner.lastActionWasClean
                        ? "Run a fresh scan before cleaning"
                        : (selectedReclaimableBytes == 0 ? "No eligible old files were found" : nil))))
        return HStack(spacing: 8) {
            if isBusy {
                ProgressView().controlSize(.small)
                Text(store.serviceHealth(for: .cleaner).label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Cancel") {
                    store.cleaner.cancelActiveRun()
                }
                .controlSize(.small)
            }

            Button {
                Task { await store.cleaner.scan(config: store.config.cleaner) }
            } label: {
                Label("Scan", systemImage: "magnifyingglass")
            }
            .disabled(scanDisabledReason != nil)
            .help(scanDisabledReason ?? "Scan selected caches without removing anything")

            Button {
                showCleanConfirm = true
            } label: {
                Label(
                    store.config.cleaner.moveToTrash ? "Clean Old Files…" : "Delete Old Files…",
                    systemImage: "trash"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(store.config.cleaner.moveToTrash ? OrbitTheme.cleanerButtonTint : OrbitTheme.destructiveButtonTint)
            .disabled(cleanDisabledReason != nil)
            .help(cleanDisabledReason ?? (store.config.cleaner.moveToTrash ? "Move eligible old files to Trash" : "Permanently delete eligible old files"))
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
                    Text("\(cleanedVerb) \(ByteCountFormatter.string(fromByteCount: report.cleanedBytes, countStyle: .file))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(OrbitTheme.statusGreen)
                } else if report.eligibleBytes > 0 || report.errorCount > 0 {
                    Text("No files removed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Nothing old")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if report.eligibleFiles == 0 && report.eligibleBytes == 0 {
                Text(report.errorCount > 0 ? "Scan incomplete" : "Nothing old")
                    .font(.caption)
                    .foregroundStyle(report.errorCount > 0 ? OrbitTheme.statusAmber : .secondary)
            } else {
                Text("\(ByteCountFormatter.string(fromByteCount: report.eligibleBytes, countStyle: .file)) (\(report.eligibleFiles) file\(report.eligibleFiles == 1 ? "" : "s"))")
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
        ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: "Ready to scan", fallbackWhenEmpty: "Nothing old to remove")
    }
}
