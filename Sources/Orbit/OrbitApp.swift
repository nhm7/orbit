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
    @StateObject private var store: OrbitStore

    init() {
        let createdStore = OrbitStore()
        _store = StateObject(wrappedValue: createdStore)
    }

    var body: some Scene {
        Window("Orbit", id: "main") {
            MainWindowView()
                .environmentObject(store)
                .frame(minWidth: 780, minHeight: 540)
                .onAppear {
                    appDelegate.onTerminate = {
                        MainActor.assumeIsolated {
                            store.shutdown()
                        }
                    }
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
            OrbitCommands(store: store)
        }

        MenuBarExtra {
            MenuBarView()
                .environmentObject(store)
        } label: {
            Image(nsImage: OrbitMenuBarIcon.image(active: store.hasAnyActiveTool))
                .accessibilityLabel(store.hasAnyActiveTool ? "Orbit — Tools active" : "Orbit")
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
