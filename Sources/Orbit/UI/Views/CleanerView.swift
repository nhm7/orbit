import SwiftUI

struct CleanerView: View {
    private enum CleanerDialog {
        case permanentDelete
        case enablePermanentAutoCleanup
        case enableTargetPermanent(CacheTargetID)
        case lowerMinDaysPermanent(Int)
        case clean(moveToTrash: Bool, sizeText: String, categoryCount: Int, dayThresholdLabel: String, configSnapshot: CleanerConfig)

        var title: String {
            switch self {
            case .permanentDelete:
                return "Delete Files Permanently Instead of Using Trash?"
            case .enablePermanentAutoCleanup:
                return "Turn On Automatic Permanent Deletion?"
            case .enableTargetPermanent(let target):
                return "Add \(target.title) to Automatic Permanent Deletion?"
            case .lowerMinDaysPermanent(let days):
                return "Lower File Age Limit to \(days == 1 ? "1 day" : "\(days) days")?"
            case .clean(let moveToTrash, _, _, _, _):
                return moveToTrash ? "Move Old Files to Trash?" : "Delete Old Files Permanently?"
            }
        }
    }

    @EnvironmentObject private var store: OrbitStore
    @State private var activeDialog: CleanerDialog?
    @State private var isRedetecting = false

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

    private var selectedEligibleFiles: Int {
        store.cleaner.reports
            .filter { store.config.cleaner.isTargetEnabled($0.id) }
            .reduce(0) { $0 + $1.eligibleFiles }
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

    private func displayPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .cleaner,
                explanation: "Finds old cache files from supported tools. Orbit skips tools it detects as running. Turning Automatic cleanup on schedules recurring cleanup.",
                onToggleEnabled: { newValue in
                    if newValue && !store.config.cleaner.moveToTrash {
                        activeDialog = .enablePermanentAutoCleanup
                    } else {
                        store.setEnabled(newValue, for: .cleaner)
                    }
                }
            )

            OrbitCard {
                ViewThatFits(in: .horizontal) {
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

                    if !store.cleaner.hasDetectedTargets {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Checking supported folders…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else if detectedTargets.isEmpty {
                        let checkedPaths = CacheTargetID.allCases
                            .flatMap(\.paths)
                            .map { displayPath($0.path) }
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
                                    set: { newValue in
                                        if newValue && store.isEnabled(.cleaner) && !store.config.cleaner.moveToTrash {
                                            activeDialog = .enableTargetPermanent(target)
                                        } else {
                                            store.config.cleaner.setTarget(target, enabled: newValue)
                                            store.saveAndApply(.cleaner)
                                        }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(target.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isChecked ? .primary : .secondary)
                                        Text(target.description)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(target.paths.map { displayPath($0.path) }.joined(separator: " · "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .disabled(isBusy)

                                Spacer()

                                if isChecked, let report {
                                    reportLabel(report, targetTitle: target.title)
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
                                activeDialog = .permanentDelete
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
                DisclosureGroup("More options", isExpanded: $store.cleanerShowMoreOptions) {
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
                                set: { newDays in
                                    if newDays < store.config.cleaner.minUnusedDays && store.isEnabled(.cleaner) && !store.config.cleaner.moveToTrash {
                                        activeDialog = .lowerMinDaysPermanent(newDays)
                                    } else {
                                        store.config.cleaner.minUnusedDays = newDays
                                        store.saveAndApply(.cleaner)
                                    }
                                }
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
        .onAppear {
            consumePendingConfirmation()
        }
        .onChange(of: store.pendingConfirmation) { _, _ in
            consumePendingConfirmation()
        }
        .task {
            await store.cleaner.detectAvailableTargets()
        }
        .confirmationDialog(
            activeDialog?.title ?? "",
            isPresented: Binding(
                get: { activeDialog != nil },
                set: { if !$0 { activeDialog = nil } }
            ),
            titleVisibility: .visible,
            presenting: activeDialog
        ) { dialog in
            switch dialog {
            case .permanentDelete:
                Button("Use Permanent Delete", role: .destructive) {
                    store.config.cleaner.moveToTrash = false
                    store.saveAndApply(.cleaner)
                }
                Button("Keep Using Trash", role: .cancel) {}
            case .enablePermanentAutoCleanup:
                Button("Turn On Automatic Cleanup", role: .destructive) {
                    store.setEnabled(true, for: .cleaner)
                }
                Button("Cancel", role: .cancel) {}
            case .enableTargetPermanent(let target):
                Button("Add \(target.title)", role: .destructive) {
                    store.config.cleaner.setTarget(target, enabled: true)
                    store.saveAndApply(.cleaner)
                }
                Button("Cancel", role: .cancel) {}
            case .lowerMinDaysPermanent(let days):
                Button("Lower to \(days == 1 ? "1 day" : "\(days) days")", role: .destructive) {
                    store.config.cleaner.minUnusedDays = days
                    store.saveAndApply(.cleaner)
                }
                Button("Cancel", role: .cancel) {}
            case .clean(let moveToTrash, _, _, _, let configSnapshot):
                Button(
                    moveToTrash ? "Move to Trash" : "Delete Permanently",
                    role: moveToTrash ? nil : .destructive
                ) {
                    Task { await store.cleaner.cleanNow(config: configSnapshot, dryRun: false) }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { dialog in
            Text(dialogMessage(for: dialog))
        }
    }

    private func consumePendingConfirmation() {
        guard store.pendingConfirmation == .enablePermanentAutoCleanup else { return }
        store.pendingConfirmation = nil
        if !store.isEnabled(.cleaner) && !store.config.cleaner.moveToTrash {
            activeDialog = .enablePermanentAutoCleanup
        }
    }

    private func dialogMessage(for dialog: CleanerDialog) -> String {
        switch dialog {
        case .permanentDelete:
            return "Both manual and scheduled automatic cleanups will immediately erase eligible files with no way to recover them from Trash."
        case .enablePermanentAutoCleanup:
            return "Permanent deletion is turned on. Scheduled cleanups will immediately erase eligible files with no way to recover them from Trash."
        case .enableTargetPermanent(let target):
            return "Permanent deletion and automatic cleanup are both turned on. Scheduled cleanups will immediately erase eligible \(target.title) files with no way to recover them from Trash."
        case .lowerMinDaysPermanent(let days):
            let label = days == 1 ? "1 day" : "\(days) days"
            return "Permanent deletion and automatic cleanup are both turned on. Files older than \(label) will be erased immediately with no way to recover them from Trash."
        case .clean(let moveToTrash, let sizeText, let categoryCount, let thresholdLabel, _):
            let action = moveToTrash ? "moved to Trash" : "permanently deleted"
            return "\(sizeText) of files last modified more than \(thresholdLabel) ago across \(categoryCount) tool categor\(categoryCount == 1 ? "y" : "ies") will be \(action). The amount can change after a scan. Tools detected as running at the start are skipped."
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
                    Text(enabledDetectedCount == 0
                         ? "Select at least one cache target below, then scan again."
                         : "Selection or age filter changed — scan again to refresh estimates.")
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
                    ViewLogButton(
                        category: "Cleaner",
                        accessibilityLabel: "View Cleaner log"
                    )
                }
            }
        }
    }

    private func lastRunText(for lastRun: Date) -> String {
        let formattedDate = lastRun.formatted(date: .abbreviated, time: .shortened)
        if store.cleaner.lastActionWasClean {
            switch store.cleaner.lastCleanedMovedToTrash {
            case true:
                return "Last cleanup \(formattedDate) · moved to Trash."
            case false:
                return "Last cleanup \(formattedDate) · deleted permanently."
            case nil:
                return "Last cleanup \(formattedDate) · result incomplete."
            }
        } else {
            let modeNote = store.config.cleaner.moveToTrash ? "moves to Trash first" : "deletes immediately"
            return "Last scanned \(formattedDate) · \(modeNote)."
        }
    }

    private var cleanedVerb: String {
        switch store.cleaner.lastCleanedMovedToTrash {
        case true: return "Trashed"
        case false: return "Deleted permanently"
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
                        : ((selectedReclaimableBytes == 0 && selectedEligibleFiles == 0) ? "No eligible old files were found" : nil))))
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
                let actionableCount = store.cleaner.reports.filter {
                    store.config.cleaner.isTargetEnabled($0.id) && !$0.skippedBecauseBusy && ($0.remainingBytes > 0 || $0.eligibleFiles > 0)
                }.count
                let categoryCount = actionableCount > 0 ? actionableCount : enabledDetectedCount
                let sizeText = selectedReclaimableBytes > 0
                    ? ByteCountFormatter.string(fromByteCount: selectedReclaimableBytes, countStyle: .file)
                    : (selectedEligibleFiles == 1 ? "1 empty file" : "\(selectedEligibleFiles) empty files")
                activeDialog = .clean(
                    moveToTrash: store.config.cleaner.moveToTrash,
                    sizeText: sizeText,
                    categoryCount: categoryCount,
                    dayThresholdLabel: dayThresholdLabel,
                    configSnapshot: store.config.cleaner
                )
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

    private func reportDescription(_ report: CacheTargetReport) -> (text: String, spoken: String, color: Color, monospaced: Bool) {
        if report.skippedBecauseBusy {
            return ("In use — skipped", "In use, skipped", OrbitTheme.statusAmber, false)
        }
        if store.cleaner.lastActionWasClean {
            if report.cleanedBytes > 0 {
                let label = "\(cleanedVerb) \(ByteCountFormatter.string(fromByteCount: report.cleanedBytes, countStyle: .file))"
                return (label, label, isScanStale ? .secondary : OrbitTheme.statusGreen, true)
            }
            if report.cleanedFiles > 0 {
                let fileNoun = report.cleanedFiles == 1 ? "1 empty file" : "\(report.cleanedFiles) empty files"
                let label = "\(cleanedVerb) \(fileNoun)"
                return (label, label, isScanStale ? .secondary : OrbitTheme.statusGreen, true)
            }
            if report.eligibleBytes > 0 || report.errorCount > 0 {
                return ("No files removed", "No files removed", .secondary, false)
            }
            return ("Nothing old", "Nothing old", .secondary, false)
        }
        if report.eligibleFiles == 0 && report.eligibleBytes == 0 {
            let label = report.errorCount > 0 ? "Scan incomplete" : "Nothing old"
            return (label, label, report.errorCount > 0 ? OrbitTheme.statusAmber : .secondary, false)
        }
        let size = ByteCountFormatter.string(fromByteCount: report.eligibleBytes, countStyle: .file)
        let files = "\(report.eligibleFiles) file\(report.eligibleFiles == 1 ? "" : "s")"
        return ("\(size) (\(files))", "\(size), \(files)", .secondary, true)
    }

    @ViewBuilder
    private func reportLabel(_ report: CacheTargetReport, targetTitle: String) -> some View {
        let info = reportDescription(report)
        let spokenParts: [String] = [
            info.spoken,
            isScanStale ? "outdated, scan again to refresh" : nil,
            report.errorCount > 0 ? "\(report.errorCount) error\(report.errorCount == 1 ? "" : "s")" : nil
        ].compactMap { $0 }

        VStack(alignment: .trailing, spacing: 1) {
            Text(info.text)
                .font(info.monospaced ? .caption.monospacedDigit() : .caption)
                .foregroundStyle(info.color)

            if isScanStale {
                Text("Outdated")
                    .font(.caption2)
                    .foregroundStyle(OrbitTheme.statusAmber)
            }

            if report.errorCount > 0 {
                Text("\(report.errorCount) error\(report.errorCount == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(OrbitTheme.alertCoral)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(targetTitle): \(spokenParts.joined(separator: ", "))")
    }

    private var headlineText: String {
        ToolSummaryFormatter.cleanerSummary(store: store, fallbackWhenOff: "Ready to scan", fallbackWhenEmpty: "Nothing old to remove")
    }
}
