import Foundation
import UserNotifications

final class NotificationService {
    static let shared = NotificationService()

    private init() {}

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    func requestAuthorizationIfNeeded() {
        guard isAppBundle else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                OrbitLogger.shared.log(.warning, category: "Notifications", "Authorization request failed: \(error.localizedDescription)")
            }
        }
    }

    func send(title: String, body: String, enabled: Bool) {
        guard enabled, isAppBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "dev.nhm7.orbit.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                OrbitLogger.shared.log(.warning, category: "Notifications", "Failed to deliver notification: \(error.localizedDescription)")
            }
        }
    }
}
