import SwiftUI
import AppKit

struct CloudSyncView: View {
    @EnvironmentObject private var store: OrbitStore
    @State private var exclusionsDraft: String = ""

    private var isAdvanced: Bool {
        store.configMode(for: .cloudSync) == .advanced
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OrbitTheme.sectionSpacing) {
            ToolHeaderView(tool: .cloudSync)

            OrbitCard {
                VStack(alignment: .leading, spacing: 14) {
                    folderRow(
                        label: "Google Drive Folder",
                        path: store.config.cloudSync.googleDrivePath,
                        onChoose: { pickFolder { store.config.cloudSync.googleDrivePath = $0; store.saveAndApply(.cloudSync) } },
                        onDetect: {
                            if let path = CloudSyncService.detectGoogleDrivePath() {
                                store.config.cloudSync.googleDrivePath = path
                                store.saveAndApply(.cloudSync)
                            }
                        }
                    )

                    Divider()

                    folderRow(
                        label: "iCloud Drive Folder",
                        path: store.config.cloudSync.iCloudDrivePath,
                        onChoose: { pickFolder { store.config.cloudSync.iCloudDrivePath = $0; store.saveAndApply(.cloudSync) } },
                        onDetect: {
                            if let path = CloudSyncService.detectICloudDrivePath() {
                                store.config.cloudSync.iCloudDrivePath = path
                                store.saveAndApply(.cloudSync)
                            }
                        }
                    )
                }
            }

            OrbitCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Sync Direction")
                            .font(.headline)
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

                    Divider()

                    HStack {
                        if let summary = store.cloudSync.lastSummary {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(summary.compactDescription)
                                    .font(.subheadline.weight(.medium))
                                Text("Last run \(summary.timestamp.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Event-driven via macOS FSEvents with low energy overhead.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            Task { await store.cloudSync.syncNow(overrideConfig: store.config.cloudSync) }
                        } label: {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(OrbitTheme.syncBlue)
                        .disabled(store.cloudSync.health.isBusy)
                    }
                }
            }

            if isAdvanced {
                OrbitCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Advanced Sync Options")
                            .font(.headline)

                        Stepper(
                            "Safety sweep interval: \(store.config.cloudSync.sweepIntervalMinutes) min",
                            value: Binding(
                                get: { store.config.cloudSync.sweepIntervalMinutes },
                                set: { store.config.cloudSync.sweepIntervalMinutes = $0; store.saveAndApply(.cloudSync) }
                            ),
                            in: 5...240,
                            step: 5
                        )

                        Stepper(
                            "FSEvents debounce: \(store.config.cloudSync.debounceSeconds) sec",
                            value: Binding(
                                get: { store.config.cloudSync.debounceSeconds },
                                set: { store.config.cloudSync.debounceSeconds = $0; store.saveAndApply(.cloudSync) }
                            ),
                            in: 2...60
                        )

                        Toggle("Dry-run preview mode (log changes without writing)", isOn: Binding(
                            get: { store.config.cloudSync.dryRun },
                            set: { store.config.cloudSync.dryRun = $0; store.saveAndApply(.cloudSync) }
                        ))

                        Toggle("Save conflict copies when both files changed recently", isOn: Binding(
                            get: { store.config.cloudSync.moveConflictsAside },
                            set: { store.config.cloudSync.moveConflictsAside = $0; store.saveAndApply(.cloudSync) }
                        ))

                        Toggle("Propagate deletions to Trash (one-way modes only)", isOn: Binding(
                            get: { store.config.cloudSync.propagateDeletions },
                            set: { store.config.cloudSync.propagateDeletions = $0; store.saveAndApply(.cloudSync) }
                        ))

                        Toggle("Reopen Google Drive if it stops running", isOn: Binding(
                            get: { store.config.cloudSync.autoRelaunchGoogleDrive },
                            set: { store.config.cloudSync.autoRelaunchGoogleDrive = $0; store.saveAndApply(.cloudSync) }
                        ))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Exclude patterns (comma-separated)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField(".DS_Store, *.tmp, node_modules", text: $exclusionsDraft)
                                .textFieldStyle(.roundedBorder)
                                .onAppear {
                                    exclusionsDraft = store.config.cloudSync.excludePatterns.joined(separator: ", ")
                                }
                                .onSubmit {
                                    store.config.cloudSync.excludePatterns = exclusionsDraft
                                        .split(separator: ",")
                                        .map { $0.trimmingCharacters(in: .whitespaces) }
                                        .filter { !$0.isEmpty }
                                    store.saveAndApply(.cloudSync)
                                }
                        }
                    }
                }
            }

            OrbitCard {
                MenuBarPinToggle(tool: .cloudSync)
            }
        }
    }

    private func folderRow(label: String, path: String, onChoose: @escaping () -> Void, onDetect: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.subheadline.weight(.medium))
                Text(path.isEmpty ? "Not configured" : path)
                    .font(.caption)
                    .foregroundStyle(path.isEmpty ? .orange : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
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
