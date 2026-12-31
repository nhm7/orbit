import SwiftUI

struct UpgradeView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var showUpgradeConfirm = false
    @State private var showMoreOptions = false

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
                explanation: "Checks the apps and tools installed on this Mac and waits a bit before updating them, so newly released buggy versions are skipped."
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
                             ? "Haven't checked yet. Click Check Now to see available updates."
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

                    Toggle(isOn: binding(\.autoUpgradeEnabled)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Install updates automatically")
                                .font(.subheadline)
                            Text("If off, Orbit only checks and waits for you to click Update.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            OrbitCard {
                DisclosureGroup("More options", isExpanded: $showMoreOptions) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait before installing new updates")
                                    .font(.subheadline.weight(.medium))
                                Text("Skips brand-new releases until they've been out for a while")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Wait period", selection: bindingInt(\.cooldownHours)) {
                                Text("No wait").tag(0)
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
                            Text("Check automatically")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("Check interval", selection: bindingInt(\.checkIntervalHours)) {
                                Text("Every 6 hours").tag(6)
                                Text("Twice a day").tag(12)
                                Text("Once a day").tag(24)
                                Text("Once a week").tag(168)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack {
                            Text("Remind about macOS updates after")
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

                        Toggle("Only check when plugged into power", isOn: binding(\.onlyOnACPower))
                        Toggle("Download waiting macOS updates automatically after reminder", isOn: binding(\.autoInitiateMacOSUpdate))
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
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
                 : "Orbit will update the \(eligibleItems.count) ready tool\(eligibleItems.count == 1 ? "" : "s").")
        }
    }

    private var summaryBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(store.config.upgrade.cooldownHours == 0
                 ? "Installs updates right away"
                 : "Waits \(store.config.upgrade.cooldownHours) hours before installing new updates")
                .font(.headline)
            Text(store.config.upgrade.autoUpgradeEnabled
                 ? "Ready updates install automatically."
                 : "Orbit checks and waits for you to approve.")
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
                Label("Update (\(eligibleItems.count))", systemImage: "arrow.down.circle.fill")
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
