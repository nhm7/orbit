import Foundation
import IOKit.ps

/// Energy-efficient background scheduler built on NSBackgroundActivityScheduler.
/// Lets macOS coalesce wakeups and honor App Nap for minimal CPU & battery impact.
final class EnergyScheduler {
    private var schedulers: [String: NSBackgroundActivityScheduler] = [:]

    func schedule(
        identifier: String,
        interval: TimeInterval,
        toleranceRatio: Double = 0.25,
        qos: QualityOfService = .background,
        action: @escaping () async -> Void
    ) {
        cancel(identifier: identifier)

        let scheduler = NSBackgroundActivityScheduler(identifier: "dev.nhm7.orbit.\(identifier)")
        scheduler.repeats = true
        scheduler.interval = max(60, interval)
        scheduler.tolerance = max(15, interval * toleranceRatio)
        scheduler.qualityOfService = qos
        scheduler.schedule { completion in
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
    static func isOnACPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              !sources.isEmpty else {
            return true // Desktop Mac without battery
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
