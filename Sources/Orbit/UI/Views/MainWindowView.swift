import SwiftUI

struct MainWindowView: View {
    @EnvironmentObject private var store: OrbitStore

    var body: some View {
        NavigationSplitView {
            List(selection: $store.selectedSidebarItem) {
                Section {
                    Label("Overview", systemImage: "square.grid.2x2")
                        .tag(SidebarItem.overview)
                }

                Section("Tools") {
                    ForEach(ToolID.allCases) { tool in
                        let health = store.health(for: tool)
                        HStack(spacing: 8) {
                            Image(systemName: tool.symbolName)
                                .foregroundStyle(store.isEnabled(tool) ? tool.accentColor : .secondary)
                                .frame(width: 18)
                                .accessibilityHidden(true)
                            Text(tool.title)
                            Spacer()
                            if health.isBusy {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                                    .help(health.label)
                                    .accessibilityHidden(true)
                            } else if health != .off {
                                Circle()
                                    .fill(health.color)
                                    .frame(width: 6, height: 6)
                                    .help(health.label)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(health.label)
                        .tag(SidebarItem.tool(tool))
                    }
                }

                Section("System") {
                    Label("Activity Log", systemImage: "list.bullet.rectangle")
                        .tag(SidebarItem.activity)
                    Label("Settings", systemImage: "gearshape")
                        .tag(SidebarItem.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
        } detail: {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("detail-top")
                        if ConfigStore.readOnlyDueToFailedBackup {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(OrbitTheme.statusAmber)
                                    .accessibilityHidden(true)
                                Text("Orbit couldn't read or back up config.json, so changes aren't being saved. Check Settings or fix the file in Finder, then relaunch Orbit.")
                                    .font(.caption)
                                    .foregroundStyle(OrbitTheme.statusAmber)
                                Spacer()
                            }
                            .padding(.horizontal, OrbitTheme.contentPadding)
                            .padding(.top, 12)
                            .frame(maxWidth: 880, alignment: .leading)
                        }
                        detailView
                            .padding(OrbitTheme.contentPadding)
                            .frame(maxWidth: 880, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                .onChange(of: store.selectedSidebarItem) { _, _ in
                    proxy.scrollTo("detail-top", anchor: .top)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationTitle(store.selectedSidebarItem.navigationTitle)
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch store.selectedSidebarItem {
        case .overview:
            OverviewView()
        case .tool(.cloudSync):
            CloudSyncView()
        case .tool(.power):
            PowerView()
        case .tool(.upgrade):
            UpgradeView()
        case .tool(.cleaner):
            CleanerView()
        case .activity:
            ActivityLogView()
        case .settings:
            SettingsView()
        }
    }
}
