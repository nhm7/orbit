import Foundation
import IOKit.ps

/// Energy-efficient background scheduler built on NSBackgroundActivityScheduler.
/// Lets macOS coalesce wakeups and honor App Nap for minimal CPU & battery impact.
@MainActor
final class EnergyScheduler {
    private var schedulers: [String: NSBackgroundActivityScheduler] = [:]

    deinit {
        for (_, scheduler) in schedulers {
            scheduler.invalidate()
        }
    }

    func schedule(
        identifier: String,
        interval: TimeInterval,
        toleranceRatio: Double = 0.25,
        qos: QualityOfService = .background,
        action: @escaping @Sendable () async -> Void
    ) {
        cancel(identifier: identifier)

        let clampedInterval = max(60, interval)
        let scheduler = NSBackgroundActivityScheduler(identifier: "dev.nhm7.orbit.\(identifier)")
        scheduler.repeats = true
        scheduler.interval = clampedInterval
        scheduler.tolerance = max(15, clampedInterval * toleranceRatio)
        scheduler.qualityOfService = qos
        scheduler.schedule { [weak scheduler] completion in
            guard let scheduler else {
                completion(.finished)
                return
            }
            if scheduler.shouldDefer {
                completion(.deferred)
                return
            }
            let taskPriority: TaskPriority
            switch qos {
            case .background: taskPriority = .background
            case .utility: taskPriority = .utility
            case .userInitiated: taskPriority = .userInitiated
            case .userInteractive: taskPriority = .high
            default: taskPriority = .utility
            }
            Task(priority: taskPriority) {
                await action()
                completion(.finished)
            }
        }
        schedulers[identifier] = scheduler
    }

    func cancel(identifier: String) {
        schedulers[identifier]?.invalidate()
        schedulers.removeValue(forKey: identifier)
    }

    /// Returns true on desktop Macs (Mac mini, Studio, iMac) or when a MacBook is plugged into AC power.
    nonisolated static func isOnACPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let powerType = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? else {
            return true
        }
        return powerType == (kIOPSACPowerValue as String)
    }
}

/// Live IOKit power-source observer using `IOPSNotificationCreateRunLoopSource` on the main run loop.
@MainActor
final class PowerSourceMonitor {
    private final class WeakBox: @unchecked Sendable {
        weak var monitor: PowerSourceMonitor?
        init(_ monitor: PowerSourceMonitor) { self.monitor = monitor }
    }

    nonisolated(unsafe) private var source: CFRunLoopSource?
    nonisolated(unsafe) private var box: Unmanaged<WeakBox>?
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        let weakBox = WeakBox(self)
        let retained = Unmanaged.passRetained(weakBox)
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let retainedBox = Unmanaged<WeakBox>.fromOpaque(context).retain()
            let isAC = EnergyScheduler.isOnACPower()
            DispatchQueue.main.async {
                let box = retainedBox.takeRetainedValue()
                box.monitor?.onChange(isAC)
            }
        }
        if let created = IOPSNotificationCreateRunLoopSource(callback, retained.toOpaque())?.takeRetainedValue() {
            self.source = created
            self.box = retained
            CFRunLoopAddSource(CFRunLoopGetMain(), created, .commonModes)
        } else {
            retained.release()
        }
    }

    deinit {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        if let box {
            DispatchQueue.main.async {
                box.release()
            }
        }
    }

    func stop() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            self.source = nil
        }
        if let box {
            self.box = nil
            DispatchQueue.main.async {
                box.release()
            }
        }
    }
}
