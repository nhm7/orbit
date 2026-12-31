import SwiftUI
import AppKit

struct PowerView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var copiedCommand = false

    private var isAdvanced: Bool {
        store.configMode(for: .power) == .advanced
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(tool: .power)

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Power Mode")
                        .font(.headline)

                    Picker("Preset", selection: Binding(
                        get: { store.config.power.preset },
                        set: { newPreset in
                            store.config.power.preset = newPreset
                            if newPreset != .off && !store.isEnabled(.power) {
                                store.setEnabled(true, for: .power)
                            } else {
                                store.saveAndApply(.power)
                            }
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
                        Divider()
                        Toggle("Keep system awake (background sync & tools stay running)", isOn: Binding(
                            get: { store.config.power.preventSystemSleep },
                            set: { store.config.power.preventSystemSleep = $0; store.saveAndApply(.power) }
                        ))
                        Toggle("Keep display awake", isOn: Binding(
                            get: { store.config.power.preventDisplaySleep },
                            set: { store.config.power.preventDisplaySleep = $0; store.saveAndApply(.power) }
                        ))
                    }

                    Divider()

                    HStack {
                        Text("Duration")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Picker("Duration", selection: Binding(
                            get: { store.config.power.durationMinutes },
                            set: { store.config.power.durationMinutes = $0; store.saveAndApply(.power) }
                        )) {
                            Text("Indefinitely (24×7)").tag(0)
                            Text("30 minutes").tag(30)
                            Text("1 hour").tag(60)
                            Text("2 hours").tag(120)
                            Text("4 hours").tag(240)
                            Text("8 hours").tag(480)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    if let until = store.power.activeUntil {
                        Text("Active until \(until.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(OrbitTheme.powerAmber)
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Background App Watchdog")
                            .font(.headline)
                        Spacer()
                        StatusPill(health: store.power.isGoogleDriveRunning ? .active : .idle)
                    }
                    Toggle("Monitor Google Drive process status", isOn: Binding(
                        get: { store.config.power.watchGoogleDriveApp },
                        set: { store.config.power.watchGoogleDriveApp = $0; store.saveAndApply(.power) }
                    ))
                    Toggle("Auto-relaunch Google Drive if it stops", isOn: Binding(
                        get: { store.config.power.autoRelaunchWatchedApps },
                        set: { store.config.power.autoRelaunchWatchedApps = $0; store.saveAndApply(.power) }
                    ))
                    .disabled(!store.config.power.watchGoogleDriveApp)
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Mac mini 24×7 System Power (pmset)")
                                .font(.headline)
                            Spacer()
                            Button("Refresh") {
                                Task { await store.power.refreshSystemPowerSnapshot() }
                            }
                            .controlSize(.small)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            metricBox("System Sleep", store.power.pmsetSnapshot.sleepMinutes)
                            metricBox("Display Sleep", store.power.pmsetSnapshot.displaySleepMinutes)
                            metricBox("Wake on LAN", store.power.pmsetSnapshot.wakeOnNetwork)
                            metricBox("Auto Restart", store.power.pmsetSnapshot.autoRestartOnPowerLoss)
                        }

                        Text("Recommended Mac mini command (prevents sleep, enables Wake on Network & Auto Restart after power loss):")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text(PowerManager.recommendedMacMiniCommand)
                            .font(.system(.caption, design: .monospaced))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                            .textSelection(.enabled)

                        HStack {
                            Button(copiedCommand ? "Copied!" : "Copy Command") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(PowerManager.recommendedMacMiniCommand, forType: .string)
                                copiedCommand = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedCommand = false }
                            }
                            .controlSize(.small)

                            Button("Apply 24×7 Profile…") {
                                Task { _ = await store.power.runAdminPmsetCommand(PowerManager.recommendedMacMiniCommand) }
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .tint(OrbitTheme.powerAmber)

                            Spacer()

                            Button("Revert Defaults…") {
                                Task { _ = await store.power.runAdminPmsetCommand(PowerManager.revertMacMiniCommand) }
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .power)
            }
        }
        .task {
            await store.power.refreshSystemPowerSnapshot()
        }
    }

    private func metricBox(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035)))
    }
}
