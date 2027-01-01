import SwiftUI
import AppKit

struct ActivityLogView: View {
    @ObservedObject private var logger = OrbitLogger.shared
    @State private var showClearConfirm = false

    var body: some View {
        let logExists = logger.logFileExists
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Activity Log")
                        .font(.largeTitle.weight(.bold))
                    Text("A history of syncs, updates, cleanups, and status changes.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([logger.logFileURL])
                }
                .controlSize(.small)
                .disabled(!logExists)
                .help(logExists ? "Reveal the saved log file in Finder." : "The log file will be created after the first event.")

                Button("Clear View") {
                    showClearConfirm = true
                }
                .controlSize(.small)
                .disabled(logger.entries.isEmpty)
            }

            OrbitCard {
                if logger.entries.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "clock")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("No events yet")
                            .font(.subheadline.weight(.medium))
                        Text("Shows up to 250 recent events from this session. Older logs are saved on disk.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(logger.entries) { entry in
                            HStack(alignment: .top, spacing: 12) {
                                Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 118, alignment: .leading)

                                HStack(spacing: 4) {
                                    Text(levelLabel(for: entry.level))
                                        .font(.caption2.weight(.bold))
                                    Text(entry.category)
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(color(for: entry.level))
                                .frame(minWidth: 122, alignment: .leading)

                                Text(entry.message)
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .accessibilityElement(children: .combine)
                            if entry.id != logger.entries.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            logger.refreshLogFileExists()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            logger.refreshLogFileExists()
        }
        .confirmationDialog("Clear Activity Log View?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear View") {
                logger.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the list shown here. The saved log file stays on your Mac.")
        }
    }

    private func levelLabel(for level: LogEntry.Level) -> String {
        switch level {
        case .info: return "Info"
        case .warning: return "Warning"
        case .error: return "Error"
        }
    }

    private func color(for level: LogEntry.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .warning: return OrbitTheme.statusAmber
        case .error: return OrbitTheme.alertCoral
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: OrbitStore
    @ObservedObject private var notifications = NotificationService.shared
    @State private var loginStatusMessage: String?
    @State private var loginEnabled = LaunchAtLogin.isEnabled
    @State private var loginRequiresApproval = LaunchAtLogin.requiresApproval
    @State private var configExists = false

    private var appVersionLine: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        if let build, !build.isEmpty {
            return "Orbit \(short) (build \(build))"
        }
        return "Orbit \(short)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.largeTitle.weight(.bold))
                Text("Startup, notifications, and the menu bar.")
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
                                    refreshLoginStatus(clearMessage: false)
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
                            configExists = FileManager.default.fileExists(atPath: ConfigStore.configURL.path)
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

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { store.config.notificationsEnabled },
                            set: {
                                store.config.notificationsEnabled = $0
                                if $0 { NotificationService.shared.requestAuthorizationIfNeeded() }
                                ConfigStore.save(store.config)
                                configExists = FileManager.default.fileExists(atPath: ConfigStore.configURL.path)
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Notifications")
                                Text("Alerts you about waiting or downloaded macOS updates.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if store.config.notificationsEnabled && !notifications.isAppBundle {
                            Text("Notifications require running Orbit.app instead of an unbundled developer build.")
                                .font(.caption)
                                .foregroundStyle(OrbitTheme.statusAmber)
                        } else if store.config.notificationsEnabled && notifications.authorizationStatus == .denied {
                            HStack(spacing: 8) {
                                Image(systemName: "bell.slash")
                                    .foregroundStyle(OrbitTheme.statusAmber)
                                    .accessibilityHidden(true)
                                Text("Notifications are turned off for Orbit in System Settings.")
                                    .font(.caption)
                                    .foregroundStyle(OrbitTheme.statusAmber)
                                Button("Open Notification Settings…") {
                                    notifications.openSystemNotificationSettings()
                                }
                                .controlSize(.small)
                            }
                        } else if store.config.notificationsEnabled && notifications.authorizationStatus == .notDetermined {
                            Text("macOS will ask for notification permission when Orbit sends its first update alert.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Menu Bar")
                            .font(.headline)
                        Text("Choose which tools appear in the Orbit menu. Hiding a tool does not turn it off.")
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
                            Toggle("Show in Orbit menu", isOn: Binding(
                                get: { store.isShownInMenuBar(tool) },
                                set: {
                                    store.setShowInMenuBar($0, for: tool)
                                    configExists = FileManager.default.fileExists(atPath: ConfigStore.configURL.path)
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .accessibilityLabel("Show \(tool.title) in Orbit menu")
                        }
                        if tool != ToolID.allCases.last {
                            Divider()
                        }
                    }
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Settings File")
                                .font(.subheadline.weight(.medium))
                            Text("Saved locally on your Mac · \(appVersionLine)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(ConfigStore.configURL.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(ConfigStore.configURL.path)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([ConfigStore.configURL])
                        }
                        .controlSize(.small)
                        .disabled(!configExists)
                        .help(configExists ? "Reveal config.json in Finder." : "config.json will be created when you change a setting.")
                    }
                    if let readOnlyMessage = store.configReadOnlyMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(OrbitTheme.statusAmber)
                                .accessibilityHidden(true)
                            Text(readOnlyMessage)
                                .font(.caption)
                                .foregroundStyle(OrbitTheme.statusAmber)
                        }
                    }
                }
            }
        }
        .onAppear {
            refreshLoginStatus(clearMessage: true)
            notifications.refreshAuthorizationStatus()
            configExists = FileManager.default.fileExists(atPath: ConfigStore.configURL.path)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus(clearMessage: false)
            if loginEnabled {
                loginStatusMessage = nil
            }
            notifications.refreshAuthorizationStatus()
            configExists = FileManager.default.fileExists(atPath: ConfigStore.configURL.path)
        }
    }

    private func refreshLoginStatus(clearMessage: Bool) {
        loginEnabled = LaunchAtLogin.isEnabled
        loginRequiresApproval = LaunchAtLogin.requiresApproval
        if clearMessage && !loginRequiresApproval {
            loginStatusMessage = nil
        }
    }
}
