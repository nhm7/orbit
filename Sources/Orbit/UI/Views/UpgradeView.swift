import SwiftUI

struct UpgradeView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var showUpgradeConfirm = false

    private var isAdvanced: Bool {
        store.configMode(for: .upgrade) == .advanced
    }

    private var eligibleItems: [UpgradeItem] {
        store.upgrade.items.filter {
            if case .eligible = $0.status { return true }
            return false
        }
    }

    private var availableSources: [UpgradeSource] {
        UpgradeSource.allCases.filter { store.upgrade.installedSources.contains($0) }
    }

    private var hasCaskUpdates: Bool {
        eligibleItems.contains { $0.source == .homebrewCask }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .upgrade,
                explanation: "Checks the tools installed on this Mac and installs updates only after they've been out for a while, helping you avoid brand-new broken releases."
            )

            OrbitCard {
                ViewThatFits {
                    HStack(spacing: 12) {
                        summaryBlock
                        Spacer()
                        actionButtons
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        summaryBlock
                        actionButtons
                    }
                }
            }

            if let statusMessage = store.upgrade.statusMessage {
                OrbitCard {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(OrbitTheme.upgradeIndigo)
                        Text(statusMessage)
                            .font(.caption)
                    }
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
                            Text(store.upgrade.macOSUpdateDaysSeen > 0
                                 ? "\(macLabel) · waiting \(store.upgrade.macOSUpdateDaysSeen) days"
                                 : macLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Download") {
                            Task { await store.upgrade.initiateMacOSUpdateDownload() }
                        }
                        .controlSize(.small)
                        .disabled(store.upgrade.health.isBusy)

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
                            Text("Checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if store.upgrade.items.isEmpty {
                        Text(store.upgrade.lastCheckedAt == nil
                             ? "Haven't checked for updates yet. Click Check Now to look for updates across the tools installed on this Mac."
                             : "Everything is up to date.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(store.upgrade.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .center) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.medium))
                                        Text(versionLine(for: item))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 10)
                                    statusBadge(item.status)
                                }

                                if let err = item.status.errorDetail {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundStyle(OrbitTheme.alertCoral)
                                        .lineLimit(3)
                                        .textSelection(.enabled)
                                }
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
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Detected Tools on This Mac")
                            .font(.headline)
                        Text("Orbit only shows update sources that are installed here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(availableSources) { source in
                        Toggle(isOn: sourceBinding(source)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(source.label)
                                    .font(.subheadline.weight(.medium))
                                Text(source.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if source != availableSources.last {
                            Divider()
                        }
                    }

                    Divider()

                    Toggle("Install ready updates automatically in the background", isOn: binding(\.autoUpgradeEnabled))
                        .font(.subheadline)
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Advanced Schedule & Safety")
                            .font(.headline)

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait before installing new releases")
                                    .font(.subheadline.weight(.medium))
                                Text("Gives new updates time to catch early bugs or bad releases")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Wait period", selection: bindingInt(\.cooldownHours)) {
                                Text("12 hours").tag(12)
                                Text("24 hours").tag(24)
                                Text("48 hours").tag(48)
                                Text("3 days").tag(72)
                                Text("1 week").tag(168)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack {
                            Text("Check for updates")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Check interval", selection: bindingInt(\.checkIntervalHours)) {
                                Text("Every 6 hours").tag(6)
                                Text("Twice daily").tag(12)
                                Text("Daily").tag(24)
                                Text("Weekly").tag(168)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack {
                            Text("Remind about macOS update after")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Reminder days", selection: bindingInt(\.macOSReminderDays)) {
                                Text("2 days").tag(2)
                                Text("5 days").tag(5)
                                Text("1 week").tag(7)
                                Text("2 weeks").tag(14)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        Divider()

                        Toggle("Only run scheduled checks when plugged in", isOn: binding(\.onlyOnACPower))
                        Toggle("Automatically download waiting macOS updates after reminder period", isOn: binding(\.autoInitiateMacOSUpdate))
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .upgrade)
            }
        }
        .task {
            await store.upgrade.detectInstalledSources()
        }
        .confirmationDialog(
            "Install \(eligibleItems.count) Ready Update\(eligibleItems.count == 1 ? "" : "s")?",
            isPresented: $showUpgradeConfirm,
            titleVisibility: .visible
        ) {
            Button("Install Updates") {
                Task { await store.upgrade.upgradeEligible(config: store.config.upgrade, ignoreBattery: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(hasCaskUpdates
                 ? "Some updates are desktop apps and may briefly close and reopen while updating."
                 : "Orbit will update the \(eligibleItems.count) ready command-line tool\(eligibleItems.count == 1 ? "" : "s").")
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Wait \(store.config.upgrade.cooldownHours)h before installing new updates")
                .font(.headline)
            Text(store.config.upgrade.autoUpgradeEnabled
                 ? "Ready updates install automatically in the background."
                 : "Orbit checks and lets you approve updates manually.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button {
                Task { await store.upgrade.checkForUpdates(config: store.config.upgrade) }
            } label: {
                Label("Check Now", systemImage: "arrow.clockwise")
            }
            .disabled(store.upgrade.health.isBusy)

            Button {
                showUpgradeConfirm = true
            } label: {
                Label("Update Ready (\(eligibleItems.count))", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(OrbitTheme.upgradeIndigo)
            .disabled(eligibleItems.isEmpty || store.upgrade.health.isBusy)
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
    private func statusBadge(_ status: UpgradeItemStatus) -> some View {
        let color: Color = {
            switch status {
            case .eligible: return OrbitTheme.upgradeIndigo
            case .coolingDown: return OrbitTheme.statusAmber
            case .upgraded: return OrbitTheme.statusGreen
            case .pendingMacOS: return OrbitTheme.syncBlue
            case .failed: return OrbitTheme.alertCoral
            }
        }()
        Text(status.badgeText)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.12)))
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
