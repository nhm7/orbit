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
        action: @escaping () async -> Void
    ) {
        cancel(identifier: identifier)

        let clampedInterval = max(60, interval)
        let scheduler = NSBackgroundActivityScheduler(identifier: "dev.nhm7.orbit.\(identifier)")
        scheduler.repeats = true
        scheduler.interval = clampedInterval
        scheduler.tolerance = max(15, clampedInterval * toleranceRatio)
        scheduler.qualityOfService = qos
        scheduler.schedule { [weak scheduler] completion in
            if scheduler?.shouldDefer == true {
                completion(.deferred)
                return
            }
            Task(priority: .utility) {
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

    func cancelAll() {
        for (_, scheduler) in schedulers {
            scheduler.invalidate()
        }
        schedulers.removeAll()
    }

    /// Returns true on desktop Macs (Mac mini, Studio, iMac) or when a MacBook is plugged in.
    nonisolated static func isOnACPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              !sources.isEmpty else {
            return true
        }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  let state = desc[kIOPSPowerSourceStateKey as String] as? String else {
                continue
            }
            if state == kIOPSACPowerValue as String {
                return true
            }
        }
        return false
    }
}
