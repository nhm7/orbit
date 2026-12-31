import Foundation
import IOKit.pwr_mgt
import AppKit
import OrbitCore

enum PowerPreset: String, CaseIterable, Codable, Identifiable {
    case off
    case displayAwake
    case server24x7
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Normal"
        case .displayAwake: return "Display Awake"
        case .server24x7: return "24×7 Server"
        case .custom: return "Custom"
        }
    }

    var description: String {
        switch self {
        case .off: return "Default macOS sleep behavior"
        case .displayAwake: return "Keep display & system awake"
        case .server24x7: return "Keep Mac awake, let display sleep (ideal for Mac mini)"
        case .custom: return "Fine-tune individual assertions"
        }
    }
}

struct PowerConfig: Codable, Equatable {
    var preset: PowerPreset
    var preventDisplaySleep: Bool
    var preventSystemSleep: Bool
    var durationMinutes: Int // 0 = indefinite (until turned off or quit)
    var watchGoogleDriveApp: Bool
    var autoRelaunchWatchedApps: Bool

    static var `default`: PowerConfig {
        PowerConfig(
            preset: .server24x7,
            preventDisplaySleep: false,
            preventSystemSleep: true,
            durationMinutes: 0,
            watchGoogleDriveApp: true,
            autoRelaunchWatchedApps: false
        )
    }
}

struct PmsetSnapshot: Equatable {
    var sleepMinutes: String = "—"
    var displaySleepMinutes: String = "—"
    var wakeOnNetwork: String = "—"
    var autoRestartOnPowerLoss: String = "—"
    var rawOutput: String = ""
}

/// Native IOKit power assertion manager (zero child caffeinate processes needed).
/// Keeps macOS / display awake with minimal energy overhead and releases cleanly on quit.
@MainActor
final class PowerManager: ObservableObject {
    @Published private(set) var health: ToolHealth = .idle
    @Published private(set) var isAsserting = false
    @Published private(set) var activeUntil: Date?
    @Published private(set) var pmsetSnapshot = PmsetSnapshot()
    @Published private(set) var isGoogleDriveRunning = false

    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0
    private var hasDisplayAssertion = false
    private var hasSystemAssertion = false
    private var expirationTimer: Timer?
    private let watchdogScheduler = EnergyScheduler()

    func apply(enabled: Bool, config: PowerConfig) {
        releaseAssertions()

        guard enabled && config.preset != .off else {
            health = .idle
            return
        }

        let wantDisplay: Bool
        let wantSystem: Bool
        switch config.preset {
        case .off:
            wantDisplay = false
            wantSystem = false
        case .displayAwake:
            wantDisplay = true
            wantSystem = true
        case .server24x7:
            wantDisplay = false
            wantSystem = true
        case .custom:
            wantDisplay = config.preventDisplaySleep
            wantSystem = config.preventSystemSleep
        }

        var acquiredAny = false
        if wantSystem {
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Orbit 24x7 Keep Awake" as CFString,
                &systemAssertionID
            )
            if result == kIOReturnSuccess {
                hasSystemAssertion = true
                acquiredAny = true
            }
        }

        if wantDisplay {
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Orbit Display Keep Awake" as CFString,
                &displayAssertionID
            )
            if result == kIOReturnSuccess {
                hasDisplayAssertion = true
                acquiredAny = true
            }
        }

        isAsserting = acquiredAny
        if acquiredAny {
            if config.durationMinutes > 0 {
                let target = Date().addingTimeInterval(TimeInterval(config.durationMinutes * 60))
                activeUntil = target
                expirationTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(config.durationMinutes * 60), repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        self?.releaseAssertions()
                        self?.health = .idle
                        OrbitLogger.shared.log(.info, category: "Power", "Keep Awake timer expired; normal sleep resumed")
                    }
                }
            } else {
                activeUntil = nil
            }
            health = .active
            OrbitLogger.shared.log(.info, category: "Power", "Assertions active (system: \(hasSystemAssertion), display: \(hasDisplayAssertion))")
        } else {
            health = .warning("No active assertion selected")
        }

        configureWatchdog(enabled: enabled && config.watchGoogleDriveApp, autoRelaunch: config.autoRelaunchWatchedApps)
        Task { await refreshSystemPowerSnapshot() }
    }

    func releaseAssertions() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        activeUntil = nil
        watchdogScheduler.cancel(identifier: "power.watchdog")

        if hasDisplayAssertion {
            IOPMAssertionRelease(displayAssertionID)
            hasDisplayAssertion = false
            displayAssertionID = 0
        }
        if hasSystemAssertion {
            IOPMAssertionRelease(systemAssertionID)
            hasSystemAssertion = false
            systemAssertionID = 0
        }
        isAsserting = false
    }

    func refreshSystemPowerSnapshot() async {
        let result = await ProcessRunner.run("/usr/bin/pmset", arguments: ["-g"])
        let parsed = ParsedPmset.parse(result.stdout)
        pmsetSnapshot = PmsetSnapshot(
            sleepMinutes: parsed.sleepMinutes,
            displaySleepMinutes: parsed.displaySleepMinutes,
            wakeOnNetwork: parsed.wakeOnNetwork,
            autoRestartOnPowerLoss: parsed.autoRestartOnPowerLoss,
            rawOutput: result.stdout
        )
        isGoogleDriveRunning = ProcessRunner.isProcessRunning(named: "Google Drive")
    }

    /// Generates the exact pmset command for Mac mini 24×7 headless/server reliability.
    static let recommendedMacMiniCommand = "sudo pmset -c sleep 0 disksleep 0 womp 1 autorestart 1 displaysleep 10"
    static let revertMacMiniCommand = "sudo pmset -c sleep 10 disksleep 10 womp 0 autorestart 0 displaysleep 10"

    func runAdminPmsetCommand(_ shellCommand: String) async -> Bool {
        let escaped = shellCommand
            .replacingOccurrences(of: "sudo ", with: "")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let result = await ProcessRunner.run("/usr/bin/osascript", arguments: ["-e", script], timeout: 60)
        await refreshSystemPowerSnapshot()
        if result.succeeded {
            OrbitLogger.shared.log(.info, category: "Power", "Updated pmset configuration")
        } else {
            OrbitLogger.shared.log(.warning, category: "Power", "pmset command cancelled or failed: \(result.stderr)")
        }
        return result.succeeded
    }

    private func configureWatchdog(enabled: Bool, autoRelaunch: Bool) {
        guard enabled else { return }
        watchdogScheduler.schedule(identifier: "power.watchdog", interval: 300, toleranceRatio: 0.25, qos: .background) { [weak self] in
            let running = ProcessRunner.isProcessRunning(named: "Google Drive")
            await MainActor.run {
                self?.isGoogleDriveRunning = running
            }
            if !running && autoRelaunch {
                let appURL = URL(fileURLWithPath: "/Applications/Google Drive.app")
                if FileManager.default.fileExists(atPath: appURL.path) {
                    _ = await MainActor.run {
                        NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
                    }
                    OrbitLogger.shared.log(.info, category: "Power", "Auto-relaunched Google Drive")
                }
            }
        }
    }
}
