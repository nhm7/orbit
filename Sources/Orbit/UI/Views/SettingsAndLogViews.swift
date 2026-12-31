import SwiftUI
import AppKit

struct ActivityLogView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var showClearConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Activity Log")
                        .font(.title2.weight(.semibold))
                    Text("A history of syncs, updates, cleanups, and status changes.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([store.logger.logFileURL])
                }
                .controlSize(.small)
                .disabled(!FileManager.default.fileExists(atPath: store.logger.logFileURL.path))

                Button("Clear View") {
                    showClearConfirm = true
                }
                .controlSize(.small)
                .disabled(store.logger.entries.isEmpty)
            }

            OrbitCard {
                if store.logger.entries.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "clock")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No events yet")
                            .font(.subheadline.weight(.medium))
                        Text("Events appear here when tools run or when you click an action.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(store.logger.entries) { entry in
                            HStack(alignment: .top, spacing: 12) {
                                Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 118, alignment: .leading)

                                Text(entry.category)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(color(for: entry.level))
                                    .frame(minWidth: 84, alignment: .leading)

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
        .confirmationDialog("Clear Activity Log View?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear View", role: .destructive) {
                store.logger.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the list shown here. The saved log file stays on your Mac.")
        }
    }

    private func color(for level: LogEntry.Level) -> Color {
        switch level {
        case .info: return OrbitTheme.orbitAccent
        case .warning: return OrbitTheme.statusAmber
        case .error: return OrbitTheme.alertCoral
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var loginStatusMessage: String?
    @State private var loginEnabled = LaunchAtLogin.isEnabled
    @State private var loginRequiresApproval = LaunchAtLogin.requiresApproval

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.title2.weight(.semibold))
                Text("Startup, notifications, and which tools appear in Orbit Menu Bar.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("General")
                        .font(.headline)

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { loginEnabled || loginRequiresApproval },
                            set: { newValue in
                                switch LaunchAtLogin.setEnabled(newValue) {
                                case .success(let status):
                                    loginEnabled = (status == .enabled)
                                    loginRequiresApproval = (status == .requiresApproval)
                                    loginStatusMessage = status == .requiresApproval
                                        ? "Approval needed in System Settings → General → Login Items."
                                        : nil
                                case .failure(let error):
                                    refreshLoginStatus()
                                    loginStatusMessage = "Couldn't change login item: \(error.localizedDescription)"
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Start Orbit when you log in")
                                Text("Opens quietly in the menu bar.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let msg = loginStatusMessage ?? (loginRequiresApproval ? "Approval needed in System Settings → General → Login Items." : nil) {
                            HStack(spacing: 8) {
                                Text(msg)
                                    .font(.caption)
                                    .foregroundStyle(OrbitTheme.statusAmber)
                                if loginRequiresApproval {
                                    Button("Open Login Items…") {
                                        LaunchAtLogin.openSystemSettings()
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { store.config.showDockIconWhenWindowOpen },
                        set: {
                            store.config.showDockIconWhenWindowOpen = $0
                            ConfigStore.save(store.config)
                            store.updateDockIconVisibility(windowOpen: true)
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Show Dock icon while this window is open")
                            Text("Lets you switch back to Orbit with Command-Tab.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { store.config.notificationsEnabled },
                        set: {
                            store.config.notificationsEnabled = $0
                            if $0 { NotificationService.shared.requestAuthorizationIfNeeded() }
                            ConfigStore.save(store.config)
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Notifications")
                            Text("Alerts you about waiting macOS updates or sync errors.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Orbit Menu Bar")
                            .font(.headline)
                        Text("Choose which tools get a quick switch in Orbit Menu Bar. Hiding a tool keeps it working.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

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
                            Toggle("Show in Orbit Menu Bar", isOn: Binding(
                                get: { store.isShownInMenuBar(tool) },
                                set: { store.setShowInMenuBar($0, for: tool) }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .accessibilityLabel("Show \(tool.title) in Orbit Menu Bar")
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
                        Text("Settings File")
                            .font(.subheadline.weight(.medium))
                        Text("Saved locally on your Mac.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(ConfigStore.configURL.path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(ConfigStore.configURL.path)
                    }
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.configURL])
                    }
                    .controlSize(.small)
                    .disabled(!FileManager.default.fileExists(atPath: ConfigStore.configURL.path))
                }
            }
        }
        .onAppear {
            refreshLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
    }

    private func refreshLoginStatus() {
        loginEnabled = LaunchAtLogin.isEnabled
        loginRequiresApproval = LaunchAtLogin.requiresApproval
        if !loginRequiresApproval {
            loginStatusMessage = nil
        }
    }
}
