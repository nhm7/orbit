import Foundation
import AppKit
import IOKit.pwr_mgt
import OrbitCore

enum PowerPreset: String, CaseIterable, Codable, Identifiable, Sendable {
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

struct PowerConfig: Codable, Equatable, Sendable {
    var preset: PowerPreset
    var preventDisplaySleep: Bool
    var preventSystemSleep: Bool
    var durationMinutes: Int // 0 = until turned off
    var activeUntil: Date?
    var previousACSnapshot: PmsetACSnapshot?

    static var `default`: PowerConfig {
        PowerConfig(preset: .macOnly, preventDisplaySleep: false, preventSystemSleep: true, durationMinutes: 0, activeUntil: nil, previousACSnapshot: nil)
    }

    init(
        preset: PowerPreset,
        preventDisplaySleep: Bool,
        preventSystemSleep: Bool,
        durationMinutes: Int,
        activeUntil: Date? = nil,
        previousACSnapshot: PmsetACSnapshot? = nil
    ) {
        self.preset = preset
        self.preventDisplaySleep = preventDisplaySleep
        self.preventSystemSleep = preventSystemSleep
        self.durationMinutes = durationMinutes
        self.activeUntil = activeUntil
        self.previousACSnapshot = previousACSnapshot
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = try c.decodeIfPresent(PowerPreset.self, forKey: .preset) ?? .macOnly
        preventDisplaySleep = try c.decodeIfPresent(Bool.self, forKey: .preventDisplaySleep) ?? false
        preventSystemSleep = try c.decodeIfPresent(Bool.self, forKey: .preventSystemSleep) ?? true
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
        activeUntil = try c.decodeIfPresent(Date.self, forKey: .activeUntil)
        previousACSnapshot = try c.decodeIfPresent(PmsetACSnapshot.self, forKey: .previousACSnapshot)
    }
}

/// Native IOKit power assertion manager (zero child caffeinate processes needed).
/// Persists timer end times across relaunches, checks expiration after system wake,
/// and saves a validated `pmset -g custom` AC snapshot only when 24×7 Mode succeeds.
@MainActor
final class PowerManager: ObservableObject {
    enum SystemProfileAction: Equatable {
        case turnOn
        case restore
    }

    @Published private(set) var health: ToolHealth = .off
    @Published private(set) var isAsserting = false
    @Published private(set) var activeSummary: String = "Keep Awake is off."
    @Published private(set) var activeUntil: Date?
    @Published private(set) var pmsetSnapshot = ParsedPmset()
    @Published private(set) var savedACSnapshot: PmsetACSnapshot?
    var hasSavedACSnapshot: Bool { savedACSnapshot != nil }
    var canRestoreSavedACSnapshot: Bool { savedACSnapshot?.restoreArguments() != nil }
    @Published private(set) var isRefreshingSnapshot = false
    @Published private(set) var applyingSystemAction: SystemProfileAction?
    var isApplyingSystemProfile: Bool { applyingSystemAction != nil }
    @Published var systemProfileFeedback: String?
    @Published private(set) var systemProfileIsError = false
    @Published private(set) var systemProfileWasCancelled = false
    @Published private(set) var snapshotReadFailed = false

    var onTimerExpired: (() -> Void)?
    var onActiveUntilChanged: ((Date?) -> Void)?
    var onConfigPersist: ((PowerConfig) -> Bool)?

    nonisolated(unsafe) private var displayAssertionID: IOPMAssertionID = 0
    nonisolated(unsafe) private var systemAssertionID: IOPMAssertionID = 0
    nonisolated(unsafe) private var hasDisplayAssertion = false
    nonisolated(unsafe) private var hasSystemAssertion = false
    nonisolated(unsafe) private var expirationTimer: Timer?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    private var activeConfig: PowerConfig = .default
    private var needsSnapshotRefresh = false
    private var hasUnpersistedACSnapshot = false
    private var lastReadableACSnapshot: PmsetACSnapshot?

    init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkExpirationOnWake()
            }
        }
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        expirationTimer?.invalidate()
        if hasDisplayAssertion {
            IOPMAssertionRelease(displayAssertionID)
        }
        if hasSystemAssertion {
            IOPMAssertionRelease(systemAssertionID)
        }
    }

    func apply(enabled: Bool, config: PowerConfig, preserveExistingDeadline: Bool = false) {
        let keepUnpersisted = hasUnpersistedACSnapshot && config.previousACSnapshot == nil && savedACSnapshot != nil
        activeConfig = config
        if keepUnpersisted {
            activeConfig.previousACSnapshot = savedACSnapshot
        } else {
            savedACSnapshot = config.previousACSnapshot
            hasUnpersistedACSnapshot = false
        }

        guard enabled else {
            releaseAssertions()
            activeSummary = "Keep Awake is off."
            health = .off
            if config.activeUntil != nil {
                activeConfig.activeUntil = nil
                onActiveUntilChanged?(nil)
            }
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
            releaseAssertions()
            activeSummary = "Choose at least one option below to keep awake."
            health = .warning("Select an option")
            if config.activeUntil != nil {
                activeConfig.activeUntil = nil
                onActiveUntilChanged?(nil)
            }
            return
        }

        // Respect persisted timer end time on relaunch or option change when requested.
        var targetDeadline: Date?
        var shouldPersistDeadline = false
        let clampedMinutes = min(max(0, config.durationMinutes), 525_600)
        if clampedMinutes > 0 {
            if preserveExistingDeadline, let existing = config.activeUntil {
                if existing <= Date() {
                    expireTimer(force: true)
                    return
                }
                targetDeadline = existing
            } else {
                targetDeadline = Date().addingTimeInterval(TimeInterval(clampedMinutes) * 60.0)
                shouldPersistDeadline = true
            }
        } else if config.activeUntil != nil {
            shouldPersistDeadline = true
        }

        var systemFailedCode: IOReturn?
        var displayFailedCode: IOReturn?
        let assertionsChanged = (hasSystemAssertion != wantSystem) || (hasDisplayAssertion != wantDisplay)

        if !wantSystem && hasSystemAssertion {
            let status = IOPMAssertionRelease(systemAssertionID)
            if status != kIOReturnSuccess {
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "Failed to release system sleep assertion (code \(status))")
            }
            hasSystemAssertion = false
            systemAssertionID = 0
        }
        if !wantDisplay && hasDisplayAssertion {
            let status = IOPMAssertionRelease(displayAssertionID)
            if status != kIOReturnSuccess {
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "Failed to release display sleep assertion (code \(status))")
            }
            hasDisplayAssertion = false
            displayAssertionID = 0
        }

        if wantSystem && !hasSystemAssertion {
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Orbit Keep Awake" as CFString,
                &systemAssertionID
            )
            if result == kIOReturnSuccess {
                hasSystemAssertion = true
            } else {
                systemFailedCode = result
            }
        }

        if wantDisplay && !hasDisplayAssertion {
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Orbit Display Keep Awake" as CFString,
                &displayAssertionID
            )
            if result == kIOReturnSuccess {
                hasDisplayAssertion = true
            } else {
                displayFailedCode = result
                if hasSystemAssertion {
                    OrbitLogger.shared.log(.warning, category: "Keep Awake", "Display sleep assertion failed (code \(result)); keeping Mac awake only")
                }
            }
        }

        let acquiredAny = hasSystemAssertion || hasDisplayAssertion
        isAsserting = acquiredAny
        if acquiredAny {
            if shouldPersistDeadline {
                activeConfig.activeUntil = targetDeadline
                onActiveUntilChanged?(targetDeadline)
            }
            if targetDeadline != activeUntil {
                expirationTimer?.invalidate()
                expirationTimer = nil
                if let deadline = targetDeadline {
                    scheduleExpiration(at: deadline)
                } else {
                    activeUntil = nil
                }
            }
            if hasSystemAssertion && hasDisplayAssertion {
                activeSummary = "Active — keeping your Mac and screen awake."
                health = .active("Mac & screen awake")
            } else if hasSystemAssertion {
                activeSummary = wantDisplay
                    ? "Active — keeping your Mac awake (screen assertion was denied)."
                    : "Active — keeping your Mac awake while the screen sleeps."
                health = wantDisplay ? .warning("Mac awake only") : .active("Mac awake")
            } else {
                if wantSystem {
                    let codeText = systemFailedCode.map { " (code \($0))" } ?? ""
                    OrbitLogger.shared.log(.warning, category: "Keep Awake", "System sleep assertion failed\(codeText); keeping screen awake only")
                }
                activeSummary = wantSystem
                    ? "Active — keeping your screen awake (Mac sleep assertion was denied)."
                    : "Active — keeping your screen awake."
                health = wantSystem ? .warning("Screen awake only") : .active("Screen awake")
            }
            if assertionsChanged {
                OrbitLogger.shared.log(.info, category: "Keep Awake", activeSummary)
            }
        } else {
            expirationTimer?.invalidate()
            expirationTimer = nil
            activeUntil = nil
            if activeConfig.activeUntil != nil {
                activeConfig.activeUntil = nil
                onActiveUntilChanged?(nil)
            }
            var details: [String] = []
            if let systemFailedCode { details.append("system \(systemFailedCode)") }
            if let displayFailedCode { details.append("display \(displayFailedCode)") }
            let detail = details.isEmpty ? "unknown error" : "code " + details.joined(separator: ", ")
            activeSummary = "macOS did not allow sleep prevention (\(detail))."
            health = .error("Failed")
            OrbitLogger.shared.log(.error, category: "Keep Awake", activeSummary)
        }
    }

    func stop() {
        releaseAssertions()
        activeSummary = "Keep Awake is off."
        health = .off
    }

    func releaseAssertions() {
        expirationTimer?.invalidate()
        expirationTimer = nil
        activeUntil = nil

        if hasDisplayAssertion {
            let status = IOPMAssertionRelease(displayAssertionID)
            if status != kIOReturnSuccess {
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "Failed to release display sleep assertion (code \(status))")
            }
            hasDisplayAssertion = false
            displayAssertionID = 0
        }
        if hasSystemAssertion {
            let status = IOPMAssertionRelease(systemAssertionID)
            if status != kIOReturnSuccess {
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "Failed to release system sleep assertion (code \(status))")
            }
            hasSystemAssertion = false
            systemAssertionID = 0
        }
        isAsserting = false
    }

    private func scheduleExpiration(at deadline: Date) {
        expirationTimer?.invalidate()
        activeUntil = deadline
        let remaining = max(1, deadline.timeIntervalSinceNow)
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.expireTimer()
            }
        }
        timer.tolerance = min(15, remaining * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        expirationTimer = timer
    }

    private func checkExpirationOnWake() {
        guard let until = activeUntil else { return }
        if until <= Date() {
            expireTimer()
        } else {
            scheduleExpiration(at: until)
        }
    }

    private func expireTimer(force: Bool = false) {
        if !force, let until = activeUntil, until > Date() {
            scheduleExpiration(at: until)
            return
        }
        releaseAssertions()
        activeSummary = "Timer finished — Keep Awake is off."
        health = .off
        activeConfig.activeUntil = nil
        // onTimerExpired clears both enabled and activeUntil in a single ConfigStore.save call.
        onTimerExpired?()
        OrbitLogger.shared.log(.info, category: "Keep Awake", "Timer finished; Keep Awake is off")
    }

    func refreshSystemPowerSnapshot() async {
        if isRefreshingSnapshot {
            needsSnapshotRefresh = true
            return
        }
        isRefreshingSnapshot = true
        defer { isRefreshingSnapshot = false }
        repeat {
            needsSnapshotRefresh = false
            let result = await ProcessRunner.run("/usr/bin/pmset", arguments: ["-g", "custom"], timeout: 10)
            guard result.succeeded, !result.stdout.isEmpty else {
                snapshotReadFailed = true
                let detail = result.stderr.isEmpty
                    ? (result.succeeded ? "empty output" : "exit \(result.exitCode)")
                    : result.stderr
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "Could not read pmset -g custom: \(detail)")
                continue
            }
            let parsed = ParsedPmset.parse(result.stdout, requireACSection: true)
            if parsed == ParsedPmset() {
                snapshotReadFailed = true
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "pmset -g custom output did not include readable AC Power settings")
                continue
            }
            snapshotReadFailed = false
            pmsetSnapshot = parsed
            lastReadableACSnapshot = PmsetACSnapshot.parseCustomOutput(result.stdout)
        } while needsSnapshotRefresh
    }

    private static let alwaysOnArgs = ["pmset", "-c", "sleep", "0", "disksleep", "0", "womp", "1", "autorestart", "1", "displaysleep", "10"]
    private static let normalArgs = ["pmset", "-c", "sleep", "10", "disksleep", "10", "womp", "0", "autorestart", "0", "displaysleep", "10"]

    var recommendedAlwaysOnCommand: String {
        if let snapshot = lastReadableACSnapshot {
            let scoped = snapshot.alwaysOnArguments()
            if scoped.count > 1 {
                return "sudo pmset \(scoped.joined(separator: " "))"
            }
        }
        return "sudo \(Self.alwaysOnArgs.joined(separator: " "))"
    }

    private static func scopedNormalArgs(for snapshot: PmsetACSnapshot) -> [String] {
        var args = ["-c"]
        if snapshot.sleep != nil { args.append(contentsOf: ["sleep", "10"]) }
        if snapshot.disksleep != nil { args.append(contentsOf: ["disksleep", "10"]) }
        if snapshot.womp != nil { args.append(contentsOf: ["womp", "0"]) }
        if snapshot.autorestart != nil { args.append(contentsOf: ["autorestart", "0"]) }
        if snapshot.displaysleep != nil { args.append(contentsOf: ["displaysleep", "10"]) }
        return args.count > 1 ? ["pmset"] + args : normalArgs
    }

    private func readCurrentACSnapshot(failureMessage: String) async -> PmsetACSnapshot? {
        let current = await ProcessRunner.run("/usr/bin/pmset", arguments: ["-g", "custom"], timeout: 10)
        guard current.succeeded, let snapshot = PmsetACSnapshot.parseCustomOutput(current.stdout) else {
            let detail = !current.succeeded
                ? (current.stderr.isEmpty ? "exit \(current.exitCode)" : current.stderr)
                : "missing or invalid AC Power section"
            systemProfileIsError = true
            systemProfileFeedback = failureMessage
            OrbitLogger.shared.log(.warning, category: "Keep Awake", "\(failureMessage) (\(detail))")
            return nil
        }
        lastReadableACSnapshot = snapshot
        return snapshot
    }

    func applySystemProfile(alwaysOn: Bool) async {
        guard !isApplyingSystemProfile else { return }
        applyingSystemAction = alwaysOn ? .turnOn : .restore
        systemProfileFeedback = nil
        systemProfileIsError = false
        systemProfileWasCancelled = false
        defer { applyingSystemAction = nil }

        var pendingBackup: PmsetACSnapshot?
        if alwaysOn && activeConfig.previousACSnapshot?.restoreArguments() == nil {
            if let readOnlyReason = ConfigStore.readOnlyMessage {
                let msg = "Can't save a backup of your current plugged-in power settings right now, so no changes were made."
                systemProfileIsError = true
                systemProfileFeedback = msg
                OrbitLogger.shared.log(.warning, category: "Keep Awake", "\(msg) (\(readOnlyReason))")
                return
            }
            guard let snapshot = await readCurrentACSnapshot(
                failureMessage: "Couldn't back up your current plugged-in power settings, so no changes were made."
            ) else {
                return
            }
            pendingBackup = snapshot
        }

        let restoringSnapshot: Bool
        let clearingCorruptSnapshot: Bool
        let argList: [String]
        if alwaysOn {
            restoringSnapshot = false
            clearingCorruptSnapshot = false
            if let referenceSnapshot = pendingBackup ?? activeConfig.previousACSnapshot {
                let scoped = referenceSnapshot.alwaysOnArguments()
                argList = scoped.count > 1 ? ["pmset"] + scoped : Self.alwaysOnArgs
            } else {
                argList = Self.alwaysOnArgs
            }
        } else if let saved = activeConfig.previousACSnapshot {
            if let restore = saved.restoreArguments() {
                restoringSnapshot = true
                clearingCorruptSnapshot = false
                argList = ["pmset"] + restore
            } else {
                restoringSnapshot = false
                clearingCorruptSnapshot = true
                guard let liveSnapshot = await readCurrentACSnapshot(
                    failureMessage: "Couldn't read your current plugged-in power settings, so no changes were made."
                ) else {
                    return
                }
                argList = Self.scopedNormalArgs(for: liveSnapshot)
            }
        } else {
            restoringSnapshot = false
            clearingCorruptSnapshot = false
            guard let liveSnapshot = await readCurrentACSnapshot(
                failureMessage: "Couldn't read your current plugged-in power settings, so no changes were made."
            ) else {
                return
            }
            argList = Self.scopedNormalArgs(for: liveSnapshot)
        }

        let command = "/usr/bin/\(argList.joined(separator: " "))"
        let script = "do shell script \"\(command)\" with administrator privileges"
        let result = await ProcessRunner.run("/usr/bin/osascript", arguments: ["-e", script], timeout: 180)
        if result.succeeded {
            var saveFailed = false
            if let pendingBackup {
                activeConfig.previousACSnapshot = pendingBackup
                savedACSnapshot = pendingBackup
                if onConfigPersist?(activeConfig) == true {
                    hasUnpersistedACSnapshot = false
                } else {
                    hasUnpersistedACSnapshot = true
                    saveFailed = true
                }
            } else if restoringSnapshot || clearingCorruptSnapshot {
                if onConfigPersist == nil || ConfigStore.readOnlyMessage != nil {
                    saveFailed = true
                } else {
                    let previousSnapshot = activeConfig.previousACSnapshot
                    activeConfig.previousACSnapshot = nil
                    if onConfigPersist?(activeConfig) == true {
                        savedACSnapshot = nil
                        hasUnpersistedACSnapshot = false
                    } else {
                        activeConfig.previousACSnapshot = previousSnapshot
                        saveFailed = true
                    }
                }
            }
            await refreshSystemPowerSnapshot()
            let msg: String
            if alwaysOn {
                msg = saveFailed
                    ? "24×7 settings turned on, but Orbit couldn't save the backup to your settings file."
                    : "24×7 settings turned on for supported plugged-in power keys."
            } else if restoringSnapshot {
                msg = saveFailed
                    ? "Restored your previous plugged-in power settings, but Orbit couldn't clear the saved backup in your settings file."
                    : "Restored your previous plugged-in power settings."
            } else {
                msg = saveFailed
                    ? "Suggested plugged-in power defaults applied, but Orbit couldn't clear the saved backup in your settings file."
                    : "Suggested plugged-in power defaults applied."
            }
            systemProfileIsError = saveFailed
            systemProfileWasCancelled = false
            systemProfileFeedback = msg
            OrbitLogger.shared.log(saveFailed ? .warning : .info, category: "Keep Awake", msg)
        } else if result.stderr == "Command cancelled"
                    || result.stderr.contains("(-128)")
                    || result.stderr.localizedCaseInsensitiveContains("user canceled")
                    || result.stderr.localizedCaseInsensitiveContains("user cancelled") {
            systemProfileIsError = false
            systemProfileWasCancelled = true
            systemProfileFeedback = "Cancelled — no settings were changed."
        } else if result.stderr.hasPrefix("Command timed out") {
            await refreshSystemPowerSnapshot()
            let suffix = alwaysOn
                ? "macOS settings may have changed without saving a backup."
                : "macOS settings may have changed while your saved backup remained in Orbit."
            let msg = "Password prompt timed out. Check the readings above — if you approved the prompt right before timeout, \(suffix)"
            systemProfileIsError = true
            systemProfileWasCancelled = false
            systemProfileFeedback = msg
            OrbitLogger.shared.log(.warning, category: "Keep Awake", msg)
        } else {
            let detail = result.stderr.isEmpty ? "exit \(result.exitCode)" : result.stderr
            let msg = "Couldn't update macOS power settings: \(detail)"
            systemProfileIsError = true
            systemProfileWasCancelled = false
            systemProfileFeedback = msg
            OrbitLogger.shared.log(.warning, category: "Keep Awake", msg)
        }
    }
}
