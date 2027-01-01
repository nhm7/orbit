import SwiftUI
import AppKit
import Accessibility
import OrbitCore

struct UpgradeView: View {
    private enum UpgradeDialog {
        case autoUpgradeNoWait(removingCooldown: Bool)
        case enableAutoChecksNoWait
        case installUpdates(ids: Set<String>, count: Int, message: String, configSnapshot: UpgradeConfig)
        case downloadMacOS(isMacOS: Bool)

        var title: String {
            switch self {
            case .autoUpgradeNoWait(let removingCooldown):
                return removingCooldown ? "Remove Wait Period for Automatic Updates?" : "Enable Automatic Updates With No Wait Period?"
            case .enableAutoChecksNoWait:
                return "Turn On Automatic Checks With No Wait Period?"
            case .installUpdates(_, let count, _, _):
                return "Install \(count) Selected Update\(count == 1 ? "" : "s")?"
            case .downloadMacOS(let isMacOS):
                return isMacOS ? "Download macOS Update?" : "Download Software Update?"
            }
        }
    }

    @EnvironmentObject private var store: OrbitStore
    @State private var activeDialog: UpgradeDialog?

    private var toolItems: [UpgradeItem] {
        store.upgrade.enabledItems.filter { $0.source != .macOS }
    }

    private var isManualClaudeCode: Bool {
        store.upgrade.claudeCodeInstallMethod != .npm
    }

    private var isConfirmedNativeClaudeCode: Bool {
        store.upgrade.claudeCodeInstallMethod == .native
    }

    private var installableItems: [UpgradeItem] {
        store.upgrade.installableEligibleItems
    }

    private var eligibleItems: [UpgradeItem] {
        installableItems.filter { !store.deselectedUpgradeIDs.contains($0.id) }
    }

    private var selectedIDs: Set<String> {
        Set(eligibleItems.map(\.id))
    }

    private var availableSources: [UpgradeSource] {
        UpgradeSource.allCases.filter { store.upgrade.installedSources.contains($0) }
    }

    private var hasAnyEnabledSource: Bool {
        availableSources.contains { sourceBinding($0).wrappedValue }
    }

    private var hasCaskUpdates: Bool {
        eligibleItems.contains { $0.source == .homebrewCask }
    }

    private var hasHomebrewUpdates: Bool {
        eligibleItems.contains { $0.source == .homebrew || $0.source == .homebrewCask }
    }

    private var hasPinnedUpdates: Bool {
        eligibleItems.contains { $0.source == .npmGlobal || $0.source == .uvTools || ($0.source == .claudeCode && !isManualClaudeCode) }
    }

    private var isBusy: Bool {
        store.isBusy(for: .upgrade)
    }

    private var upgradeConfirmMessage: String {
        var notes: [String] = []
        if hasCaskUpdates {
            notes.append("Some apps may close while updating.")
        }
        if hasHomebrewUpdates {
            notes.append("Homebrew may install a newer version than the one checked.")
        }
        if hasPinnedUpdates {
            notes.append("Selected npm, uv, and npm-installed Claude Code updates install the checked version.")
        }
        notes.append("Review the results after updating.")
        return notes.joined(separator: " ")
    }

    private var emptyUpdatesMessage: String {
        if isBusy { return store.serviceHealth(for: .upgrade).label }
        if !hasAnyEnabledSource { return "Select at least one tool below to check for updates." }
        if store.upgrade.lastCheckedAt == nil { return "Haven't checked yet. Click Check Now to see available updates." }
        if store.upgrade.statusIsWarning { return "Some checks may not have finished. See the message above." }
        if store.config.upgrade.checkMacOSUpdates && store.upgrade.pendingMacOSUpdateLabel != nil {
            return "No app or command-line tool updates found."
        }
        return "No updates found."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .upgrade,
                explanation: "Checks supported apps and tools for updates. A waiting period gives new releases time to settle, but cannot guarantee they are trouble-free.",
                onToggleEnabled: { newValue in
                    if newValue && store.config.upgrade.autoUpgradeEnabled && store.config.upgrade.cooldownHours < 1 {
                        activeDialog = .enableAutoChecksNoWait
                    } else {
                        store.setEnabled(newValue, for: .upgrade)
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

            if let statusMessage = store.upgrade.statusMessage {
                let isWarning = store.upgrade.statusIsWarning
                OrbitCard {
                    HStack(spacing: 8) {
                        Image(systemName: isWarning ? "exclamationmark.triangle" : "info.circle")
                            .foregroundStyle(isWarning ? OrbitTheme.statusAmber : OrbitTheme.upgradeIndigoText)
                            .accessibilityHidden(true)
                        Text(statusMessage)
                            .font(.caption)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        if isWarning {
                            ViewLogButton(
                                category: "Upgrades",
                                accessibilityLabel: "View Upgrades log"
                            )
                        }
                        Button {
                            store.upgrade.clearStatusMessage()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Dismiss message")
                        .accessibilityLabel("Dismiss message")
                    }
                }
            }

            if store.config.upgrade.checkMacOSUpdates, let macLabel = store.upgrade.pendingMacOSUpdateLabel {
                let alreadyDownloaded = store.upgrade.isMacOSUpdateDownloaded
                let isDownloading = store.upgrade.isDownloadingMacOS
                let isMacOS = UpgradeService.isMacOSUpdateLabel(macLabel)
                OrbitCard {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            macOSUpdateIdentity(macLabel: macLabel, isMacOS: isMacOS, alreadyDownloaded: alreadyDownloaded, isDownloading: isDownloading)
                            Spacer()
                            macOSUpdateButtons(isMacOS: isMacOS, alreadyDownloaded: alreadyDownloaded, isDownloading: isDownloading).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            macOSUpdateIdentity(macLabel: macLabel, isMacOS: isMacOS, alreadyDownloaded: alreadyDownloaded, isDownloading: isDownloading)
                            macOSUpdateButtons(isMacOS: isMacOS, alreadyDownloaded: alreadyDownloaded, isDownloading: isDownloading)
                        }
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Updates")
                            .font(.headline)
                        if installableItems.count >= 2 {
                            Button(eligibleItems.count == installableItems.count ? "Select None" : "Select All") {
                                if eligibleItems.count == installableItems.count {
                                    store.deselectedUpgradeIDs.formUnion(installableItems.map(\.id))
                                } else {
                                    store.deselectedUpgradeIDs.subtract(installableItems.map(\.id))
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                            .disabled(isBusy)
                        }
                        Spacer()
                        if let checked = store.upgrade.lastCheckedAt {
                            Text("Checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if toolItems.isEmpty {
                        Text(emptyUpdatesMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(toolItems) { item in
                            let isSelectable: Bool = {
                                if case .eligible = item.status {
                                    return store.upgrade.isInstallableItem(item)
                                }
                                return false
                            }()
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .center, spacing: 8) {
                                    if isSelectable {
                                        Toggle(isOn: Binding(
                                            get: { !store.deselectedUpgradeIDs.contains(item.id) },
                                            set: { selected in
                                                if selected {
                                                    store.deselectedUpgradeIDs.remove(item.id)
                                                } else {
                                                    store.deselectedUpgradeIDs.insert(item.id)
                                                }
                                            }
                                        )) {
                                            Text("Select \(item.name)")
                                        }
                                        .toggleStyle(.checkbox)
                                        .labelsHidden()
                                        .disabled(isBusy)
                                        .accessibilityLabel("Include \(item.name) in update")
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.medium))
                                        Text(versionLine(for: item))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if item.source == .claudeCode && isManualClaudeCode {
                                            if isConfirmedNativeClaudeCode {
                                                HStack(spacing: 6) {
                                                    Text("Orbit cannot update this install automatically. Run \"claude update\" in Terminal.")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                    CopyButton(
                                                        textToCopy: "claude update",
                                                        accessibilityTitle: "claude update command",
                                                        useLinkStyle: true
                                                    )
                                                    .font(.caption2)
                                                    .fixedSize()
                                                }
                                            } else {
                                                Text("Orbit cannot update this install automatically. Update using the installer or package manager you originally used.")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    Spacer(minLength: 10)
                                    statusBadge(for: item)
                                }

                                if let err = item.status.errorDetail {
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(err)
                                            .font(.caption2)
                                            .foregroundStyle(OrbitTheme.alertCoral)
                                            .lineLimit(3)
                                            .textSelection(.enabled)
                                        Spacer(minLength: 4)
                                        ViewLogButton(
                                            category: "Upgrades",
                                            accessibilityLabel: "View log for \(item.name)",
                                            font: .caption2
                                        )
                                    }
                                }
                            }
                            .padding(.vertical, 4)

                            if item.id != toolItems.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("What to check")
                            .font(.headline)
                        Text("Only tools installed on this Mac are shown.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(availableSources) { source in
                        Toggle(isOn: sourceBinding(source)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.label)
                                    .font(.subheadline.weight(.medium))
                                Text(source == .claudeCode && isManualClaudeCode
                                     ? (isConfirmedNativeClaudeCode
                                         ? "Checks version updates read-only (update with claude update)"
                                         : "Checks version updates read-only (update manually)")
                                     : source.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(isBusy)
                        if source != availableSources.last {
                            Divider()
                        }
                    }

                    Divider()

                    Toggle(isOn: Binding(
                        get: { store.config.upgrade.autoUpgradeEnabled },
                        set: { newValue in
                            if newValue && store.config.upgrade.cooldownHours < 1 {
                                activeDialog = .autoUpgradeNoWait(removingCooldown: false)
                            } else {
                                store.config.upgrade.autoUpgradeEnabled = newValue
                                store.saveAndApply(.upgrade)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Install updates automatically")
                                .font(.subheadline)
                            Text("Only npm and uv tools install automatically. Homebrew and Claude Code updates need your approval.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(isBusy)
                    if store.isEnabled(.upgrade) && store.config.upgrade.onlyOnACPower && !store.isOnACPower {
                        Text("On battery power — scheduled checks and installs will wait until plugged in.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            OrbitCard {
                DisclosureGroup("More options", isExpanded: $store.upgradeShowMoreOptions) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait before installing new updates")
                                    .font(.subheadline.weight(.medium))
                                Text("npm, uv, and Claude Code wait from each release's publish date. For Homebrew, the wait starts when Orbit first sees an update, and manual Homebrew updates install the latest available version.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Wait period", selection: Binding(
                                get: { store.config.upgrade.cooldownHours },
                                set: { newValue in
                                    if newValue < 1 && store.config.upgrade.autoUpgradeEnabled {
                                        activeDialog = .autoUpgradeNoWait(removingCooldown: true)
                                    } else {
                                        store.config.upgrade.cooldownHours = newValue
                                        store.saveAndApply(.upgrade)
                                    }
                                }
                            )) {
                                let presets = [0, 12, 24, 48, 72, 168]
                                Text("No wait").tag(0)
                                Text("12 hours").tag(12)
                                Text("24 hours").tag(24)
                                Text("48 hours").tag(48)
                                Text("3 days").tag(72)
                                Text("1 week").tag(168)
                                if !presets.contains(store.config.upgrade.cooldownHours) {
                                    Text("Custom (\(store.config.upgrade.cooldownHours) hours)").tag(store.config.upgrade.cooldownHours)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Wait before installing new updates")
                            .fixedSize()
                            .disabled(isBusy)
                        }

                        HStack {
                            Text("Check automatically")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Check interval", selection: bindingInt(\.checkIntervalHours)) {
                                let presets = [1, 6, 12, 24, 168]
                                Text("Every hour").tag(1)
                                Text("Every 6 hours").tag(6)
                                Text("Twice a day").tag(12)
                                Text("Once a day").tag(24)
                                Text("Once a week").tag(168)
                                if !presets.contains(store.config.upgrade.checkIntervalHours) {
                                    Text("Custom (\(store.config.upgrade.checkIntervalHours) hours)").tag(store.config.upgrade.checkIntervalHours)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Check automatically")
                            .fixedSize()
                            .disabled(isBusy)
                        }

                        HStack {
                            Text("Remind about macOS updates after")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(store.config.upgrade.checkMacOSUpdates ? .primary : .secondary)
                            Spacer()
                            Picker("Reminder days", selection: bindingInt(\.macOSReminderDays)) {
                                let presets = [1, 2, 5, 7, 14]
                                Text("1 day").tag(1)
                                Text("2 days").tag(2)
                                Text("5 days").tag(5)
                                Text("1 week").tag(7)
                                Text("2 weeks").tag(14)
                                if !presets.contains(store.config.upgrade.macOSReminderDays) {
                                    Text("Custom (\(store.config.upgrade.macOSReminderDays) days)").tag(store.config.upgrade.macOSReminderDays)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Remind about macOS updates after")
                            .fixedSize()
                            .disabled(isBusy || !store.config.upgrade.checkMacOSUpdates)
                        }

                        Divider()

                        Toggle("Only run scheduled checks and installs when plugged into power", isOn: binding(\.onlyOnACPower))
                            .disabled(isBusy)
                        let days = max(1, store.config.upgrade.macOSReminderDays)
                        Toggle("Download waiting macOS updates automatically after \(days) day\(days == 1 ? "" : "s") during scheduled checks", isOn: binding(\.autoInitiateMacOSUpdate))
                            .disabled(isBusy || !store.config.upgrade.checkMacOSUpdates)
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
            }

            OrbitCard {
                MenuBarPinToggle(tool: .upgrade)
            }
        }
        .onAppear {
            consumePendingConfirmation()
        }
        .onChange(of: store.pendingConfirmation) { _, _ in
            consumePendingConfirmation()
        }
        .task {
            await store.upgrade.detectInstalledSources()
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
            case .autoUpgradeNoWait(let removingCooldown):
                Button(removingCooldown ? "Set No Wait" : "Turn On") {
                    if removingCooldown {
                        store.config.upgrade.cooldownHours = 0
                    } else {
                        store.config.upgrade.autoUpgradeEnabled = true
                    }
                    store.saveAndApply(.upgrade)
                }
                Button("Cancel", role: .cancel) {}
            case .enableAutoChecksNoWait:
                Button("Turn On Automatic Checks") {
                    store.setEnabled(true, for: .upgrade)
                }
                Button("Cancel", role: .cancel) {}
            case .installUpdates(let ids, _, _, let configSnapshot):
                Button("Install Updates") {
                    Task { await store.upgrade.upgradeEligible(config: configSnapshot, selectedIDs: ids, ignoreBattery: true) }
                }
                Button("Cancel", role: .cancel) {}
            case .downloadMacOS:
                Button("Download") {
                    store.upgrade.initiateMacOSUpdateDownload()
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { dialog in
            Text(dialogMessage(for: dialog))
        }
    }

    private func consumePendingConfirmation() {
        guard store.pendingConfirmation == .enableUpgradeAutoChecksNoWait else { return }
        store.pendingConfirmation = nil
        if !store.isEnabled(.upgrade) && store.config.upgrade.autoUpgradeEnabled && store.config.upgrade.cooldownHours < 1 {
            activeDialog = .enableAutoChecksNoWait
        }
    }

    private func macOSUpdateIdentity(macLabel: String, isMacOS: Bool, alreadyDownloaded: Bool, isDownloading: Bool) -> some View {
        HStack {
            Image(systemName: "desktopcomputer.and.arrow.down")
                .foregroundStyle(OrbitTheme.upgradeIndigoText)
                .font(.title3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(isMacOS ? "macOS Update Available" : "Software Update Available")
                    .font(.headline)
                let base = store.upgrade.macOSUpdateDaysSeen > 0
                    ? "\(macLabel) · detected \(store.upgrade.macOSUpdateDaysSeen) day\(store.upgrade.macOSUpdateDaysSeen == 1 ? "" : "s") ago"
                    : macLabel
                let stateSuffix = isDownloading ? " · downloading…" : (alreadyDownloaded ? " · downloaded" : "")
                Text("\(base)\(stateSuffix)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func macOSUpdateButtons(isMacOS: Bool, alreadyDownloaded: Bool, isDownloading: Bool) -> some View {
        HStack(spacing: 8) {
            if isDownloading {
                ProgressView().controlSize(.small)
                Button("Cancel") {
                    store.upgrade.cancelMacOSDownload()
                }
                .controlSize(.small)
                .accessibilityLabel("Cancel macOS update download")
            } else if !alreadyDownloaded {
                Button("Download…") {
                    activeDialog = .downloadMacOS(isMacOS: isMacOS)
                }
                .controlSize(.small)
                .help("Download the update in the background")
            }

            Button("Open System Settings") {
                store.upgrade.openMacOSSoftwareUpdateSettings()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(OrbitTheme.upgradeButtonTint)
            .accessibilityHint("Opens Software Update in System Settings")
        }
    }

    private func dialogMessage(for dialog: UpgradeDialog) -> String {
        switch dialog {
        case .autoUpgradeNoWait, .enableAutoChecksNoWait:
            return "Ready npm and uv releases will install immediately during scheduled checks without waiting for new releases to settle."
        case .installUpdates(_, _, let message, _):
            return message
        case .downloadMacOS(let isMacOS):
            let updateName = isMacOS ? "the pending macOS update" : "the pending software update"
            return "This runs macOS Software Update in the background to download \(updateName). You will still review and install it in System Settings."
        }
    }

    private var summaryBlock: some View {
        let waitText = UpgradePolicy.formatWaitDuration(hours: store.config.upgrade.cooldownHours)
        return VStack(alignment: .leading, spacing: 2) {
            Text(store.config.upgrade.cooldownHours < 1 ? "No wait before updating" : "Wait \(waitText) before updating")
                .font(.headline)
            Text(!hasAnyEnabledSource
                 ? "Select at least one tool below to check for updates."
                 : (!store.isEnabled(.upgrade)
                    ? "Automatic checks are off. Click Check Now to check manually."
                    : (store.config.upgrade.autoUpgradeEnabled
                       ? "Ready npm and uv updates install automatically; other updates need approval."
                       : "Orbit checks automatically and waits for you to approve.")))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var actionButtons: some View {
        let checkDisabledReason: String? = isBusy
            ? "Update check or install is currently running"
            : (!hasAnyEnabledSource ? "Select at least one tool below to check" : nil)
        let updateDisabledReason: String? = isBusy
            ? "Another update task is currently running"
            : (installableItems.isEmpty
                ? "No installable updates are ready yet"
                : (eligibleItems.isEmpty ? "Select at least one ready update below" : nil))
        return HStack(spacing: 8) {
            if isBusy {
                ProgressView().controlSize(.small)
                Text(store.serviceHealth(for: .upgrade).label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Cancel") {
                    store.upgrade.cancelActiveRun()
                }
                .controlSize(.small)
            }

            Button {
                Task { await store.upgrade.checkForUpdates(config: store.config.upgrade) }
            } label: {
                Label("Check Now", systemImage: "arrow.clockwise")
            }
            .disabled(checkDisabledReason != nil)
            .help(checkDisabledReason ?? "Check selected tools for updates now")
            .accessibilityHint(checkDisabledReason ?? "Check selected tools for updates now")

            Button {
                activeDialog = .installUpdates(
                    ids: selectedIDs,
                    count: eligibleItems.count,
                    message: upgradeConfirmMessage,
                    configSnapshot: store.config.upgrade
                )
            } label: {
                Label("Update (\(eligibleItems.count))…", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(OrbitTheme.upgradeButtonTint)
            .disabled(updateDisabledReason != nil)
            .help(updateDisabledReason ?? "Review and install selected ready updates")
            .accessibilityHint(updateDisabledReason ?? "Review and install selected ready updates")
        }
    }

    private func versionLine(for item: UpgradeItem) -> String {
        let base = "\(item.source.label) · \(item.currentVersion) → \(item.targetVersion ?? item.latestVersion)"
        if item.hasNewerWaitingVersion {
            return "\(base) (newer \(item.latestVersion) still waiting)"
        }
        return base
    }

    @ViewBuilder
    private func statusBadge(for item: UpgradeItem) -> some View {
        let isManualClaude: Bool = {
            if case .eligible = item.status, !store.upgrade.isInstallableItem(item) {
                return true
            }
            return false
        }()
        let text = isManualClaude ? "Manual" : item.status.badgeText
        let color: Color = {
            if isManualClaude { return .secondary }
            switch item.status {
            case .eligible: return OrbitTheme.upgradeIndigoText
            case .coolingDown: return OrbitTheme.statusAmber
            case .upgraded: return OrbitTheme.statusGreen
            case .failed: return OrbitTheme.alertCoral
            }
        }()
        let manualNote: String = {
            guard isManualClaude else { return "" }
            return isConfirmedNativeClaudeCode
                ? "Orbit cannot update this Claude Code install automatically. Run \"claude update\" in Terminal."
                : "Orbit cannot update this Claude Code install automatically. Update using the installer or package manager you originally used."
        }()
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.10)))
            .help(manualNote)
            .accessibilityHint(manualNote)
    }

    private func sourceBinding(_ source: UpgradeSource) -> Binding<Bool> {
        switch source {
        case .homebrew: return binding(\.manageHomebrew)
        case .homebrewCask: return binding(\.manageHomebrewCasks)
        case .claudeCode: return binding(\.manageClaudeCode)
        case .npmGlobal: return binding(\.manageNpmGlobal)
        case .uvTools: return binding(\.manageUvTools)
        case .macOS: return binding(\.checkMacOSUpdates)
        }
    }

    private func binding(_ keyPath: WritableKeyPath<UpgradeConfig, Bool>) -> Binding<Bool> {
        Binding(
            get: { store.config.upgrade[keyPath: keyPath] },
            set: { store.config.upgrade[keyPath: keyPath] = $0; store.saveAndApply(.upgrade) }
        )
    }

    private func bindingInt(_ keyPath: WritableKeyPath<UpgradeConfig, Int>) -> Binding<Int> {
        Binding(
            get: { store.config.upgrade[keyPath: keyPath] },
            set: { store.config.upgrade[keyPath: keyPath] = $0; store.saveAndApply(.upgrade) }
        )
    }
}
