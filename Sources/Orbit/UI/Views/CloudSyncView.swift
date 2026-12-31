import SwiftUI
import AppKit
import OrbitCore

struct CloudSyncView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var exclusionsDraft: String = ""
    @State private var exclusionsDirty = false
    @State private var detectFeedback: String?

    private var isAdvanced: Bool {
        store.configMode(for: .cloudSync) == .advanced
    }

    private var googleExists: Bool {
        !store.config.cloudSync.googleDrivePath.isEmpty && FileManager.default.fileExists(atPath: store.config.cloudSync.googleDrivePath)
    }

    private var iCloudExists: Bool {
        !store.config.cloudSync.iCloudDrivePath.isEmpty && FileManager.default.fileExists(atPath: store.config.cloudSync.iCloudDrivePath)
    }

    private var foldersOverlap: Bool {
        googleExists && iCloudExists && !SyncRules.areFoldersSafeToSync(
            first: store.config.cloudSync.googleDrivePath,
            second: store.config.cloudSync.iCloudDrivePath
        )
    }

    private var canSync: Bool {
        googleExists && iCloudExists && !foldersOverlap && !store.cloudSync.health.isBusy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(
                tool: .cloudSync,
                explanation: "Automatically keeps a Google Drive folder and an iCloud Drive folder in sync. Watches for changes in the background with minimal energy use."
            )

            if store.config.cloudSync.dryRun {
                OrbitCard {
                    HStack(spacing: 10) {
                        Image(systemName: "eye")
                            .foregroundStyle(OrbitTheme.statusAmber)
                        Text("Preview mode is on — Orbit will report what would change without modifying any files.")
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

            OrbitCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Folders")
                        .font(.headline)

                    folderRow(
                        label: "Google Drive Folder",
                        friendlyName: friendlyFolderName(store.config.cloudSync.googleDrivePath, defaultLabel: "Google Drive"),
                        path: store.config.cloudSync.googleDrivePath,
                        exists: googleExists,
                        onChoose: {
                            detectFeedback = nil
                            pickFolder {
                                store.config.cloudSync.googleDrivePath = $0
                                store.saveAndApply(.cloudSync)
                            }
                        },
                        onDetect: {
                            if let path = CloudSyncService.detectGoogleDrivePath() {
                                store.config.cloudSync.googleDrivePath = path
                                detectFeedback = nil
                                store.saveAndApply(.cloudSync)
                            } else {
                                detectFeedback = "Google Drive folder wasn't found automatically. Make sure Google Drive is installed, or choose the folder manually."
                            }
                        }
                    )

                    Divider()

                    folderRow(
                        label: "iCloud Drive Folder",
                        friendlyName: friendlyFolderName(store.config.cloudSync.iCloudDrivePath, defaultLabel: "iCloud Drive"),
                        path: store.config.cloudSync.iCloudDrivePath,
                        exists: iCloudExists,
                        onChoose: {
                            detectFeedback = nil
                            pickFolder {
                                store.config.cloudSync.iCloudDrivePath = $0
                                store.saveAndApply(.cloudSync)
                            }
                        },
                        onDetect: {
                            if let path = CloudSyncService.detectICloudDrivePath() {
                                store.config.cloudSync.iCloudDrivePath = path
                                detectFeedback = nil
                                store.saveAndApply(.cloudSync)
                            } else {
                                detectFeedback = "iCloud Drive folder wasn't found automatically. Check that iCloud Drive is signed in, or choose a folder manually."
                            }
                        }
                    )

                    if let detectFeedback {
                        Text(detectFeedback)
                            .font(.caption)
                            .foregroundStyle(OrbitTheme.statusAmber)
                    }
                    if foldersOverlap {
                        Text("These folders overlap or are inside each other. Please pick two separate folders.")
                            .font(.caption)
                            .foregroundStyle(OrbitTheme.alertCoral)
                    }
                }
            }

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
                        Toggle("Keep both copies if the same file changes on both sides within 2 minutes", isOn: Binding(
                            get: { store.config.cloudSync.moveConflictsAside },
                            set: { store.config.cloudSync.moveConflictsAside = $0; store.saveAndApply(.cloudSync) }
                        ))
                        .font(.subheadline)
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
                                 ? "Watching both folders automatically for changes."
                                 : "Turn on Cloud Sync above to watch automatically, or run a manual sync.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            applyExclusionsIfDirty()
                            Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
                        } label: {
                            Label(
                                store.config.cloudSync.dryRun ? "Preview Sync" : "Sync Now",
                                systemImage: store.config.cloudSync.dryRun ? "eye" : "arrow.triangle.2.circlepath"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OrbitTheme.syncBlue)
                        .disabled(!canSync)
                    }
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Advanced Options")
                            .font(.headline)

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Full folder check")
                                    .font(.subheadline.weight(.medium))
                                Text("Extra safety scan in case a cloud app missed a file event")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper("\(store.config.cloudSync.sweepIntervalMinutes) min", value: Binding(
                                get: { store.config.cloudSync.sweepIntervalMinutes },
                                set: { store.config.cloudSync.sweepIntervalMinutes = $0; store.saveAndApply(.cloudSync) }
                            ), in: 5...240, step: 5)
                            .fixedSize()
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Wait after edits before syncing")
                                    .font(.subheadline.weight(.medium))
                                Text("Groups rapid saves together so Orbit doesn't sync half-written files")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Stepper("\(store.config.cloudSync.debounceSeconds) sec", value: Binding(
                                get: { store.config.cloudSync.debounceSeconds },
                                set: { store.config.cloudSync.debounceSeconds = $0; store.saveAndApply(.cloudSync) }
                            ), in: 2...60)
                            .fixedSize()
                        }

                        Divider()

                        Toggle("Preview mode (show changes without modifying files)", isOn: Binding(
                            get: { store.config.cloudSync.dryRun },
                            set: { store.config.cloudSync.dryRun = $0; store.saveAndApply(.cloudSync) }
                        ))

                        Toggle("Move deleted files to Trash in the destination folder (one-way only)", isOn: Binding(
                            get: { store.config.cloudSync.propagateDeletions },
                            set: { store.config.cloudSync.propagateDeletions = $0; store.saveAndApply(.cloudSync) }
                        ))
                        .disabled(store.config.cloudSync.direction == .bidirectional)

                        if CloudSyncService.isGoogleDriveAppInstalled() {
                            Toggle("Open Google Drive before syncing if it's closed", isOn: Binding(
                                get: { store.config.cloudSync.autoRelaunchGoogleDrive },
                                set: { store.config.cloudSync.autoRelaunchGoogleDrive = $0; store.saveAndApply(.cloudSync) }
                            ))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Skip these files or extensions")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if exclusionsDirty {
                                    Button("Save List") {
                                        applyExclusionsIfDirty()
                                    }
                                    .controlSize(.small)
                                }
                            }
                            Text("Use exact names (like node_modules) or file endings (like *.tmp). Separate with commas.")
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
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .cloudSync)
            }
        }
        .onDisappear {
            applyExclusionsIfDirty()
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

    private func friendlyFolderName(_ path: String, defaultLabel: String) -> String {
        if path.isEmpty { return "Not chosen yet" }
        if path.contains("com~apple~CloudDocs") {
            let last = URL(fileURLWithPath: path).lastPathComponent
            return last == "com~apple~CloudDocs" ? "iCloud Drive" : "iCloud Drive / \(last)"
        }
        if path.contains("GoogleDrive-") {
            return "Google Drive / \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        return URL(fileURLWithPath: path).lastPathComponent.isEmpty ? defaultLabel : URL(fileURLWithPath: path).lastPathComponent
    }

    private func folderRow(
        label: String,
        friendlyName: String,
        path: String,
        exists: Bool,
        onChoose: @escaping () -> Void,
        onDetect: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(label)
                        .font(.subheadline.weight(.medium))
                    if !path.isEmpty && !exists {
                        Text("Folder missing")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(OrbitTheme.statusAmber)
                    }
                }
                Text(path.isEmpty ? "Not chosen yet" : friendlyName)
                    .font(.caption)
                    .foregroundStyle(path.isEmpty || !exists ? OrbitTheme.statusAmber : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path.isEmpty ? "No folder chosen" : path)
            }
            Spacer()
            if !path.isEmpty && exists {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.small)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal \(label) in Finder")
            }
            Button("Auto-Detect", action: onDetect)
                .controlSize(.small)
            Button("Choose…", action: onChoose)
                .controlSize(.small)
        }
    }

    private func pickFolder(completion: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            completion(url.path)
        }
    }
}
