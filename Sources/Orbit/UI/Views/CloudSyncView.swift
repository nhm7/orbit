import SwiftUI
import AppKit
import OrbitCore

struct CloudSyncView: View {
    private enum CloudSyncDialog {
        case enableLiveSync
        case turnOffTestMode(willSyncNow: Bool)
        case changeDirection(direction: SyncDirection, willSyncNow: Bool)
        case changeDriveFolder(id: String, name: String)
        case changeICloudFolder(path: String)
        case signOut
        case useEntireDrive
        case useAllICloud(pendingPath: String?)

        var title: String {
            switch self {
            case .enableLiveSync: return "Start Automatic Live Sync?"
            case .turnOffTestMode: return "Turn Off Test Mode?"
            case .changeDirection: return "Change Sync Direction?"
            case .changeDriveFolder: return "Change Google Drive Folder?"
            case .changeICloudFolder: return "Change iCloud Drive Folder?"
            case .signOut: return "Sign Out of Google Drive?"
            case .useEntireDrive: return "Sync Entire Google Drive?"
            case .useAllICloud: return "Sync All of iCloud Drive?"
            }
        }
    }

    @EnvironmentObject private var store: OrbitStore
    @State private var showFolderPicker = false
    @State private var pendingEntireDriveConfirm = false
    @State private var pendingDriveFolderConfirm: (id: String, name: String)?
    @State private var activeDialog: CloudSyncDialog?

    private var iCloudExists: Bool {
        store.cloudSync.iCloudFolderValid
    }

    private var hasCheckedICloud: Bool {
        store.cloudSync.iCloudFolderChecked
    }

    private var isBusy: Bool {
        store.isBusy(for: .cloudSync)
    }

    private var normalizedExclusions: String {
        store.config.cloudSync.excludePatterns
            .filter { !$0.contains("\r") && !$0.contains("\n") }
            .joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .cloudSync,
                explanation: "Copies files between a Google Drive folder and an iCloud Drive folder. Review the direction and folders before syncing.",
                onToggleEnabled: { newValue in
                    if newValue && !store.config.cloudSync.dryRun && store.cloudSync.auth.isSignedIn && iCloudExists {
                        activeDialog = .enableLiveSync
                    } else {
                        store.setEnabled(newValue, for: .cloudSync)
                    }
                }
            )

            if store.config.cloudSync.dryRun {
                OrbitCard {
                    HStack(spacing: 10) {
                        Image(systemName: "eye")
                            .foregroundStyle(OrbitTheme.statusAmber)
                            .accessibilityHidden(true)
                        Text("Test mode is on — Orbit only shows what would happen and won't change any files.")
                            .font(.subheadline)
                        Spacer()
                        Button("Turn Off") {
                            if store.isEnabled(.cloudSync) {
                                let willSyncNow = store.cloudSync.auth.isSignedIn && iCloudExists
                                activeDialog = .turnOffTestMode(willSyncNow: willSyncNow)
                            } else {
                                store.config.cloudSync.dryRun = false
                                saveCloudSyncSettings()
                            }
                        }
                        .controlSize(.small)
                        .disabled(isBusy)
                        .accessibilityLabel("Turn Off Test mode")
                    }
                }
            }

            // MARK: Google Drive Account & Folder
            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Google Drive")
                                .font(.headline)
                            if store.cloudSync.auth.isSignedIn {
                                Text(store.cloudSync.auth.accountEmail.map { "Signed in as \($0)" } ?? "Connected")
                                    .font(.caption)
                                    .foregroundStyle(OrbitTheme.statusGreen)
                            } else {
                                Text("Google sign-in gives Orbit access to your entire Google Drive, not just the selected folder.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()

                        if store.cloudSync.auth.isSignedIn {
                            Button("Sign Out") {
                                activeDialog = .signOut
                            }
                            .controlSize(.small)
                            .accessibilityLabel("Sign out of Google Drive")
                        } else if store.cloudSync.auth.isSigningIn {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Waiting for sign-in in your browser…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("Cancel") {
                                    store.cloudSync.auth.cancelSignIn()
                                }
                                .controlSize(.small)
                            }
                        } else {
                            Button {
                                startGoogleSignIn()
                            } label: {
                                Label("Sign in with Google", systemImage: "person.badge.key")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(OrbitTheme.syncButtonTint)
                            .disabled(store.cloudSyncClientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if !store.cloudSync.auth.isSignedIn {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Google OAuth Client ID (Desktop app)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("123456-abc.apps.googleusercontent.com", text: $store.cloudSyncClientIDDraft)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .disabled(store.cloudSync.auth.isSigningIn)
                                .accessibilityLabel("Google OAuth Client ID")
                                .onSubmit {
                                    if !store.cloudSyncClientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.cloudSync.auth.isSigningIn {
                                        startGoogleSignIn()
                                    }
                                }

                            Text("Client Secret (optional — add if Google gave you one)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            SecureField("Client Secret", text: $store.cloudSyncClientSecretDraft)
                                .textFieldStyle(.roundedBorder)
                                .disabled(store.cloudSync.auth.isSigningIn)
                                .accessibilityLabel("Google OAuth Client Secret")
                                .onSubmit {
                                    if !store.cloudSyncClientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.cloudSync.auth.isSigningIn {
                                        startGoogleSignIn()
                                    }
                                }

                            if store.cloudSyncClientIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("Enter your Google OAuth Client ID above to enable Sign in.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            DisclosureGroup("Setup help", isExpanded: $store.cloudSyncShowOAuthSetup) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Orbit connects directly to your Google Drive with no shared server, so you supply your own Google Cloud Desktop app key. Stored safely in your macOS Keychain.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text("1. Enable the Google Drive API in your Google Cloud project.\n2. Configure the OAuth consent screen (add your account as a test user while in Testing mode).\n3. Create an OAuth client ID (Desktop app) and paste it above.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text("Note: Google OAuth apps left in Testing mode expire refresh tokens after 7 days; publish the app in Google Cloud Console for long-running sync.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let url = URL(string: "https://console.cloud.google.com/apis/credentials") {
                                        Link("Open Google Cloud Console", destination: url)
                                            .font(.caption)
                                    }
                                }
                                .padding(.top, 6)
                            }
                            .font(.caption)
                        }
                    } else {
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Google Drive Folder")
                                    .font(.subheadline.weight(.medium))
                                Text(store.config.cloudSync.googleDriveFolderName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button("Use Entire My Drive") {
                                activeDialog = .useEntireDrive
                            }
                            .controlSize(.small)
                            .disabled(isBusy || store.config.cloudSync.googleDriveFolderID == "root")
                            .help(store.config.cloudSync.googleDriveFolderID == "root" ? "All of My Drive is already selected" : "Sync the root of My Drive")
                            .accessibilityHint(store.config.cloudSync.googleDriveFolderID == "root" ? "All of My Drive is already selected" : "Sync the root of My Drive")

                            Button("Choose Folder…") {
                                showFolderPicker = true
                            }
                            .controlSize(.small)
                            .disabled(isBusy)
                            .accessibilityLabel("Choose Google Drive folder")
                        }
                        if store.config.cloudSync.googleDriveFolderID == "root" {
                            Text("All of My Drive is selected. Choose a smaller folder if you don't want to sync the entire drive.")
                                .font(.caption)
                                .foregroundStyle(OrbitTheme.statusAmber)
                        }
                    }

                    if let authError = store.cloudSyncAuthError {
                        HStack(alignment: .top, spacing: 8) {
                            Text(authError)
                                .font(.caption)
                                .foregroundStyle(OrbitTheme.alertCoral)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            Button {
                                store.cloudSyncAuthError = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Dismiss error")
                            .accessibilityLabel("Dismiss sign-in error")
                        }
                    }
                }
            }

            // MARK: iCloud Drive Folder
            OrbitCard {
                let isAllICloud = iCloudExists && store.cloudSync.isEntireICloudDrive
                let iCloudStatusText: String = {
                    if iCloudExists {
                        if !store.cloudSync.auth.isSignedIn {
                            return "Sign in to Google Drive to start watching this folder."
                        } else if store.cloudSync.isWatching {
                            return "Watching for changes."
                        } else if !store.isEnabled(.cloudSync) {
                            return "Not watching for changes. Turn on Automatic sync to watch this folder."
                        } else {
                            return "Could not watch this folder for changes. Check Activity Log or choose the folder again."
                        }
                    } else if !hasCheckedICloud && !store.config.cloudSync.iCloudDrivePath.isEmpty {
                        return "Checking folder…"
                    } else if store.config.cloudSync.iCloudDrivePath.isEmpty {
                        return "Choose a folder, or use all of iCloud Drive."
                    } else {
                        return "This folder wasn't found. Choose a folder, or use all of iCloud Drive."
                    }
                }()
                VStack(alignment: .leading, spacing: 10) {
                    Text("iCloud Drive Folder")
                        .font(.headline)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.config.cloudSync.iCloudDrivePath.isEmpty
                                 ? "Not chosen yet"
                                 : (store.cloudSync.friendlyICloudDisplayName.isEmpty
                                    ? store.config.cloudSync.iCloudDrivePath
                                    : store.cloudSync.friendlyICloudDisplayName))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle((iCloudExists || !hasCheckedICloud) ? .primary : OrbitTheme.statusAmber)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(store.config.cloudSync.iCloudDrivePath)
                                .accessibilityHint(store.config.cloudSync.iCloudDrivePath)
                            Text(iCloudStatusText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if iCloudExists {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.config.cloudSync.iCloudDrivePath)])
                            } label: {
                                Image(systemName: "folder")
                            }
                            .controlSize(.small)
                            .help("Show in Finder")
                            .accessibilityLabel("Show iCloud Drive folder in Finder")
                        }
                        Button("Use All of iCloud Drive") {
                            activeDialog = .useAllICloud(pendingPath: nil)
                        }
                        .controlSize(.small)
                        .disabled(isBusy || isAllICloud)
                        .help(isAllICloud ? "All of iCloud Drive is already selected" : "Sync the root iCloud Drive folder")
                        .accessibilityHint(isAllICloud ? "All of iCloud Drive is already selected" : "Sync the root iCloud Drive folder")

                        Button("Choose…") {
                            store.cloudSyncDetectFeedback = nil
                            pickLocalFolder { path in
                                Task { @MainActor in
                                    if DriveHelpers.isEntireICloudDrive(path: path) {
                                        activeDialog = .useAllICloud(pendingPath: path)
                                    } else if store.isEnabled(.cloudSync) && !store.config.cloudSync.dryRun && store.cloudSync.auth.isSignedIn && path != store.config.cloudSync.iCloudDrivePath {
                                        activeDialog = .changeICloudFolder(path: path)
                                    } else {
                                        store.config.cloudSync.iCloudDrivePath = path
                                        saveCloudSyncSettings()
                                    }
                                }
                            }
                        }
                        .controlSize(.small)
                        .disabled(isBusy)
                        .accessibilityLabel("Choose iCloud Drive folder")
                    }

                    if isAllICloud {
                        Text("All of iCloud Drive is selected. Choose a smaller folder if you don't want to sync everything.")
                            .font(.caption)
                            .foregroundStyle(OrbitTheme.statusAmber)
                    }

                    if let detectFeedback = store.cloudSyncDetectFeedback {
                        Text(detectFeedback)
                            .font(.caption)
                            .foregroundStyle(OrbitTheme.statusAmber)
                    }
                }
            }

            // MARK: Sync Controls
            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sync Direction")
                                .font(.headline)
                            Text(store.config.cloudSync.direction.helperText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Direction", selection: Binding(
                            get: { store.config.cloudSync.direction },
                            set: { newDir in
                                guard newDir != store.config.cloudSync.direction else { return }
                                if store.isEnabled(.cloudSync) && !store.config.cloudSync.dryRun {
                                    let willSyncNow = store.cloudSync.auth.isSignedIn && iCloudExists
                                    activeDialog = .changeDirection(direction: newDir, willSyncNow: willSyncNow)
                                } else {
                                    store.config.cloudSync.direction = newDir
                                    saveCloudSyncSettings()
                                }
                            }
                        )) {
                            ForEach(SyncDirection.allCases) { dir in
                                Text(dir.label).tag(dir)
                            }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Sync Direction")
                        .fixedSize()
                        .disabled(isBusy)
                    }

                    Text("Sync can replace files and is not a backup. Deletions are not synced; in both-way sync, a deleted file can return.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(isOn: Binding(
                        get: { store.config.cloudSync.dryRun },
                        set: { newValue in
                            if !newValue && store.config.cloudSync.dryRun && store.isEnabled(.cloudSync) {
                                let willSyncNow = store.cloudSync.auth.isSignedIn && iCloudExists
                                activeDialog = .turnOffTestMode(willSyncNow: willSyncNow)
                            } else {
                                store.config.cloudSync.dryRun = newValue
                                saveCloudSyncSettings()
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Test mode")
                                .font(.subheadline)
                            Text("Checks what would copy without changing any files. Recommended for your first run.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(isBusy)

                    if store.config.cloudSync.direction == .bidirectional {
                        Toggle(isOn: syncBinding(\.moveConflictsAside)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Keep a copy of conflicting files")
                                    .font(.subheadline)
                                Text("Keeps a timestamped copy (never synced back) when both sides change since the last sync, or differ within 2 minutes on first sync. Keep a separate backup for critical files.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(isBusy)
                    }

                    Divider()

                    HStack(alignment: .center, spacing: 10) {
                        if let summary = store.cloudSync.lastSummary {
                            let hasProblem = summary.abortedMessage != nil || summary.errors > 0
                            let isCancelled = summary.wasCancelled
                            let isPreconditionAbort = summary.abortedMessage == "Sign in to Google Drive first."
                                || summary.abortedMessage == "Choose an existing iCloud Drive folder first."
                            let timeLabel = isCancelled
                                ? "Cancelled"
                                : (summary.wasDryRun ? "Last tested" : (summary.abortedMessage != nil ? "Last checked" : "Last synced"))
                            let displaySummary = (summary.abortedMessage != nil || summary.errors > 0) && !isCancelled
                                ? summary.compactDescription
                                : ToolSummaryFormatter.cloudSyncSummary(summary, currentDryRun: store.config.cloudSync.dryRun, prefixWhenOff: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(displaySummary)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(isCancelled ? .secondary : (summary.abortedMessage != nil ? OrbitTheme.statusAmber : (summary.errors > 0 ? OrbitTheme.alertCoral : .primary)))
                                HStack(spacing: 8) {
                                    Text("\(timeLabel) \(summary.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if hasProblem && !isCancelled && !isPreconditionAbort {
                                        ViewLogButton(
                                            category: "Cloud Sync",
                                            accessibilityLabel: "View Cloud Sync log"
                                        )
                                    }
                                }
                            }
                        } else {
                            let idleHint: String = {
                                if !store.cloudSync.auth.isSignedIn {
                                    return "Sign in to Google Drive above to test or sync your folders."
                                }
                                if !iCloudExists {
                                    return "Choose an existing iCloud Drive folder above to test or sync."
                                }
                                if store.cloudSync.isWatching {
                                    return "Checks Google Drive and watches iCloud Drive for changes."
                                }
                                return "Turn on automatic sync to watch for changes, or click \(store.config.cloudSync.dryRun ? "Run Test" : "Sync Now")."
                            }()
                            Text(idleHint)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if isBusy {
                            Button("Cancel") {
                                store.cloudSync.cancelSync()
                            }
                            .controlSize(.small)
                        }

                        let syncDisabledReason: String? = isBusy
                            ? "Sync is already running"
                            : (!store.cloudSync.auth.isSignedIn
                                ? "Sign in to Google Drive first"
                                : (!iCloudExists ? "Choose an existing iCloud Drive folder first" : nil))
                        Button {
                            store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
                            Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
                        } label: {
                            if isBusy {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(store.serviceHealth(for: .cloudSync).label)
                                }
                            } else {
                                Label(
                                    store.config.cloudSync.dryRun ? "Run Test" : "Sync Now",
                                    systemImage: store.config.cloudSync.dryRun ? "eye" : "arrow.triangle.2.circlepath"
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OrbitTheme.syncButtonTint)
                        .disabled(syncDisabledReason != nil)
                        .help(syncDisabledReason ?? (store.config.cloudSync.dryRun ? "Preview changes without modifying files" : "Sync files now"))
                        .accessibilityHint(syncDisabledReason ?? "")
                    }
                }
            }

            // MARK: More Options
            OrbitCard {
                DisclosureGroup("More options", isExpanded: $store.cloudSyncShowMoreOptions) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Check Google Drive every")
                                    .font(.subheadline.weight(.medium))
                                Text("Uses Google's lightweight changes check so idle traffic stays tiny.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Check interval", selection: syncBinding(\.sweepIntervalMinutes)) {
                                let presets = [5, 15, 30, 60, 120]
                                Text("5 min").tag(5)
                                Text("15 min").tag(15)
                                Text("30 min").tag(30)
                                Text("1 hour").tag(60)
                                Text("2 hours").tag(120)
                                if !presets.contains(store.config.cloudSync.sweepIntervalMinutes) {
                                    Text("Custom (\(store.config.cloudSync.sweepIntervalMinutes) min)").tag(store.config.cloudSync.sweepIntervalMinutes)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Check Google Drive every")
                            .fixedSize()
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait after saving a file")
                                    .font(.subheadline.weight(.medium))
                                Text("Gives apps a moment to finish writing before running a sync.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Wait after saving", selection: syncBinding(\.debounceSeconds)) {
                                let presets = [2, 5, 8, 15, 30]
                                Text("2 sec").tag(2)
                                Text("5 sec").tag(5)
                                Text("8 sec").tag(8)
                                Text("15 sec").tag(15)
                                Text("30 sec").tag(30)
                                if !presets.contains(store.config.cloudSync.debounceSeconds) {
                                    Text("Custom (\(store.config.cloudSync.debounceSeconds) sec)").tag(store.config.cloudSync.debounceSeconds)
                                }
                            }
                            .labelsHidden()
                            .accessibilityLabel("Wait after saving a file")
                            .fixedSize()
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            let defaultExcludesText = CloudSyncConfig.defaultExcludes.joined(separator: ", ")
                            HStack {
                                Text("Ignore files")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if store.cloudSyncExclusionsDraft != defaultExcludesText {
                                    Button("Restore Defaults") {
                                        store.cloudSyncExclusionsDraft = defaultExcludesText
                                        store.cloudSyncExclusionsDirty = (store.cloudSyncExclusionsDraft != normalizedExclusions)
                                        store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
                                    }
                                    .controlSize(.small)
                                    .disabled(isBusy)
                                }
                                if store.cloudSyncExclusionsDirty {
                                    Button("Save") {
                                        store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
                                    }
                                    .controlSize(.small)
                                    .disabled(isBusy)
                                    .help("Save ignore patterns for future syncs")
                                }
                            }
                            Text("Names like node_modules or prefix/suffix wildcards like *.tmp or ~$*, separated by commas. Temporary Orbit files, conflict copies, Google-native docs, Drive shortcuts, and sizeless Drive items are always skipped.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField(".DS_Store, *.tmp, node_modules", text: $store.cloudSyncExclusionsDraft)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                                .disabled(isBusy)
                                .accessibilityLabel("Ignore files patterns")
                                .onChange(of: store.cloudSyncExclusionsDraft) { _, newValue in
                                    store.cloudSyncExclusionsDirty = (newValue != normalizedExclusions)
                                }
                                .onSubmit {
                                    store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
                                }
                        }
                    }
                    .padding(.top, 12)
                }
                .font(.subheadline.weight(.medium))
            }

            OrbitCard {
                MenuBarPinToggle(tool: .cloudSync)
            }
        }
        .onAppear {
            if !store.cloudSyncDraftsLoaded {
                store.cloudSyncClientIDDraft = store.cloudSync.auth.savedClientID
                store.cloudSyncClientSecretDraft = store.cloudSync.auth.savedClientSecret
                store.cloudSyncDraftsLoaded = true
            }
            if !store.cloudSyncExclusionsDirty {
                store.cloudSyncExclusionsDraft = normalizedExclusions
            }
            store.cloudSync.refreshICloudFolderValidity(path: store.config.cloudSync.iCloudDrivePath)
            consumePendingConfirmation()
        }
        .onChange(of: store.pendingConfirmation) { _, _ in
            consumePendingConfirmation()
        }
        .onChange(of: store.cloudSync.iCloudFolderValid) { _, isValid in
            if isValid {
                store.cloudSyncDetectFeedback = nil
            }
        }
        .onChange(of: store.config.cloudSync.iCloudDrivePath) { _, newPath in
            store.cloudSync.refreshICloudFolderValidity(path: newPath)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.cloudSync.refreshICloudFolderValidity(path: store.config.cloudSync.iCloudDrivePath)
        }
        .sheet(isPresented: $showFolderPicker, onDismiss: {
            if pendingEntireDriveConfirm {
                pendingEntireDriveConfirm = false
                activeDialog = .useEntireDrive
            } else if let pending = pendingDriveFolderConfirm {
                pendingDriveFolderConfirm = nil
                activeDialog = .changeDriveFolder(id: pending.id, name: pending.name)
            }
        }) {
            GoogleDriveFolderPickerSheet(auth: store.cloudSync.auth) { folder in
                if folder.id == "root" {
                    if store.config.cloudSync.googleDriveFolderID != "root" {
                        pendingEntireDriveConfirm = true
                    }
                } else if store.isEnabled(.cloudSync)
                            && !store.config.cloudSync.dryRun
                            && store.cloudSync.auth.isSignedIn
                            && iCloudExists
                            && folder.id != store.config.cloudSync.googleDriveFolderID {
                    pendingDriveFolderConfirm = (id: folder.id, name: folder.name)
                } else {
                    store.config.cloudSync.googleDriveFolderID = folder.id
                    store.config.cloudSync.googleDriveFolderName = folder.name
                    store.config.cloudSync.lastChangePageToken = nil
                    saveCloudSyncSettings()
                }
            }
        }
        .confirmationDialog(
            activeDialog?.title ?? "",
            isPresented: Binding(
                get: { activeDialog != nil },
                set: { if !$0 { activeDialog = nil } }
            ),
            titleVisibility: .visible,
            presenting: activeDialog
        ) { dialog in
            switch dialog {
            case .enableLiveSync:
                Button("Start Live Sync") {
                    store.setEnabled(true, for: .cloudSync)
                }
                Button("Cancel", role: .cancel) {}
            case .turnOffTestMode(let willSyncNow):
                Button(willSyncNow ? "Start Live Sync" : "Turn Off Test Mode") {
                    store.config.cloudSync.dryRun = false
                    saveCloudSyncSettings()
                }
                Button("Stay in Test Mode", role: .cancel) {}
            case .changeDirection(let direction, _):
                Button("Change Direction") {
                    store.config.cloudSync.direction = direction
                    saveCloudSyncSettings()
                }
                Button("Cancel", role: .cancel) {}
            case .changeDriveFolder(let id, let name):
                Button("Switch Folder & Sync") {
                    store.config.cloudSync.googleDriveFolderID = id
                    store.config.cloudSync.googleDriveFolderName = name
                    store.config.cloudSync.lastChangePageToken = nil
                    saveCloudSyncSettings()
                }
                Button("Cancel", role: .cancel) {}
            case .changeICloudFolder(let path):
                Button("Switch Folder & Sync") {
                    store.config.cloudSync.iCloudDrivePath = path
                    saveCloudSyncSettings()
                }
                Button("Cancel", role: .cancel) {}
            case .signOut:
                Button("Sign Out", role: .destructive) {
                    store.cloudSyncAuthError = nil
                    // Clear account-keyed baseline manifests before clearing accountID/accountEmail.
                    store.cloudSync.resetSyncState()
                    store.cloudSync.auth.signOut()
                    store.config.cloudSync.googleDriveFolderID = "root"
                    store.config.cloudSync.googleDriveFolderName = "My Drive"
                    store.config.cloudSync.lastChangePageToken = nil
                    store.saveAndApply(.cloudSync)
                }
                Button("Cancel", role: .cancel) {}
            case .useEntireDrive:
                Button("Use Entire My Drive") {
                    store.config.cloudSync.googleDriveFolderID = "root"
                    store.config.cloudSync.googleDriveFolderName = "My Drive"
                    store.config.cloudSync.lastChangePageToken = nil
                    saveCloudSyncSettings()
                }
                Button("Cancel", role: .cancel) {}
            case .useAllICloud(let pendingPath):
                Button("Use All of iCloud Drive") {
                    if let path = pendingPath ?? CloudSyncService.detectICloudDrivePath() {
                        store.config.cloudSync.iCloudDrivePath = path
                        store.cloudSyncDetectFeedback = nil
                        saveCloudSyncSettings()
                    } else {
                        store.cloudSyncDetectFeedback = "iCloud Drive folder wasn't found. Make sure you're signed into iCloud, or choose a folder manually."
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        } message: { dialog in
            Text(dialogMessage(for: dialog))
        }
    }

    private func consumePendingConfirmation() {
        guard store.pendingConfirmation == .enableLiveCloudSync else { return }
        store.pendingConfirmation = nil
        if !store.isEnabled(.cloudSync) && !store.config.cloudSync.dryRun && store.cloudSync.auth.isSignedIn && iCloudExists {
            activeDialog = .enableLiveSync
        }
    }

    private func dialogMessage(for dialog: CloudSyncDialog) -> String {
        switch dialog {
        case .enableLiveSync:
            return "Test mode is off. Turning on Automatic sync immediately starts a live sync that can copy or replace files."
        case .turnOffTestMode(let willSyncNow):
            return willSyncNow
                ? "Automatic sync is turned on, so turning off Test mode immediately starts a real sync that can copy or replace files."
                : "Test mode will be turned off. Live sync will start once Google Drive is signed in and an iCloud Drive folder is selected."
        case .changeDirection(let direction, let willSyncNow):
            return willSyncNow
                ? "Automatic sync is turned on. Switching to \(direction.label) immediately triggers a live sync using that direction."
                : "Changes sync direction to \(direction.label) for future live syncs."
        case .changeDriveFolder(_, let name):
            return "Automatic live sync is turned on. Switching to \"\(name)\" immediately triggers a live sync against that folder."
        case .changeICloudFolder(let path):
            return "Automatic live sync is turned on. Switching to \"\(DriveHelpers.friendlyICloudDisplayName(for: path))\" immediately triggers a live sync against that folder."
        case .signOut:
            return "Removes Orbit's saved sign-in from Keychain, clears Orbit's sync history for this folder pair, and resets the selected Google Drive folder to My Drive. To revoke access completely, remove Orbit in your Google Account security settings."
        case .useEntireDrive:
            return "Every file in My Drive will be included in sync checks. Choose a smaller folder instead if you only want to sync specific files."
        case .useAllICloud:
            return "Every downloaded file in iCloud Drive will be included in sync checks. Choose a smaller folder instead if you only want to sync specific files."
        }
    }

    private func saveCloudSyncSettings() {
        store.applyCloudSyncExclusionsDraftIfDirty(skipInitialSync: true)
        store.saveAndApply(.cloudSync)
    }

    private func syncBinding<T>(_ keyPath: WritableKeyPath<CloudSyncConfig, T>) -> Binding<T> {
        Binding(
            get: { store.config.cloudSync[keyPath: keyPath] },
            set: { store.config.cloudSync[keyPath: keyPath] = $0; saveCloudSyncSettings() }
        )
    }

    private func startGoogleSignIn() {
        store.cloudSyncAuthError = nil
        Task {
            do {
                try await store.cloudSync.auth.signIn(clientID: store.cloudSyncClientIDDraft, clientSecret: store.cloudSyncClientSecretDraft)
                store.cloudSync.apply(enabled: store.isEnabled(.cloudSync), config: store.config.cloudSync, skipInitialSync: true)
            } catch {
                if let authError = error as? GoogleAuthError, case .cancelled = authError {
                    return
                }
                if !Task.isCancelled {
                    store.cloudSyncAuthError = error.localizedDescription
                }
            }
        }
    }

    private func pickLocalFolder(completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the iCloud Drive folder to sync with Google Drive."
        if let cloudRoot = CloudSyncService.detectICloudDrivePath() {
            panel.directoryURL = URL(fileURLWithPath: cloudRoot, isDirectory: true)
        }
        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let chosenPath = panel.url?.path else { return }
            MainActor.assumeIsolated {
                completion(chosenPath)
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            panel.begin(completionHandler: handleResponse)
        }
    }
}

private struct GoogleDriveFolderPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let auth: GoogleDriveAuth
    let onSelect: (RemoteDriveFolder) -> Void

    @State private var folders: [RemoteDriveFolder] = []
    @State private var stack: [RemoteDriveFolder] = [RemoteDriveFolder(id: "root", name: "My Drive")]
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadID = UUID()

    private var currentFolder: RemoteDriveFolder {
        stack.last ?? RemoteDriveFolder(id: "root", name: "My Drive")
    }

    private func prepareForNavigation() {
        isLoading = true
        folders = []
        errorMessage = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if stack.count > 1 {
                    Button {
                        prepareForNavigation()
                        stack.removeLast()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .help("Back")
                    .accessibilityLabel("Back to parent folder")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(currentFolder.name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if stack.count > 1 {
                        Text(stack.map(\.name).joined(separator: " / "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if isLoading {
                ProgressView("Loading folders…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else if let errorMessage {
                VStack(spacing: 10) {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(OrbitTheme.alertCoral)
                        .multilineTextAlignment(.center)
                    Button("Retry") {
                        prepareForNavigation()
                        reloadID = UUID()
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if folders.isEmpty {
                Text("No subfolders inside \(currentFolder.name).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(folders) { folder in
                    Button {
                        prepareForNavigation()
                        stack.append(folder)
                    } label: {
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(OrbitTheme.syncBlue)
                                .accessibilityHidden(true)
                            Text(folder.name)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens subfolder")
                }
                .frame(minHeight: 220)
            }

            HStack {
                Spacer()
                Button {
                    onSelect(currentFolder)
                    dismiss()
                } label: {
                    Text("Use “\(currentFolder.name)”")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.borderedProminent)
                .tint(OrbitTheme.syncButtonTint)
                .disabled(isLoading || errorMessage != nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(minWidth: 420, minHeight: 360)
        .task(id: "\(currentFolder.id)-\(reloadID)") {
            await loadFolders()
        }
    }

    private func loadFolders() async {
        isLoading = true
        errorMessage = nil
        do {
            let authRef = auth
            let token = try await authRef.validAccessToken()
            let tokenCtx = authRef.makeTokenContext(initialToken: token)
            let fetched = try await GoogleDriveClient.listFolders(
                parentID: currentFolder.id,
                accessToken: tokenCtx.provider(),
                tokenProvider: tokenCtx.provider,
                tokenRefresher: tokenCtx.refresher
            )
            guard !Task.isCancelled else { return }
            folders = fetched
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        guard !Task.isCancelled else { return }
        isLoading = false
    }
}
