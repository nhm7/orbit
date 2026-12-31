import SwiftUI
import AppKit

final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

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
                    store.refreshPowerSource()
                    store.updateDockIconVisibility(windowOpen: true)
                }
                .onDisappear {
                    store.updateDockIconVisibility(windowOpen: false)
                }
        }
        .defaultSize(width: 960, height: 640)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    store.selectedSidebarItem = .settings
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


private struct OrbitCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var store: OrbitStore

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                store.selectedSidebarItem = .settings
                openWindow(id: "main")
                NSApp.activate()
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}
