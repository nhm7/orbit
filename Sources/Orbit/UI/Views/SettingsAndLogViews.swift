import SwiftUI
import AppKit
import Accessibility

struct ActivityLogView: View {
    private enum LevelFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case info = "Info"
        case warning = "Warnings"
        case error = "Errors"

        var id: String { rawValue }

        func matches(_ level: LogEntry.Level) -> Bool {
            switch self {
            case .all: return true
            case .info: return level == .info
            case .warning: return level == .warning
            case .error: return level == .error
            }
        }
    }

    @EnvironmentObject private var store: OrbitStore
    @ObservedObject private var logger = OrbitLogger.shared
    @State private var showClearConfirm = false
    @State private var searchText = ""
    @State private var levelFilter: LevelFilter = .all

    private var filteredEntries: [LogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return logger.entries.filter { entry in
            guard levelFilter.matches(entry.level) else { return false }
            guard !query.isEmpty else { return true }
            return entry.message.localizedCaseInsensitiveContains(query)
                || entry.category.localizedCaseInsensitiveContains(query)
                || levelLabel(for: entry.level).localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        let logExists = logger.logFileExists
        let visibleEntries = filteredEntries
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Activity Log")
                            .font(.largeTitle.weight(.bold))
                        Text("A history of syncs, updates, cleanups, and status changes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    headerButtons(visibleEntries: visibleEntries, logExists: logExists)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Activity Log")
                            .font(.largeTitle.weight(.bold))
                        Text("A history of syncs, updates, cleanups, and status changes.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    headerButtons(visibleEntries: visibleEntries, logExists: logExists)
                }
            }

            if !logger.entries.isEmpty {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        TextField("Search category or message…", text: $searchText)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Search Activity Log")
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Clear search")
                            .accessibilityLabel("Clear search")
                        }
                    }
                    Picker("Level", selection: $levelFilter) {
                        ForEach(LevelFilter.allCases) { level in
                            Text(level.rawValue).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Filter log level")
                    .fixedSize()
                }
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
                } else if visibleEntries.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("No matching events")
                            .font(.subheadline.weight(.medium))
                        Button("Reset Filters") {
                            searchText = ""
                            levelFilter = .all
                        }
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(visibleEntries) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text("\(levelLabel(for: entry.level)) · \(entry.category)")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(color(for: entry.level))
                                }
                                .accessibilityElement(children: .combine)

                                Text(entry.message)
                                    .font(.caption)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            if entry.id != visibleEntries.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            logger.refreshLogFileExists()
            consumeFilterRequest()
        }
        .onChange(of: store.activityLogFilterRequest) { _, _ in
            consumeFilterRequest()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            logger.refreshLogFileExists()
        }
        .confirmationDialog("Clear Activity Log View?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear View") {
                searchText = ""
                levelFilter = .all
                logger.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the list shown here. The saved log file stays on your Mac.")
        }
    }

    private func consumeFilterRequest() {
        guard let request = store.activityLogFilterRequest else { return }
        store.activityLogFilterRequest = nil
        searchText = request.category ?? ""
        levelFilter = .all
    }

    private func formattedEntriesText(_ entries: [LogEntry]) -> String {
        entries
            .map { "[\($0.timestamp.formatted(date: .abbreviated, time: .standard))] [\(levelLabel(for: $0.level))] [\($0.category)] \($0.message)" }
            .joined(separator: "\n")
    }

    private func headerButtons(visibleEntries: [LogEntry], logExists: Bool) -> some View {
        HStack(spacing: 8) {
            CopyButton(
                textToCopy: formattedEntriesText(visibleEntries),
                accessibilityTitle: "visible log entries",
                announcement: "Copied \(visibleEntries.count) log \(visibleEntries.count == 1 ? "entry" : "entries")",
                isDisabled: visibleEntries.isEmpty,
                disabledHint: "No visible log entries to copy"
            )
            .help("Copy visible log entries to the clipboard.")

            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([logger.logFileURL])
            }
            .controlSize(.small)
            .disabled(!logExists)
            .help(logExists ? "Reveal the saved log file in Finder." : "The log file will be created after the first event.")
            .accessibilityHint(logExists ? "Reveals the saved log file in Finder" : "The log file will be created after the first event")

            Button("Clear View…") {
                showClearConfirm = true
            }
            .controlSize(.small)
            .disabled(logger.entries.isEmpty)
            .accessibilityHint(logger.entries.isEmpty ? "No log entries to clear" : "Clears the visible log entries without deleting the saved log file")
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
    @State private var loginEnabled: Bool
    @State private var loginRequiresApproval: Bool
    @State private var configExists: Bool

    init() {
        let status = LaunchAtLogin.status
        _loginEnabled = State(initialValue: status == .enabled)
        _loginRequiresApproval = State(initialValue: status == .requiresApproval)
        _configExists = State(initialValue: FileManager.default.fileExists(atPath: ConfigStore.configURL.path))
    }

    private static let approvalMessage = "Approval needed in System Settings → General → Login Items."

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
                                    loginStatusMessage = status == .requiresApproval ? Self.approvalMessage : nil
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
                        if let msg = loginStatusMessage ?? (loginRequiresApproval ? Self.approvalMessage : nil) {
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
                            HStack(spacing: 8) {
                                Text("Permission hasn't been granted yet.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("Allow Notifications…") {
                                    notifications.requestAuthorizationIfNeeded()
                                }
                                .controlSize(.small)
                            }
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
                            .accessibilityHint("Adds a shortcut to the menu bar. Hiding it does not turn the tool off.")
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
            if loginEnabled || (!loginRequiresApproval && loginStatusMessage == Self.approvalMessage) {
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
