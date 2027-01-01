import SwiftUI
import AppKit
import Accessibility
import OrbitCore

struct PowerView: View {
    private enum PowerDialog {
        case alwaysOn
        case restore(canRestore: Bool, hasSaved: Bool, snapshot: PmsetACSnapshot?)

        var title: String {
            switch self {
            case .alwaysOn:
                return "Turn On 24×7 Mode?"
            case .restore(let canRestore, _, _):
                return canRestore ? "Restore Previous Power Settings?" : "Set Suggested Power Defaults?"
            }
        }
    }

    @EnvironmentObject private var store: OrbitStore
    @State private var copiedCommand = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var activeDialog: PowerDialog?

    private var statusIconName: String {
        switch store.power.health {
        case .active: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        default: return "moon.zzz"
        }
    }

    private var statusIconColor: Color {
        switch store.power.health {
        case .active: return OrbitTheme.statusGreen
        case .warning: return OrbitTheme.statusAmber
        case .error: return OrbitTheme.alertCoral
        default: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .power,
                explanation: "Stops your Mac from falling asleep while Orbit is running — handy for long downloads or keeping a Mac reachable all day."
            )

            OrbitCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: statusIconName)
                            .foregroundStyle(statusIconColor)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.power.activeSummary)
                                .font(.subheadline.weight(.medium))
                            if let until = store.power.activeUntil {
                                TimelineView(.explicit([until, until.addingTimeInterval(1)])) { context in
                                    if until > context.date {
                                        Text("Turns off in \(until, style: .relative) (\(until.formatted(date: .abbreviated, time: .shortened))).")
                                            .font(.caption)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Turning off shortly…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else if store.power.isAsserting {
                                Text("Works as long as Orbit is running.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        Text("What stays awake?")
                            .font(.headline)

                        Picker("Mode", selection: Binding(
                            get: { store.config.power.preset },
                            set: {
                                store.config.power.preset = $0
                                store.saveAndApply(.power, preservePowerDeadline: true)
                            }
                        )) {
                            ForEach(PowerPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .accessibilityLabel("What stays awake")

                        Text(store.config.power.preset.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if store.config.power.preset == .custom {
                            Toggle("Keep Mac awake (apps keep running in the background)", isOn: Binding(
                                get: { store.config.power.preventSystemSleep },
                                set: {
                                    store.config.power.preventSystemSleep = $0
                                    store.saveAndApply(.power, preservePowerDeadline: true)
                                }
                            ))
                            Toggle("Keep screen awake", isOn: Binding(
                                get: { store.config.power.preventDisplaySleep },
                                set: {
                                    store.config.power.preventDisplaySleep = $0
                                    store.saveAndApply(.power, preservePowerDeadline: true)
                                }
                            ))
                            if !store.config.power.preventSystemSleep && !store.config.power.preventDisplaySleep {
                                Text("Turn on at least one option above so Keep Awake can prevent sleep.")
                                    .font(.caption)
                                    .foregroundStyle(OrbitTheme.statusAmber)
                            }
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Keep awake for")
                                    .font(.subheadline.weight(.medium))
                                Text("Your Mac returns to its usual sleep settings afterward.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Duration", selection: Binding(
                                get: { store.config.power.durationMinutes },
                                set: { store.config.power.durationMinutes = $0; store.saveAndApply(.power) }
                            )) {
                                let presets = [0, 30, 60, 120, 240, 480]
                                Text("Until turned off").tag(0)
                                Text("30 min").tag(30)
                                Text("1 hour").tag(60)
                                Text("2 hours").tag(120)
                                Text("4 hours").tag(240)
                                Text("8 hours").tag(480)
                                if !presets.contains(store.config.power.durationMinutes) {
                                    Text("Custom (\(store.config.power.durationMinutes) min)").tag(store.config.power.durationMinutes)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Keep awake for")
                            .fixedSize()
                        }
                    }
                }
            }

            OrbitCard {
                DisclosureGroup("Keep Mac awake when Orbit is not running", isExpanded: $store.powerShowPermanentSettings) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top) {
                            Text("Changes your Mac's built-in power settings for when it's plugged in. Useful for a Mac mini that should run 24×7.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                Task { await store.power.refreshSystemPowerSnapshot() }
                            } label: {
                                if store.power.isRefreshingSnapshot {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text("Refresh")
                                }
                            }
                            .controlSize(.small)
                            .disabled(store.power.isRefreshingSnapshot)
                            .accessibilityLabel(store.power.isRefreshingSnapshot ? "Refreshing power settings" : "Refresh power settings")
                            .accessibilityHint("Reads current plugged-in power settings from macOS")
                            .help("Read current plugged-in power settings from macOS")
                        }

                        if store.power.snapshotReadFailed {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle")
                                    .foregroundStyle(OrbitTheme.statusAmber)
                                    .accessibilityHidden(true)
                                Text("Couldn't read plugged-in power settings from macOS. Click Refresh to try again.")
                                    .font(.caption)
                                    .foregroundStyle(OrbitTheme.statusAmber)
                            }
                        }

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            metricBox("Mac sleeps", store.power.pmsetSnapshot.sleepMinutes)
                            metricBox("Disks sleep", store.power.pmsetSnapshot.diskSleepMinutes)
                            metricBox("Screen sleeps", store.power.pmsetSnapshot.displaySleepMinutes)
                            metricBox("Wake over network", store.power.pmsetSnapshot.wakeOnNetwork)
                            metricBox("Restart after power cut", store.power.pmsetSnapshot.autoRestartOnPowerLoss)
                        }

                        let readOnlyBlocksBackup = store.configReadOnlyMessage != nil && !store.power.canRestoreSavedACSnapshot
                        HStack(spacing: 10) {
                            Button {
                                activeDialog = .alwaysOn
                            } label: {
                                if store.power.applyingSystemAction == .turnOn {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Applying…")
                                    }
                                } else {
                                    Text("Turn On 24×7 Mode…")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(OrbitTheme.powerButtonTint)
                            .disabled(store.power.isApplyingSystemProfile || readOnlyBlocksBackup)
                            .help(readOnlyBlocksBackup ? "Orbit can't save a backup while your settings file is read-only." : "")
                            .accessibilityHint(readOnlyBlocksBackup ? "Orbit can't save a backup while your settings file is read-only." : "Opens confirmation to update plugged-in macOS power settings")

                            Button {
                                activeDialog = .restore(
                                    canRestore: store.power.canRestoreSavedACSnapshot,
                                    hasSaved: store.power.hasSavedACSnapshot,
                                    snapshot: store.power.savedACSnapshot
                                )
                            } label: {
                                if store.power.applyingSystemAction == .restore {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Restoring…")
                                    }
                                } else {
                                    Text(store.power.canRestoreSavedACSnapshot ? "Restore Previous Settings…" : "Set Suggested Defaults…")
                                }
                            }
                            .disabled(store.power.isApplyingSystemProfile)
                            .accessibilityHint("Opens confirmation to restore plugged-in macOS power settings")
                        }

                        if let feedback = store.power.systemProfileFeedback {
                            let iconName = store.power.systemProfileIsError
                                ? "exclamationmark.circle.fill"
                                : (store.power.systemProfileWasCancelled ? "info.circle" : "checkmark.circle")
                            let tint: Color = store.power.systemProfileIsError
                                ? OrbitTheme.alertCoral
                                : (store.power.systemProfileWasCancelled ? .secondary : OrbitTheme.statusGreen)
                            HStack(spacing: 6) {
                                Image(systemName: iconName)
                                    .foregroundStyle(tint)
                                    .accessibilityHidden(true)
                                Text(feedback)
                                    .font(.caption)
                                    .foregroundStyle(tint)
                                    .textSelection(.enabled)
                            }
                        }

                        DisclosureGroup("Show Terminal command", isExpanded: $store.powerShowTerminalCommand) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Running this command manually will not save a backup for Orbit's Restore button.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(PowerManager.recommendedAlwaysOnCommand)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                                    .textSelection(.enabled)

                                Button(copiedCommand ? "Copied!" : "Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(PowerManager.recommendedAlwaysOnCommand, forType: .string)
                                    copiedCommand = true
                                    AccessibilityNotification.Announcement("Copied Terminal command").post()
                                    copyResetTask?.cancel()
                                    copyResetTask = Task { @MainActor in
                                        try? await Task.sleep(for: .seconds(2))
                                        if !Task.isCancelled {
                                            copiedCommand = false
                                        }
                                    }
                                }
                                .controlSize(.small)
                                .accessibilityLabel(copiedCommand ? "Copied Terminal command" : "Copy Terminal command")
                            }
                            .padding(.top, 6)
                        }
                        .font(.caption)
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
                .onChange(of: store.powerShowPermanentSettings) { _, expanded in
                    if expanded {
                        Task { await store.power.refreshSystemPowerSnapshot() }
                    } else {
                        store.power.systemProfileFeedback = nil
                    }
                }
                .onChange(of: store.power.systemProfileFeedback) { _, message in
                    if let message, !message.isEmpty {
                        AccessibilityNotification.Announcement(message).post()
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .power)
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .task {
            if store.powerShowPermanentSettings {
                await store.power.refreshSystemPowerSnapshot()
            }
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
            Button("Apply (Requires Password)") {
                switch dialog {
                case .alwaysOn:
                    Task { await store.power.applySystemProfile(alwaysOn: true) }
                case .restore:
                    Task { await store.power.applySystemProfile(alwaysOn: false) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { dialog in
            Text(dialogMessage(for: dialog))
        }
    }

    private func dialogMessage(for dialog: PowerDialog) -> String {
        switch dialog {
        case .alwaysOn:
            return "Orbit backs up your current plugged-in settings first (aborting if backup fails), then updates the plugged-in power settings supported on this Mac to:\n• Never put the Mac or disks to sleep\n• Turn the screen off after 10 minutes\n• Wake up for network access\n• Restart automatically after a power cut\n\nSettings not reported by this Mac are left unchanged."
        case .restore(let canRestore, let hasSaved, let snapshot):
            return restoreConfirmMessage(canRestore: canRestore, hasSaved: hasSaved, snapshot: snapshot)
        }
    }

    private func restoreConfirmMessage(canRestore: Bool, hasSaved: Bool, snapshot: PmsetACSnapshot?) -> String {
        guard canRestore, let snapshot else {
            let reason = hasSaved
                ? "The saved backup could not be validated, so suggested defaults will be applied instead."
                : "No prior backup was found."
            return "Updates supported plugged-in power settings to suggested defaults (Mac, disks, and screen sleep after 10 minutes; wake over network and automatic restart off). Settings not reported by this Mac are left unchanged. \(reason)"
        }
        let parts: [String] = [
            snapshot.sleep.map { "Mac sleeps \($0 == 0 ? "Never" : "\($0)m")" },
            snapshot.disksleep.map { "Disks sleep \($0 == 0 ? "Never" : "\($0)m")" },
            snapshot.displaysleep.map { "Screen sleeps \($0 == 0 ? "Never" : "\($0)m")" },
            snapshot.womp.map { "wake on network \($0 == 1 ? "On" : "Off")" },
            snapshot.autorestart.map { "auto-restart \($0 == 1 ? "On" : "Off")" }
        ].compactMap { $0 }
        let omittedNote = parts.count < 5 ? " Settings not present in the backup remain unchanged." : ""
        return "Restores the plugged-in settings saved \(snapshot.capturedAt.formatted(date: .abbreviated, time: .shortened)): \(parts.joined(separator: ", ")).\(omittedNote)"
    }

    private func metricBox(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Text(value)
                .font(.subheadline.weight(.semibold))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value == "—" ? "Unavailable" : value)")
    }
}
