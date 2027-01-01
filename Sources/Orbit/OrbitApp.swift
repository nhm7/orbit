import SwiftUI
import AppKit

final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
    var confirmTerminate: (() -> Bool)?
    var onTerminate: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let confirmTerminate else { return .terminateNow }
        return confirmTerminate() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor(OrbitAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @StateObject private var store: OrbitStore

    init() {
        let createdStore = OrbitStore()
        _store = StateObject(wrappedValue: createdStore)
        appDelegate.confirmTerminate = {
            MainActor.assumeIsolated {
                guard let message = createdStore.quitConfirmationMessage() else { return true }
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
        appDelegate.onTerminate = {
            MainActor.assumeIsolated {
                createdStore.shutdown()
            }
        }
    }

    private var menuBarAccessibilityLabel: String {
        if store.needsAttention {
            return "Orbit — Needs attention"
        }
        return store.hasAnyActiveTool ? "Orbit — Tools active" : "Orbit"
    }

    var body: some Scene {
        Window("Orbit", id: "main") {
            MainWindowView()
                .environmentObject(store)
                .frame(minWidth: 780, minHeight: 540)
                .onAppear {
                    let open = openWindow
                    store.onOpenMainWindow = { open(id: "main") }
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
                    store.selectedSidebarItem = .settings
                    store.updateDockIconVisibility(windowOpen: true)
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .keyboardShortcut(",", modifiers: .command)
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
            Image(nsImage: OrbitMenuBarIcon.image(active: store.hasAnyActiveTool, needsAttention: store.needsAttention))
                .accessibilityLabel(menuBarAccessibilityLabel)
        }
        .menuBarExtraStyle(.window)
    }
}
