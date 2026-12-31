import SwiftUI
import AppKit

struct PowerView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var copiedCommand = false
    @State private var showAlwaysOnConfirm = false
    @State private var showRestoreConfirm = false
    @State private var showTerminalCommand = false

    private var isAdvanced: Bool {
        store.configMode(for: .power) == .advanced
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .power,
                explanation: "Temporarily stops macOS from going to sleep while Orbit is open — useful for long tasks or keeping a desktop Mac reachable 24×7."
            )

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: store.power.isAsserting ? "checkmark.circle.fill" : "moon.zzz")
                            .foregroundStyle(store.power.isAsserting ? OrbitTheme.statusGreen : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.power.activeSummary)
                                .font(.subheadline.weight(.medium))
                            if let until = store.power.activeUntil {
                                Text("Turns off automatically in \(until, style: .relative) (\(until.formatted(date: .abbreviated, time: .shortened))).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if store.power.isAsserting {
                                Text("Orbit must stay open for Keep Awake to remain active.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        Text("What should stay awake?")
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
                        .disabled(!store.isEnabled(.power))

                        Text(store.config.power.preset.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if store.config.power.preset == .custom {
                            Toggle("Keep Mac awake (background tasks keep running)", isOn: Binding(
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
                                Text("Stop automatically after")
                                    .font(.subheadline.weight(.medium))
                                Text("Keep Awake turns itself off when the timer ends.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Duration", selection: Binding(
                                get: { store.config.power.durationMinutes },
                                set: { store.config.power.durationMinutes = $0; store.saveAndApply(.power) }
                            )) {
                                Text("Until turned off").tag(0)
                                Text("30 minutes").tag(30)
                                Text("1 hour").tag(60)
                                Text("2 hours").tag(120)
                                Text("4 hours").tag(240)
                                Text("8 hours").tag(480)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                    .opacity(store.isEnabled(.power) ? 1 : 0.6)
                    .disabled(!store.isEnabled(.power))
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Always-On Mac Settings (Plugged In)")
                                    .font(.headline)
                                Text("macOS system defaults saved when your Mac is plugged into power. These persist even if Orbit quits.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Refresh") {
                                Task { await store.power.refreshSystemPowerSnapshot() }
                            }
                            .controlSize(.small)
                        }

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                            metricBox("Mac Sleep", store.power.pmsetSnapshot.sleepMinutes)
                            metricBox("Screen Sleep", store.power.pmsetSnapshot.displaySleepMinutes)
                            metricBox("Wake for Network", store.power.pmsetSnapshot.wakeOnNetwork)
                            metricBox("Start After Power Loss", store.power.pmsetSnapshot.autoRestartOnPowerLoss)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showAlwaysOnConfirm = true
                            } label: {
                                if store.power.isApplyingSystemProfile {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Apply Always-On Profile…")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(OrbitTheme.powerOrange)
                            .disabled(store.power.isApplyingSystemProfile)

                            Button("Restore Suggested Defaults…") {
                                showRestoreConfirm = true
                            }
                            .disabled(store.power.isApplyingSystemProfile)
                        }

                        if let feedback = store.power.systemProfileFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        DisclosureGroup("Show Terminal Command", isExpanded: $showTerminalCommand) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(PowerManager.recommendedAlwaysOnCommand)
                                    .font(.system(.caption, design: .monospaced))
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                                    .textSelection(.enabled)

                                Button(copiedCommand ? "Copied!" : "Copy Command") {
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
                        .foregroundStyle(.secondary)
                    }
                }
                .task {
                    await store.power.refreshSystemPowerSnapshot()
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .power)
            }
        }
        .confirmationDialog(
            "Apply Always-On Power Settings?",
            isPresented: $showAlwaysOnConfirm,
            titleVisibility: .visible
        ) {
            Button("Apply (Requires Password)") {
                Task { await store.power.applySystemProfile(alwaysOn: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When plugged into power, macOS will be set to:\n• Never sleep\n• Turn screen off after 10 minutes\n• Wake for network access\n• Restart automatically after a power outage")
        }
        .confirmationDialog(
            "Restore Suggested Default Settings?",
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible
        ) {
            Button("Restore Defaults (Requires Password)") {
                Task { await store.power.applySystemProfile(alwaysOn: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When plugged into power, macOS will be set to sleep after 10 minutes and disable network wake and automatic restart.")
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
    }
}
