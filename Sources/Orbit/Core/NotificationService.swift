import Foundation
import AppKit
import UserNotifications

final class NotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    var onOpenSoftwareUpdate: (() -> Void)?

    private override init() {
        super.init()
        if isAppBundle {
            UNUserNotificationCenter.current().delegate = self
            refreshAuthorizationStatus()
        }
    }

    var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func refreshAuthorizationStatus() {
        guard isAppBundle else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async {
                if self.authorizationStatus != status {
                    self.authorizationStatus = status
                }
            }
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                OrbitLogger.shared.log(.warning, category: "Notifications", "Authorization request failed: \(error.localizedDescription)")
            }
            self.refreshAuthorizationStatus()
        }
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Returns `true` if notifications are enabled and currently authorized/provisional when queued.
    @discardableResult
    func send(title: String, body: String, enabled: Bool, identifier: String? = nil) async -> Bool {
        guard enabled, isAppBundle else { return false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let status = settings.authorizationStatus
        await MainActor.run {
            if self.authorizationStatus != status {
                self.authorizationStatus = status
            }
        }
        guard status == .authorized || status == .provisional else {
            return false
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: identifier ?? "dev.nhm7.orbit.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            return true
        } catch {
            OrbitLogger.shared.log(.warning, category: "Notifications", "Failed to deliver notification: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.identifier
        if id.contains("macos-update") {
            DispatchQueue.main.async {
                if let handler = self.onOpenSoftwareUpdate {
                    handler()
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
                completionHandler()
            }
        } else {
            completionHandler()
        }
    }
}
