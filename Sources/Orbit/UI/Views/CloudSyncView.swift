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
    @State private var exclusionsDraft = ""
    @State private var exclusionsDirty = false
    @State private var detectFeedback: String?
    @State private var showMoreOptions = false

    private var iCloudExists: Bool {
        !store.config.cloudSync.iCloudDrivePath.isEmpty
            && FileManager.default.fileExists(atPath: store.config.cloudSync.iCloudDrivePath)
    }

    private var canSync: Bool {
        store.cloudSync.auth.isSignedIn && iCloudExists && !store.cloudSync.health.isBusy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .cloudSync,
                explanation: "Connects directly to Google Drive using Google's API — no Google Drive Desktop app needed. Keeps a Google Drive folder matching your iCloud Drive folder."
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
                                Text("Sign in with your Google account to sync directly via the Drive API.")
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
                        } else {
                            Button {
                                startGoogleSignIn()
                            } label: {
                                if store.cloudSync.auth.isSigningIn {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("Sign in with Google", systemImage: "person.badge.key")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(OrbitTheme.syncBlue)
                            .disabled(store.cloudSync.auth.isSigningIn || clientIDDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }

                    if !store.cloudSync.auth.isSignedIn {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Google OAuth Client ID (Desktop app)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("123456-abc.apps.googleusercontent.com", text: $clientIDDraft)
                                .textFieldStyle(.roundedBorder)

                            DisclosureGroup("Optional Client Secret & setup help", isExpanded: $showOAuthSetup) {
                                VStack(alignment: .leading, spacing: 8) {
                                    SecureField("Client Secret (only if Google gave you one)", text: $clientSecretDraft)
                                        .textFieldStyle(.roundedBorder)
                                    Text("To create one: open Google Cloud Console → enable Google Drive API → Credentials → Create OAuth client ID (Desktop app). Stored safely in your macOS Keychain.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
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
                            Button("Use My Drive Root") {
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
                                 : friendlyICloudName(store.config.cloudSync.iCloudDrivePath))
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
                        Picker("Direction", selection: Binding(
                            get: { store.config.cloudSync.direction },
                            set: { store.config.cloudSync.direction = $0; store.saveAndApply(.cloudSync) }
                        )) {
                            ForEach(SyncDirection.allCases) { dir in
                                Text(dir.label).tag(dir)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    if store.config.cloudSync.direction == .bidirectional {
                        Toggle(isOn: Binding(
                            get: { store.config.cloudSync.moveConflictsAside },
                            set: { store.config.cloudSync.moveConflictsAside = $0; store.saveAndApply(.cloudSync) }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Save both versions if a file changes on both drives")
                                    .font(.subheadline)
                                Text("Prevents accidental overwrites when the same file is edited on both sides within 2 minutes.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Toggle(isOn: Binding(
                            get: { store.config.cloudSync.propagateDeletions },
                            set: { store.config.cloudSync.propagateDeletions = $0; store.saveAndApply(.cloudSync) }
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

                    HStack {
                        if let summary = store.cloudSync.lastSummary {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.compactDescription)
                                    .font(.subheadline.weight(.medium))
                                Text("Last checked \(summary.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(store.isEnabled(.cloudSync)
                                 ? "Checks Google Drive quietly and watches iCloud Drive automatically."
                                 : "Turn on Cloud Sync above to run automatically, or click Sync Now.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            applyExclusionsIfDirty()
                            Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
                        } label: {
                            Label(
                                store.config.cloudSync.dryRun ? "Run Test" : "Sync Now",
                                systemImage: store.config.cloudSync.dryRun ? "eye" : "arrow.triangle.2.circlepath"
                            )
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
                            Picker("Check interval", selection: Binding(
                                get: { store.config.cloudSync.sweepIntervalMinutes },
                                set: { store.config.cloudSync.sweepIntervalMinutes = $0; store.saveAndApply(.cloudSync) }
                            )) {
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
                            Picker("Wait after saving", selection: Binding(
                                get: { store.config.cloudSync.debounceSeconds },
                                set: { store.config.cloudSync.debounceSeconds = $0; store.saveAndApply(.cloudSync) }
                            )) {
                                Text("5 sec").tag(5)
                                Text("8 sec").tag(8)
                                Text("15 sec").tag(15)
                                Text("30 sec").tag(30)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }

                        Divider()

                        Toggle(isOn: Binding(
                            get: { store.config.cloudSync.dryRun },
                            set: { store.config.cloudSync.dryRun = $0; store.saveAndApply(.cloudSync) }
                        )) {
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
                                .onAppear {
                                    exclusionsDraft = store.config.cloudSync.excludePatterns
                                        .filter { !$0.contains("\r") && !$0.contains("\n") }
                                        .joined(separator: ", ")
                                }
                                .onChange(of: exclusionsDraft) { _, newValue in
                                    let current = store.config.cloudSync.excludePatterns.joined(separator: ", ")
                                    exclusionsDirty = (newValue != current)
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
            if store.config.cloudSync.iCloudDrivePath.isEmpty,
               let auto = CloudSyncService.detectICloudDrivePath() {
                store.config.cloudSync.iCloudDrivePath = auto
                store.saveAndApply(.cloudSync)
            }
        }
        .onDisappear {
            applyExclusionsIfDirty()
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

    private func startGoogleSignIn() {
        authError = nil
        Task {
            do {
                try await store.cloudSync.auth.signIn(clientID: clientIDDraft, clientSecret: clientSecretDraft)
                store.saveAndApply(.cloudSync)
            } catch {
                authError = error.localizedDescription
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
        store.saveAndApply(.cloudSync)
    }

    private func friendlyICloudName(_ path: String) -> String {
        if path.contains("com~apple~CloudDocs") {
            let last = URL(fileURLWithPath: path).lastPathComponent
            return last == "com~apple~CloudDocs" ? "iCloud Drive" : "iCloud Drive / \(last)"
        }
        return URL(fileURLWithPath: path).lastPathComponent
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
                        Task { await loadFolders() }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.borderless)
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
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(OrbitTheme.alertCoral)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else if folders.isEmpty {
                Text("No subfolders inside \(currentFolder.name).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(folders) { folder in
                    HStack {
                        Image(systemName: "folder")
                            .foregroundStyle(OrbitTheme.syncBlue)
                        Text(folder.name)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        stack.append(folder)
                        Task { await loadFolders() }
                    }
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
        .task {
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
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
