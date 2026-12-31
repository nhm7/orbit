import SwiftUI
import AppKit

struct PowerView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var copiedCommand = false
    @State private var showAlwaysOnConfirm = false
    @State private var showRestoreConfirm = false
    @State private var showPermanentSettings = false
    @State private var showTerminalCommand = false

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .power,
                explanation: "Stops your Mac from falling asleep while Orbit is running — handy for long downloads or keeping a Mac reachable all day."
            )

            OrbitCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: store.power.isAsserting ? "checkmark.circle.fill" : "moon.zzz")
                            .foregroundStyle(store.power.isAsserting ? OrbitTheme.statusGreen : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.power.activeSummary)
                                .font(.subheadline.weight(.medium))
                            if let until = store.power.activeUntil {
                                if until > Date() {
                                    Text("Turns off \(until, style: .relative) (\(until.formatted(date: .abbreviated, time: .shortened))).")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Turning off shortly…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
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
                                store.saveAndApply(.power)
                            }
                        )) {
                            ForEach(PowerPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(store.config.power.preset.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if store.config.power.preset == .custom {
                            Toggle("Keep Mac awake (apps keep running in the background)", isOn: Binding(
                                get: { store.config.power.preventSystemSleep },
                                set: { store.config.power.preventSystemSleep = $0; store.saveAndApply(.power) }
                            ))
                            Toggle("Keep screen awake", isOn: Binding(
                                get: { store.config.power.preventDisplaySleep },
                                set: { store.config.power.preventDisplaySleep = $0; store.saveAndApply(.power) }
                            ))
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
                                Text("Until turned off").tag(0)
                                Text("30 min").tag(30)
                                Text("1 hour").tag(60)
                                Text("2 hours").tag(120)
                                Text("4 hours").tag(240)
                                Text("8 hours").tag(480)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
            }

            OrbitCard {
                DisclosureGroup("Keep Mac awake when Orbit is not running", isExpanded: $showPermanentSettings) {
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
                        }

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            metricBox("Mac sleeps", store.power.pmsetSnapshot.sleepMinutes)
                            metricBox("Screen sleeps", store.power.pmsetSnapshot.displaySleepMinutes)
                            metricBox("Wake over network", store.power.pmsetSnapshot.wakeOnNetwork)
                            metricBox("Restart after power cut", store.power.pmsetSnapshot.autoRestartOnPowerLoss)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showAlwaysOnConfirm = true
                            } label: {
                                if store.power.isApplyingSystemProfile {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Turn On 24×7 Mode…")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(OrbitTheme.powerOrange)
                            .disabled(store.power.isApplyingSystemProfile)

                            Button("Set Suggested Defaults…") {
                                showRestoreConfirm = true
                            }
                            .disabled(store.power.isApplyingSystemProfile)
                        }

                        if let feedback = store.power.systemProfileFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(store.power.systemProfileIsError ? OrbitTheme.alertCoral : .secondary)
                        }

                        DisclosureGroup("Show Terminal command", isExpanded: $showTerminalCommand) {
                            VStack(alignment: .leading, spacing: 8) {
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
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedCommand = false }
                                }
                                .controlSize(.small)
                            }
                            .padding(.top, 6)
                        }
                        .font(.caption)
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
                .onChange(of: showPermanentSettings) { _, expanded in
                    if expanded {
                        Task { await store.power.refreshSystemPowerSnapshot() }
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .power)
            }
        }
        .confirmationDialog(
            "Turn On 24×7 Mode?",
            isPresented: $showAlwaysOnConfirm,
            titleVisibility: .visible
        ) {
            Button("Apply (Requires Password)") {
                Task { await store.power.applySystemProfile(alwaysOn: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When plugged in, your Mac will:\n• Never put the Mac or disks to sleep\n• Turn the screen off after 10 minutes\n• Wake up for network access\n• Restart automatically after a power cut")
        }
        .confirmationDialog(
            "Set Suggested Power Defaults?",
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible
        ) {
            Button("Apply (Requires Password)") {
                Task { await store.power.applySystemProfile(alwaysOn: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When plugged in, the Mac, disks and screen will sleep after 10 minutes. Wake over network and automatic restart will be turned off. This does not restore your previous settings.")
        }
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
        .accessibilityElement(children: .combine)
    }
}
