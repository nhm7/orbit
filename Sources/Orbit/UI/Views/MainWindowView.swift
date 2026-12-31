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
                        HStack(spacing: 8) {
                            Image(systemName: tool.symbolName)
                                .foregroundStyle(store.isEnabled(tool) ? tool.accentColor : .secondary)
                                .frame(width: 18)
                            Text(tool.title)
                            Spacer()
                            if store.isEnabled(tool) {
                                Circle()
                                    .fill(store.health(for: tool).color)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .tag(SidebarItem.tool(tool))
                    }
                }

                Section("System") {
                    Label("Activity", systemImage: "list.bullet.rectangle")
                        .tag(SidebarItem.activity)
                    Label("Settings", systemImage: "gearshape")
                        .tag(SidebarItem.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 250)
        } detail: {
            ScrollView {
                detailView
                    .padding(OrbitTheme.contentPadding)
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Color(nsColor: .windowBackgroundColor))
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
