import SwiftUI
import AppKit
import OrbitCore

struct CloudSyncView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var clientIDDraft = ""
    @State private var clientSecretDraft = ""
    @State private var authError: String?
    @State private var showOAuthSetup = false
    @State private var showFolderPicker = false
    @State private var showDeleteConfirm = false
    @State private var exclusionsDraft = ""
    @State private var exclusionsDirty = false
    @State private var detectFeedback: String?
    @State private var showMoreOptions = false

    private var iCloudExists: Bool {
        !store.config.cloudSync.iCloudDrivePath.isEmpty
            && FileManager.default.fileExists(atPath: store.config.cloudSync.iCloudDrivePath)
    }

    private var isBusy: Bool {
        store.isBusy(for: .cloudSync)
    }

    private var canSync: Bool {
        store.cloudSync.auth.isSignedIn && iCloudExists && !isBusy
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
                explanation: "Copies files between a Google Drive folder and an iCloud Drive folder. Review the direction and folders before syncing."
            )

            if store.config.cloudSync.dryRun {
                OrbitCard {
                    HStack(spacing: 10) {
                        Image(systemName: "eye")
                            .foregroundStyle(OrbitTheme.statusAmber)
                        Text("Test mode is on — Orbit only shows what would happen and won't change any files.")
                            .font(.subheadline)
                        Spacer()
                        Button("Turn Off") {
                            store.config.cloudSync.dryRun = false
                            store.saveAndApply(.cloudSync)
                        }
                        .controlSize(.small)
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
                                store.cloudSync.auth.signOut()
                                store.saveAndApply(.cloudSync)
                            }
                            .controlSize(.small)
                        } else if store.cloudSync.auth.isSigningIn {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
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
                            .tint(OrbitTheme.syncBlue)
                            .disabled(clientIDDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    if !store.cloudSync.auth.isSignedIn {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Google OAuth Client ID (Desktop app)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("123456-abc.apps.googleusercontent.com", text: $clientIDDraft)
                                .textFieldStyle(.roundedBorder)

                            if clientIDDraft.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text("Enter your Google OAuth Client ID above to enable Sign in.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            DisclosureGroup("Optional Client Secret & setup help", isExpanded: $showOAuthSetup) {
                                VStack(alignment: .leading, spacing: 8) {
                                    SecureField("Client Secret (only if Google gave you one)", text: $clientSecretDraft)
                                        .textFieldStyle(.roundedBorder)
                                    Text("To create one: enable Google Drive API, then create an OAuth client ID (Desktop app). Stored safely in your macOS Keychain.")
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
                            .foregroundStyle(.secondary)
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
                            }
                            Spacer()
                            Button("Use Entire My Drive") {
                                store.config.cloudSync.googleDriveFolderID = "root"
                                store.config.cloudSync.googleDriveFolderName = "My Drive"
                                store.config.cloudSync.lastChangePageToken = nil
                                store.saveAndApply(.cloudSync)
                            }
                            .controlSize(.small)
                            .disabled(store.config.cloudSync.googleDriveFolderID == "root")

                            Button("Choose Folder…") {
                                showFolderPicker = true
                            }
                            .controlSize(.small)
                        }
                    }

                    if let authError {
                        Text(authError)
                            .font(.caption)
                            .foregroundStyle(OrbitTheme.alertCoral)
                    }
                }
            }

            // MARK: iCloud Drive Folder
            OrbitCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("iCloud Drive Folder")
                        .font(.headline)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.config.cloudSync.iCloudDrivePath.isEmpty
                                 ? "Not chosen yet"
                                 : DriveHelpers.friendlyICloudDisplayName(for: store.config.cloudSync.iCloudDrivePath))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(iCloudExists ? .primary : OrbitTheme.statusAmber)
                                .help(store.config.cloudSync.iCloudDrivePath)
                            Text(iCloudExists ? "Watched automatically for changes." : "Pick your iCloud Drive folder or click Find Automatically.")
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
                        Button("Find Automatically") {
                            if let path = CloudSyncService.detectICloudDrivePath() {
                                store.config.cloudSync.iCloudDrivePath = path
                                detectFeedback = nil
                                store.saveAndApply(.cloudSync)
                            } else {
                                detectFeedback = "iCloud Drive folder wasn't found. Make sure you're signed into iCloud, or choose a folder manually."
                            }
                        }
                        .controlSize(.small)

                        Button("Choose…") {
                            detectFeedback = nil
                            pickLocalFolder {
                                store.config.cloudSync.iCloudDrivePath = $0
                                store.saveAndApply(.cloudSync)
                            }
                        }
                        .controlSize(.small)
                    }

                    if let detectFeedback {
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
                        Picker("Direction", selection: syncBinding(\.direction)) {
                            ForEach(SyncDirection.allCases) { dir in
                                Text(dir.label).tag(dir)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    if store.config.cloudSync.direction == .bidirectional {
                        Toggle(isOn: syncBinding(\.moveConflictsAside)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Keep a copy of some conflicting files")
                                    .font(.subheadline)
                                Text("Keeps a copy when versions differ in size and their modification times are within 2 minutes. Other changes may overwrite a file; keep a separate backup.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Toggle(isOn: Binding(
                            get: { store.config.cloudSync.propagateDeletions },
                            set: { newValue in
                                if newValue {
                                    showDeleteConfirm = true
                                } else {
                                    store.config.cloudSync.propagateDeletions = false
                                    store.saveAndApply(.cloudSync)
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Also delete removed files")
                                    .font(.subheadline)
                                Text("Moves files to Trash on the destination side when they aren't on the source side.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Divider()

                    HStack(alignment: .center, spacing: 10) {
                        if let summary = store.cloudSync.lastSummary {
                            let hasProblem = summary.abortedMessage != nil || summary.errors > 0
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.compactDescription)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(summary.abortedMessage != nil ? OrbitTheme.statusAmber : (summary.errors > 0 ? OrbitTheme.alertCoral : .primary))
                                HStack(spacing: 8) {
                                    Text("Last checked \(summary.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if hasProblem {
                                        Button("View Log") {
                                            store.selectedSidebarItem = .activity
                                        }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                    }
                                }
                            }
                        } else {
                            Text(store.isEnabled(.cloudSync)
                                 ? "Checks Google Drive quietly and watches iCloud Drive automatically."
                                 : "Turn on Cloud Sync above to run automatically, or click Sync Now.")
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

                        Button {
                            applyExclusionsIfDirty()
                            Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
                        } label: {
                            if isBusy {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Syncing…")
                                }
                            } else {
                                Label(
                                    store.config.cloudSync.dryRun ? "Run Test" : "Sync Now",
                                    systemImage: store.config.cloudSync.dryRun ? "eye" : "arrow.triangle.2.circlepath"
                                )
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OrbitTheme.syncBlue)
                        .disabled(!canSync)
                    }
                }
            }

            // MARK: More Options
            OrbitCard {
                DisclosureGroup("More options", isExpanded: $showMoreOptions) {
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
                                Text("15 min").tag(15)
                                Text("30 min").tag(30)
                                Text("1 hour").tag(60)
                                Text("2 hours").tag(120)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait after saving a file")
                                    .font(.subheadline.weight(.medium))
                                Text("Gives apps a moment to finish writing before uploading.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker("Wait after saving", selection: syncBinding(\.debounceSeconds)) {
                                Text("5 sec").tag(5)
                                Text("8 sec").tag(8)
                                Text("15 sec").tag(15)
                                Text("30 sec").tag(30)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        Divider()

                        Toggle(isOn: syncBinding(\.dryRun)) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Test mode")
                                    .font(.subheadline)
                                Text("Checks what would copy without changing any files.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Ignore files")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if exclusionsDirty {
                                    Button("Save") {
                                        applyExclusionsIfDirty()
                                    }
                                    .controlSize(.small)
                                }
                            }
                            Text("Names like node_modules or endings like *.tmp, separated by commas.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField(".DS_Store, *.tmp, node_modules", text: $exclusionsDraft)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: exclusionsDraft) { _, newValue in
                                    exclusionsDirty = (newValue != normalizedExclusions)
                                }
                                .onSubmit {
                                    applyExclusionsIfDirty()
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
            clientIDDraft = store.cloudSync.auth.savedClientID
            clientSecretDraft = store.cloudSync.auth.savedClientSecret
            if !exclusionsDirty {
                exclusionsDraft = normalizedExclusions
            }
            if store.config.cloudSync.iCloudDrivePath.isEmpty,
               let auto = CloudSyncService.detectICloudDrivePath() {
                store.config.cloudSync.iCloudDrivePath = auto
                store.saveAndApply(.cloudSync)
            }
        }
        .onDisappear {
            applyExclusionsIfDirty()
        }
        .confirmationDialog(
            "Also delete removed files?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Enable Trash Sync", role: .destructive) {
                store.config.cloudSync.propagateDeletions = true
                store.saveAndApply(.cloudSync)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("When a file is missing from the source folder, Orbit will move the matching file on the destination drive to Trash.")
        }
        .sheet(isPresented: $showFolderPicker) {
            GoogleDriveFolderPickerSheet(auth: store.cloudSync.auth) { folder in
                store.config.cloudSync.googleDriveFolderID = folder.id
                store.config.cloudSync.googleDriveFolderName = folder.name
                store.config.cloudSync.lastChangePageToken = nil
                store.saveAndApply(.cloudSync)
            }
        }
    }

    private func syncBinding<T>(_ keyPath: WritableKeyPath<CloudSyncConfig, T>) -> Binding<T> {
        Binding(
            get: { store.config.cloudSync[keyPath: keyPath] },
            set: { store.config.cloudSync[keyPath: keyPath] = $0; store.saveAndApply(.cloudSync) }
        )
    }

    private func startGoogleSignIn() {
        authError = nil
        Task {
            do {
                try await store.cloudSync.auth.signIn(clientID: clientIDDraft, clientSecret: clientSecretDraft)
                store.saveAndApply(.cloudSync)
            } catch {
                if !Task.isCancelled {
                    authError = error.localizedDescription
                }
            }
        }
    }

    private func applyExclusionsIfDirty() {
        guard exclusionsDirty else { return }
        store.config.cloudSync.excludePatterns = exclusionsDraft
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        exclusionsDirty = false
        exclusionsDraft = normalizedExclusions
        store.saveAndApply(.cloudSync)
    }

    private func pickLocalFolder(completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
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

    private var currentFolder: RemoteDriveFolder {
        stack.last ?? RemoteDriveFolder(id: "root", name: "My Drive")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if stack.count > 1 {
                    Button {
                        stack.removeLast()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Back to parent folder")
                }
                Text(currentFolder.name)
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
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
                        Task { await loadFolders() }
                    }
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if folders.isEmpty {
                Text("No subfolders inside \(currentFolder.name).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(folders) { folder in
                    Button {
                        stack.append(folder)
                    } label: {
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(OrbitTheme.syncBlue)
                            Text(folder.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(minHeight: 220)
            }

            HStack {
                Spacer()
                Button("Use \"\(currentFolder.name)\"") {
                    onSelect(currentFolder)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(OrbitTheme.syncBlue)
            }
        }
        .padding(18)
        .frame(width: 420, height: 360)
        .task(id: currentFolder.id) {
            await loadFolders()
        }
    }

    private func loadFolders() async {
        isLoading = true
        errorMessage = nil
        do {
            let token = try await auth.validAccessToken()
            folders = try await GoogleDriveClient.listFolders(parentID: currentFolder.id, accessToken: token)
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
        isLoading = false
    }
}
