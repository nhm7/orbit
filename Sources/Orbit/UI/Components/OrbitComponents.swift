import SwiftUI
import AppKit
import Accessibility

struct ToolIconBadge: View {
    let symbolName: String
    let color: Color
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: OrbitTheme.badgeRadius, style: .continuous)
                .fill(color.opacity(0.14))
            Image(systemName: symbolName)
                .font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StatusPill: View {
    let health: ToolHealth

    private var textColor: Color {
        switch health {
        case .warning, .error: return health.color
        default: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            if health.isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .accessibilityHidden(true)
            } else if case .warning = health {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(health.color)
                    .accessibilityHidden(true)
            } else if case .error = health {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(health.color)
                    .accessibilityHidden(true)
            } else {
                Circle()
                    .fill(health.color)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            Text(health.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(textColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .help(health.label)
        .accessibilityElement(children: .combine)
    }
}

struct ToolHeaderView: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID
    var explanation: String? = nil
    var onToggleEnabled: ((Bool) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    headerIdentity
                    Spacer(minLength: 12)
                    activationToggle.fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    headerIdentity
                    activationToggle
                }
            }

            if let explanation {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 4)
    }

    private var headerIdentity: some View {
        HStack(alignment: .center, spacing: 14) {
            ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 42)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(tool.title)
                        .font(.title2.weight(.semibold))
                        .layoutPriority(1)
                    StatusPill(health: store.health(for: tool))
                }
                Text(tool.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var activationToggle: some View {
        Toggle(tool.activationLabel, isOn: Binding(
            get: { store.isEnabled(tool) },
            set: { newValue in
                if let onToggleEnabled {
                    onToggleEnabled(newValue)
                } else {
                    store.setEnabled(newValue, for: tool)
                }
            }
        ))
        .toggleStyle(.switch)
        .help(store.isEnabled(tool) ? "Turn off \(tool.activationLabel.lowercased())" : "Turn on \(tool.activationLabel.lowercased())")
    }
}

struct OrbitCard<Content: View>: View {
    var fillHeight: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: fillHeight ? .topLeading : .leading)
            .background(
                RoundedRectangle(cornerRadius: OrbitTheme.cardRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OrbitTheme.cardRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            )
    }
}

struct CopyButton: View {
    let textToCopy: String
    let accessibilityTitle: String
    var announcement: String? = nil
    var useLinkStyle: Bool = false
    var isDisabled: Bool = false
    var disabledHint: String? = nil
    var idleTitle: String = "Copy"

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    @ViewBuilder
    var body: some View {
        let button = Button(copied ? "Copied!" : idleTitle) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(textToCopy, forType: .string)
            copied = true
            AccessibilityNotification.Announcement(announcement ?? "Copied \(accessibilityTitle.lowercased())").post()
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled {
                    copied = false
                }
            }
        }
        .disabled(isDisabled)
        .accessibilityLabel(copied ? "Copied \(accessibilityTitle.lowercased())" : "Copy \(accessibilityTitle.lowercased())")
        .accessibilityHint(isDisabled ? (disabledHint ?? "") : "Copies to the clipboard")
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }

        if useLinkStyle {
            button.buttonStyle(.link)
        } else {
            button.controlSize(.small)
        }
    }
}

struct ViewLogButton: View {
    @EnvironmentObject private var store: OrbitStore
    let category: String?
    var accessibilityLabel: String
    var font: Font = .caption

    var body: some View {
        Button("View Log") {
            store.openActivityLog(category: category)
        }
        .buttonStyle(.link)
        .font(font)
        .accessibilityLabel(accessibilityLabel)
    }
}

enum PowerDurationPresets {
    static let all: [(label: String, minutes: Int)] = [
        ("Until turned off", 0),
        ("30 min", 30),
        ("1 hour", 60),
        ("2 hours", 120),
        ("4 hours", 240),
        ("8 hours", 480)
    ]
}

struct MenuBarPinToggle: View {
    @EnvironmentObject private var store: OrbitStore
    let tool: ToolID

    private let hintText = "Adds a shortcut to the Orbit menu. Hiding it does not turn the tool off."

    var body: some View {
        Toggle(isOn: Binding(
            get: { store.isShownInMenuBar(tool) },
            set: { store.setShowInMenuBar($0, for: tool) }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Show in Orbit menu", systemImage: "menubar.rectangle")
                    .font(.subheadline.weight(.medium))
                Text(hintText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Show \(tool.title) in Orbit menu")
        .accessibilityHint(hintText)
    }
}

extension ToolID {
    /// A switch controls the background schedule for these tools, not their manual actions.
    var activationLabel: String {
        switch self {
        case .cloudSync: return "Automatic sync"
        case .power: return "Keep awake"
        case .upgrade: return "Automatic checks"
        case .cleaner: return "Automatic cleanup"
        }
    }
}

@MainActor
enum ToolSummaryFormatter {
    static func appendingPermanentDeleteNote(_ base: String) -> String {
        let trimmed = base.hasSuffix(".") ? String(base.dropLast()) : base
        return "\(trimmed) · Deletes permanently"
    }

    static func cloudSyncSummary(_ summary: SyncSummary, currentDryRun: Bool, prefixWhenOff: Bool) -> String {
        let modePrefix = prefixWhenOff ? "Off · " : ""
        if summary.wasDryRun == currentDryRun {
            if summary.wasDryRun {
                return "\(modePrefix)\(summary.compactDescription)"
            }
            return "\(modePrefix)Live · \(summary.compactDescription)"
        }
        let body = summary.wasDryRun
            ? summary.compactDescription
            : "Last live sync: \(summary.compactDescription)"
        let currentMode = currentDryRun ? "Test mode" : "Live"
        return "\(modePrefix)\(currentMode) · \(body)"
    }

    static func upgradeSummary(store: OrbitStore, compact: Bool, fallback: String) -> String {
        let rawHealth = store.serviceHealth(for: .upgrade)
        if rawHealth.isBusy { return rawHealth.label }
        let scoped = store.upgrade.enabledItems
        let failedCount = scoped.filter { if case .failed = $0.status { return true }; return false }.count
        let ready = store.upgrade.installableEligibleItems.count
        let manualReady = scoped.filter {
            guard case .eligible = $0.status else { return false }
            return !store.upgrade.isInstallableItem($0)
        }.count
        let waiting = scoped.filter { if case .coolingDown = $0.status { return true }; return false }.count
        let macLabel = store.config.upgrade.checkMacOSUpdates ? store.upgrade.pendingMacOSUpdateLabel : nil

        var parts: [String] = []
        if failedCount > 0 {
            if compact {
                parts.append(failedCount == 1 ? "1 failed" : "\(failedCount) failed")
            } else {
                parts.append(failedCount == 1 ? "1 update failed" : "\(failedCount) updates failed")
            }
        }
        if ready > 0 {
            parts.append(compact ? "\(ready) ready" : "\(ready) update\(ready == 1 ? "" : "s") ready")
        }
        if manualReady > 0 {
            parts.append(compact ? "\(manualReady) manual update\(manualReady == 1 ? "" : "s")" : "\(manualReady) manual update\(manualReady == 1 ? "" : "s") ready")
        }
        if let macLabel {
            let isMacOS = UpgradeService.isMacOSUpdateLabel(macLabel)
            let noun = isMacOS ? "macOS update" : "Software update"
            let downloaded = store.upgrade.isMacOSUpdateDownloaded ? (compact ? " (downloaded)" : " · downloaded") : ""
            if compact {
                parts.append("\(noun)\(downloaded)")
            } else {
                parts.append(parts.isEmpty ? "\(noun): \(macLabel)\(downloaded)" : "\(noun) available\(downloaded)")
            }
        }
        if store.upgrade.isDownloadingMacOS {
            parts.append("Downloading macOS update")
        }
        if !parts.isEmpty {
            if compact && failedCount == 0 && waiting > 0 {
                parts.append("\(waiting) waiting")
            }
            return parts.joined(separator: " · ")
        }
        if case .error(let msg) = rawHealth { return msg }
        if case .warning(let msg) = rawHealth { return msg }
        if waiting > 0 {
            return compact ? "\(waiting) waiting" : "\(waiting) update\(waiting == 1 ? "" : "s") still in wait period."
        }
        if store.upgrade.lastCheckedAt != nil {
            return "Up to date"
        }
        return compact ? (store.isEnabled(.upgrade) ? rawHealth.label : fallback) : fallback
    }

    static func cleanerSummary(
        store: OrbitStore,
        fallbackWhenOff: String,
        fallbackWhenEmpty: String = "Nothing old to remove"
    ) -> String {
        let cleaner = store.cleaner
        let rawHealth = store.serviceHealth(for: .cleaner)
        if rawHealth.isBusy { return rawHealth.label }
        let selected = Set(cleaner.availableTargets.filter { store.config.cleaner.isTargetEnabled($0) })
        let clampedMinDays = max(1, store.config.cleaner.minUnusedDays)
        let matchesLastRun = cleaner.lastScannedMinDays == clampedMinDays && cleaner.lastScannedTargets == selected
        let selectedReports = cleaner.reports.filter { store.config.cleaner.isTargetEnabled($0.id) }
        let errorCount = selectedReports.reduce(0) { $0 + $1.errorCount }
        let skippedBusy = selectedReports.contains { $0.skippedBecauseBusy }

        guard matchesLastRun else {
            if cleaner.lastScannedMinDays != nil {
                return selected.isEmpty
                    ? "Select at least one cache target to scan."
                    : "Selection or age filter changed — scan again."
            }
            if cleaner.lastRunWasCancelled {
                return cleaner.lastActionWasClean
                    ? "Cleanup cancelled; some files may have been removed."
                    : "Scan cancelled."
            }
            return store.isEnabled(.cleaner) ? "Scan to check for old files." : fallbackWhenOff
        }

        if cleaner.lastRunWasCancelled {
            return cleaner.lastActionWasClean
                ? "Cleanup cancelled; some files may have been removed."
                : "Scan cancelled."
        }

        if cleaner.lastActionWasClean {
            if cleaner.lastCleanedBytes > 0 {
                let sizeStr = ByteCountFormatter.string(fromByteCount: cleaner.lastCleanedBytes, countStyle: .file)
                let base: String
                switch cleaner.lastCleanedMovedToTrash {
                case true: base = "Moved \(sizeStr) to Trash"
                case false: base = "Deleted \(sizeStr) permanently"
                case nil: base = "Removed \(sizeStr)"
                }
                if errorCount > 0 {
                    return "\(base) · \(errorCount) error\(errorCount == 1 ? "" : "s")"
                }
                return base
            }
            if cleaner.lastCleanedFiles > 0 {
                let fileNoun = cleaner.lastCleanedFiles == 1 ? "1 empty file" : "\(cleaner.lastCleanedFiles) empty files"
                let base: String
                switch cleaner.lastCleanedMovedToTrash {
                case true: base = "Moved \(fileNoun) to Trash"
                case false: base = "Deleted \(fileNoun) permanently"
                case nil: base = "Removed \(fileNoun)"
                }
                if errorCount > 0 {
                    return "\(base) · \(errorCount) error\(errorCount == 1 ? "" : "s")"
                }
                return base
            }
            if errorCount > 0 {
                return "Some files couldn't be removed."
            }
            if skippedBusy {
                return "Skipped — app appears to be running."
            }
            return fallbackWhenEmpty
        }

        let bytes = selectedReports.reduce(Int64(0)) { $0 + $1.remainingBytes }
        let files = selectedReports.reduce(0) { $0 + $1.eligibleFiles }
        if bytes > 0 {
            let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            if errorCount > 0 {
                return "\(formatted) ready to clean · \(errorCount) error\(errorCount == 1 ? "" : "s")"
            }
            return "\(formatted) ready to clean"
        }
        if files > 0 {
            let label = "\(files) empty file\(files == 1 ? "" : "s") ready to clean"
            return errorCount > 0 ? "\(label) · \(errorCount) error\(errorCount == 1 ? "" : "s")" : label
        }
        if errorCount > 0 {
            return "Some items couldn't be scanned."
        }
        if skippedBusy {
            return "Skipped — app appears to be running."
        }
        return cleaner.lastRunAt != nil ? fallbackWhenEmpty : (store.isEnabled(.cleaner) ? rawHealth.label : fallbackWhenOff)
    }
}
