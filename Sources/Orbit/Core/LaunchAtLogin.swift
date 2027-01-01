import Foundation
import ServiceManagement

enum LaunchAtLogin {
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static var isEnabled: Bool {
        status == .enabled
    }

    static var requiresApproval: Bool {
        status == .requiresApproval
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Result<SMAppService.Status, Error> {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                let current = SMAppService.mainApp.status
                if current == .enabled || current == .requiresApproval {
                    try SMAppService.mainApp.unregister()
                }
            }
            return .success(SMAppService.mainApp.status)
        } catch {
            OrbitLogger.shared.log(.warning, category: "Login", "Could not update login item: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
