import SwiftUI
import AppKit

final class OrbitAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: OrbitStore?

    func applicationWillTerminate(_ notification: Notification) {
        if let store {
            Task { @MainActor in
                store.shutdown()
            }
        }
    }
}

@main
struct OrbitApp: App {
    @NSApplicationDelegateAdaptor(OrbitAppDelegate.self) private var appDelegate
    @StateObject private var store = OrbitStore()

    var body: some Scene {
        Window("Orbit", id: "main") {
            MainWindowView()
                .environmentObject(store)
                .frame(minWidth: 780, minHeight: 540)
                .onAppear {
                    appDelegate.store = store
                }
        }
        .defaultSize(width: 900, height: 620)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))

        MenuBarExtra {
            MenuBarView()
                .environmentObject(store)
        } label: {
            Image(systemName: store.power.isAsserting ? "circle.circle.fill" : "circle.dashed.inset.filled")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.window)
    }
}
