import Foundation
import IOKit.pwr_mgt
import OrbitCore

enum PowerPreset: String, CaseIterable, Codable, Identifiable {
    case macOnly
    case macAndDisplay
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .macOnly: return "Mac Only"
        case .macAndDisplay: return "Mac & Screen"
        case .custom: return "Custom"
        }
    }

    var description: String {
        switch self {
        case .macOnly: return "Your Mac stays awake in the background while the screen turns off normally."
        case .macAndDisplay: return "Both your Mac and your screen stay awake."
        case .custom: return "Choose separately whether your Mac and screen stay awake."
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "server24x7", "macOnly", "off": self = .macOnly
        case "displayAwake", "macAndDisplay": self = .macAndDisplay
        case "custom": self = .custom
        default: self = .macOnly
        }
    }
}

struct PowerConfig: Codable, Equatable {
    var preset: PowerPreset
    var preventDisplaySleep: Bool
    var preventSystemSleep: Bool
    var durationMinutes: Int // 0 = until turned off

    static var `default`: PowerConfig {
        PowerConfig(
            preset: .macOnly,
            preventDisplaySleep: false,
            preventSystemSleep: true,
            durationMinutes: 0
        )
    }

    init(preset: PowerPreset, preventDisplaySleep: Bool, preventSystemSleep: Bool, durationMinutes: Int) {
        self.preset = preset
        self.preventDisplaySleep = preventDisplaySleep
        self.preventSystemSleep = preventSystemSleep
        self.durationMinutes = durationMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(PowerPreset.self, forKey: .preset) ?? .macOnly
        preventDisplaySleep = try c.decodeIfPresent(Bool.self, forKey: .preventDisplaySleep) ?? false
        preventSystemSleep = try c.decodeIfPresent(Bool.self, forKey: .preventSystemSleep) ?? true
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
    }
}

struct PmsetSnapshot: Equatable {
    var sleepMinutes: String = "—"
    var displaySleepMinutes: String = "—"
    var wakeOnNetwork: String = "—"
    var autoRestartOnPowerLoss: String = "—"
}

/// Native IOKit power assertion manager (zero child caffeinate processes needed).
/// Keeps your Mac and/or screen awake while Orbit is running, releasing cleanly on quit.
@MainActor
final class PowerManager: ObservableObject {
    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var isAsserting = false
    @Published private(set) var activeSummary: String = "Off — normal macOS sleep."
    @Published private(set) var activeUntil: Date?
    @Published private(set) var lastTimerEndedAt: Date?
    @Published private(set) var pmsetSnapshot = PmsetSnapshot()
    @Published private(set) var isApplyingSystemProfile = false
    @Published var systemProfileFeedback: String?

    var onTimerExpired: (() -> Void)?

    private var displayAssertionID: IOPMAssertionID = 0
    private var systemAssertionID: IOPMAssertionID = 0
    private var hasDisplayAssertion = false
    private var hasSystemAssertion = false
    private var expirationTimer: Timer?

    func apply(enabled: Bool, config: PowerConfig) {
        releaseAssertions()
        lastTimerEndedAt = nil

        guard enabled else {
            activeSummary = "Off — normal macOS sleep."
            health = .off
            return
        }

        let wantDisplay: Bool
        let wantSystem: Bool
        switch config.preset {
        case .macOnly:
            wantDisplay = false
            wantSystem = true
        case .macAndDisplay:
            wantDisplay = true
            wantSystem = true
        case .custom:
            wantDisplay = config.preventDisplaySleep
            wantSystem = config.preventSystemSleep
        }

        if !wantDisplay && !wantSystem {
            activeSummary = "Choose at least one option below to keep awake."
            health = .warning("Select an option")
            return
        }

        var acquiredAny = false
        var failedCode: IOReturn?

        if wantSystem {
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Orbit Keep Awake" as CFString,
                &systemAssertionID
            )
            if result == kIOReturnSuccess {
                hasSystemAssertion = true
                acquiredAny = true
            } else {
                failedCode = result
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
            } else {
                failedCode = result
            }
        }

        isAsserting = acquiredAny
        if acquiredAny {
            if config.durationMinutes > 0 {
                let seconds = TimeInterval(config.durationMinutes * 60)
                let target = Date().addingTimeInterval(seconds)
                activeUntil = target
                let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        self.releaseAssertions()
                        self.lastTimerEndedAt = Date()
                        self.activeSummary = "Timer finished — normal sleep resumed."
                        self.health = .off
                        self.onTimerExpired?()
                        OrbitLogger.shared.log(.info, category: "Keep Awake", "Timer finished; normal sleep resumed")
                    }
                }
                timer.tolerance = min(30, seconds * 0.05)
                expirationTimer = timer
            } else {
                activeUntil = nil
            }

            if hasSystemAssertion && hasDisplayAssertion {
                activeSummary = "Keeping your Mac and screen awake."
                health = .active("Mac & screen awake")
            } else if hasSystemAssertion {
                activeSummary = "Keeping your Mac awake while the screen can sleep."
                health = .active("Mac awake")
            } else {
                activeSummary = "Keeping your screen awake."
                health = .active("Screen awake")
            }
            OrbitLogger.shared.log(.info, category: "Keep Awake", activeSummary)
        } else {
            let detail = failedCode.map { "code \($0)" } ?? "unknown error"
            activeSummary = "macOS did not allow sleep prevention (\(detail))."
            health = .error("Failed")
            OrbitLogger.shared.log(.error, category: "Keep Awake", activeSummary)
        }
    }

    func stop() {
        releaseAssertions()
        activeSummary = "Off — normal macOS sleep."
        health = .off
    }

    func releaseAssertions() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        activeUntil = nil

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
        // Prefer `pmset -g custom` so we always read the AC Power (plugged-in) profile accurately.
        let result = await ProcessRunner.run("/usr/bin/pmset", arguments: ["-g", "custom"])
        let output = result.succeeded && !result.stdout.isEmpty
            ? result.stdout
            : (await ProcessRunner.run("/usr/bin/pmset", arguments: ["-g"])).stdout
        let parsed = ParsedPmset.parse(output)
        pmsetSnapshot = PmsetSnapshot(
            sleepMinutes: parsed.sleepMinutes,
            displaySleepMinutes: parsed.displaySleepMinutes,
            wakeOnNetwork: parsed.wakeOnNetwork,
            autoRestartOnPowerLoss: parsed.autoRestartOnPowerLoss
        )
    }

    static let recommendedAlwaysOnCommand = "sudo pmset -c sleep 0 disksleep 0 womp 1 autorestart 1 displaysleep 10"
    static let suggestedDefaultsCommand = "sudo pmset -c sleep 10 disksleep 10 womp 0 autorestart 0 displaysleep 10"

    func applySystemProfile(alwaysOn: Bool) async {
        isApplyingSystemProfile = true
        systemProfileFeedback = nil
        defer { isApplyingSystemProfile = false }

        let args = alwaysOn
            ? "/usr/bin/pmset -c sleep 0 disksleep 0 womp 1 autorestart 1 displaysleep 10"
            : "/usr/bin/pmset -c sleep 10 disksleep 10 womp 0 autorestart 0 displaysleep 10"
        let script = "do shell script \"\(args)\" with administrator privileges"
        let result = await ProcessRunner.run("/usr/bin/osascript", arguments: ["-e", script], timeout: 180)
        await refreshSystemPowerSnapshot()

        if result.succeeded {
            systemProfileFeedback = alwaysOn
                ? "Always-on settings applied for plugged-in power."
                : "Suggested default sleep settings restored."
            OrbitLogger.shared.log(.info, category: "Keep Awake", systemProfileFeedback!)
        } else if result.stderr.localizedCaseInsensitiveContains("cancel") || result.stderr.contains("-128") {
            systemProfileFeedback = "Cancelled — no system settings were changed."
        } else {
            systemProfileFeedback = "Couldn't update macOS power settings: \(result.stderr)"
            OrbitLogger.shared.log(.warning, category: "Keep Awake", systemProfileFeedback!)
        }
    }
}
