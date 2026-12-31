import SwiftUI
import AppKit

struct ActivityLogView: View {
    @EnvironmentObject private var store: OrbitStore

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Activity")
                        .font(.title2.weight(.semibold))
                    Text("Recent events across all Orbit tools.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Log File") {
                    NSWorkspace.shared.activateFileViewerSelecting([store.logger.logFileURL])
                }
                .controlSize(.small)

                Button("Clear") {
                    store.logger.clear()
                }
                .controlSize(.small)
            }

            OrbitCard {
                if store.logger.entries.isEmpty {
                    Text("No events recorded yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.logger.entries) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Text(entry.timestamp.formatted(date: .omitted, time: .standard))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 64, alignment: .leading)

                                Text(entry.category)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(color(for: entry.level))
                                    .frame(width: 72, alignment: .leading)

                                Text(entry.message)
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            if entry.id != store.logger.entries.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func color(for level: LogEntry.Level) -> Color {
        switch level {
        case .info: return OrbitTheme.orbitAccent
        case .warning: return OrbitTheme.powerAmber
        case .error: return OrbitTheme.alertCoral
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: OrbitStore

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.title2.weight(.semibold))
                Text("Control Orbit startup, notifications, and menu bar visibility.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("General")
                        .font(.headline)

                    Toggle("Launch Orbit at login", isOn: Binding(
                        get: { LaunchAtLogin.isEnabled },
                        set: {
                            LaunchAtLogin.setEnabled($0)
                            store.config.launchAtLogin = $0
                            ConfigStore.save(store.config)
                        }
                    ))

                    Toggle("Show macOS notifications for important events", isOn: Binding(
                        get: { store.config.notificationsEnabled },
                        set: {
                            store.config.notificationsEnabled = $0
                            if $0 { NotificationService.shared.requestAuthorizationIfNeeded() }
                            ConfigStore.save(store.config)
                        }
                    ))
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Menu Bar Layout")
                        .font(.headline)
                    Text("Choose which tools appear in the Orbit menu bar popover for quick access. Unpinned tools continue running quietly inside Orbit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    ForEach(ToolID.allCases) { tool in
                        HStack {
                            ToolIconBadge(symbolName: tool.symbolName, color: tool.accentColor, size: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tool.title)
                                    .font(.subheadline.weight(.medium))
                                Text(tool.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Mode", selection: Binding(
                                get: { store.configMode(for: tool) },
                                set: { store.setConfigMode($0, for: tool) }
                            )) {
                                ForEach(ConfigMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()

                            Toggle("Pin", isOn: Binding(
                                get: { store.isShownInMenuBar(tool) },
                                set: { store.setShowInMenuBar($0, for: tool) }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                        }
                        if tool != ToolID.allCases.last {
                            Divider()
                        }
                    }
                }
            }

            OrbitCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Configuration File")
                            .font(.subheadline.weight(.medium))
                        Text(ConfigStore.configURL.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.configURL])
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}
