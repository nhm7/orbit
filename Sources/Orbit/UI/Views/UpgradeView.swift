import SwiftUI

struct UpgradeView: View {
    @EnvironmentObject private var store: OrbitStore

    private var isAdvanced: Bool {
        store.configMode(for: .upgrade) == .advanced
    }

    private var eligibleCount: Int {
        store.upgrade.items.filter {
            if case .eligible = $0.status { return true }
            return false
        }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(tool: .upgrade)

            OrbitCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Security Cooldown: \(store.config.upgrade.cooldownHours)h")
                            .font(.headline)
                        Text("Only upgrades releases published more than \(store.config.upgrade.cooldownHours) hours ago.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Button {
                        Task { await store.upgrade.checkForUpdates(config: store.config.upgrade) }
                    } label: {
                        Label("Check Now", systemImage: "magnifyingglass")
                    }
                    .disabled(store.upgrade.health.isBusy)

                    Button {
                        Task { await store.upgrade.upgradeEligible(config: store.config.upgrade) }
                    } label: {
                        Label("Upgrade Ready (\(eligibleCount))", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(OrbitTheme.upgradeIndigo)
                    .disabled(eligibleCount == 0 || store.upgrade.health.isBusy)
                }
            }

            if let macLabel = store.upgrade.pendingMacOSUpdateLabel {
                OrbitCard {
                    HStack {
                        Image(systemName: "desktopcomputer.and.arrow.down")
                            .foregroundStyle(OrbitTheme.upgradeIndigo)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS Update Available")
                                .font(.headline)
                            Text(macLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Download") {
                            Task { await store.upgrade.initiateMacOSUpdateDownload() }
                        }
                        .controlSize(.small)
                        Button("Open Settings") {
                            store.upgrade.openMacOSSoftwareUpdateSettings()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Updates")
                            .font(.headline)
                        Spacer()
                        if let checked = store.upgrade.lastCheckedAt {
                            Text("Checked \(checked.formatted(date: .omitted, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if store.upgrade.items.isEmpty {
                        Text("No pending updates found. Click Check Now to inspect Homebrew, Claude Code CLI, npm, uv, and macOS.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(store.upgrade.items) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(item.source.label) · \(item.currentVersion) → \(item.targetVersion ?? item.latestVersion)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                statusBadge(item.status)
                            }
                            .padding(.vertical, 4)
                            if item.id != store.upgrade.items.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Managed Sources")
                        .font(.headline)
                    Toggle("Homebrew Formulae", isOn: binding(\.manageHomebrew))
                    Toggle("Homebrew Casks", isOn: binding(\.manageHomebrewCasks))
                    Toggle("Claude Code CLI", isOn: binding(\.manageClaudeCode))
                    Toggle("npm Global Packages", isOn: binding(\.manageNpmGlobal))
                    Toggle("uv Tools", isOn: binding(\.manageUvTools))
                    Toggle("macOS Software Updates", isOn: binding(\.checkMacOSUpdates))
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Advanced Upgrade Policy")
                            .font(.headline)

                        Stepper("Security cooldown: \(store.config.upgrade.cooldownHours) hours", value: bindingInt(\.cooldownHours), in: 1...168, step: 6)
                        Stepper("Check interval: \(store.config.upgrade.checkIntervalHours) hours", value: bindingInt(\.checkIntervalHours), in: 1...168)
                        Stepper("Remind for forgotten macOS update after \(store.config.upgrade.macOSReminderDays) days", value: bindingInt(\.macOSReminderDays), in: 1...30)

                        Toggle("Automatically upgrade eligible packages in background", isOn: binding(\.autoUpgradeEnabled))
                        Toggle("Only run scheduled checks on AC power", isOn: binding(\.onlyOnACPower))
                        Toggle("Auto-download forgotten macOS updates after reminder threshold", isOn: binding(\.autoInitiateMacOSUpdate))
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .upgrade)
            }
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: UpgradeItemStatus) -> some View {
        let color: Color = {
            switch status {
            case .eligible: return OrbitTheme.upgradeIndigo
            case .coolingDown: return OrbitTheme.powerAmber
            case .upgraded: return OrbitTheme.cleanerMint
            case .pendingMacOS: return OrbitTheme.syncBlue
            case .failed: return OrbitTheme.alertCoral
            }
        }()
        Text(status.label)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.12)))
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
