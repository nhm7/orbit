import SwiftUI
import AppKit

final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
    var confirmTerminate: (() -> Bool)?
    var onTerminate: (() -> Void)?
    var onOpenMainWindow: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let confirmTerminate else { return .terminateNow }
        return confirmTerminate() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onOpenMainWindow?()
        }
        return true
    }
}

private struct MenuBarLabelView: View {
    @EnvironmentObject private var store: OrbitStore
    @Environment(\.openWindow) private var openWindow
    let appDelegate: OrbitAppDelegate

    private var accessibilityLabel: String {
        if store.needsAttention {
            return "Orbit — Needs attention"
        }
        return store.hasAnyActiveTool ? "Orbit — Tools active" : "Orbit"
    }

    var body: some View {
        Image(nsImage: OrbitMenuBarIcon.image(active: store.hasAnyActiveTool, needsAttention: store.needsAttention))
            .accessibilityLabel(accessibilityLabel)
            .onAppear {
                let open = openWindow
                let targetStore = store
                let handler: () -> Void = { [weak targetStore] in
                    targetStore?.updateDockIconVisibility(windowOpen: true)
                    open(id: "main")
                    NSApp.activate()
                }
                store.onOpenMainWindow = handler
                appDelegate.onOpenMainWindow = handler
            }
    }
}

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor(OrbitAppDelegate.self) private var appDelegate
    @StateObject private var store: OrbitStore

    init() {
        let createdStore = OrbitStore()
        _store = StateObject(wrappedValue: createdStore)
        appDelegate.confirmTerminate = { [weak createdStore] in
            MainActor.assumeIsolated {
                guard let message = createdStore?.quitConfirmationMessage() else { return true }
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = "Quit Orbit?"
                alert.informativeText = message
                alert.alertStyle = .warning
                alert.addButton(withTitle: "Cancel")
                let quitButton = alert.addButton(withTitle: "Quit Anyway")
                quitButton.hasDestructiveAction = true
                return alert.runModal() == .alertSecondButtonReturn
            }
        }
        appDelegate.onTerminate = { [weak createdStore] in
            MainActor.assumeIsolated {
                createdStore?.shutdown()
            }
        }
        appDelegate.onOpenMainWindow = { [weak createdStore] in
            MainActor.assumeIsolated {
                createdStore?.requestOpenMainWindow()
            }
        }
    }

    private var refreshMenuTitle: String {
        switch store.selectedSidebarItem {
        case .tool(.cloudSync): return "Test Cloud Sync"
        case .tool(.power): return "Refresh Power Settings"
        case .tool(.upgrade): return "Check for Updates"
        case .tool(.cleaner): return "Scan Caches"
        case .overview: return "Refresh Power Status"
        case .activity: return "Refresh Log Status"
        case .settings: return "Refresh Notification Status"
        }
    }

    var body: some Scene {
        Window("Orbit", id: "main") {
            MainWindowView()
                .environmentObject(store)
                .frame(minWidth: 780, minHeight: 540)
                .onAppear {
                    store.refreshPowerSource()
                    store.updateDockIconVisibility(windowOpen: true)
                }
                .onDisappear {
                    store.updateDockIconVisibility(windowOpen: false)
                }
        }
        .defaultSize(width: 960, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    store.requestOpenMainWindow(tab: .settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Navigate") {
                Button("Overview") { store.requestOpenMainWindow(tab: .overview) }
                    .keyboardShortcut("1", modifiers: .command)
                Divider()
                Button("Cloud Sync") { store.requestOpenMainWindow(tab: .tool(.cloudSync)) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Keep Awake") { store.requestOpenMainWindow(tab: .tool(.power)) }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Upgrades") { store.requestOpenMainWindow(tab: .tool(.upgrade)) }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Cleaner") { store.requestOpenMainWindow(tab: .tool(.cleaner)) }
                    .keyboardShortcut("5", modifiers: .command)
                Divider()
                Button("Activity Log") { store.requestOpenMainWindow(tab: .activity) }
                    .keyboardShortcut("6", modifiers: .command)
                Button("Settings") { store.requestOpenMainWindow(tab: .settings) }
                    .keyboardShortcut("7", modifiers: .command)
                Divider()
                Button(refreshMenuTitle) {
                    store.refreshActiveTool()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!store.canRefreshActiveTool)
            }
            CommandGroup(replacing: .help) {
                Button("Orbit Help on GitHub") {
                    if let url = URL(string: "https://github.com/nhm7/orbit#readme") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(store)
        } label: {
            MenuBarLabelView(appDelegate: appDelegate)
                .environmentObject(store)
        }
        .menuBarExtraStyle(.window)
    }
}
