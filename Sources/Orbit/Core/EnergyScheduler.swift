import Foundation
import IOKit.ps
import os

/// Energy-efficient background scheduler built on NSBackgroundActivityScheduler.
/// Lets macOS coalesce wakeups and honor App Nap for minimal CPU & battery impact.
@MainActor
final class EnergyScheduler {
    private var schedulers: [String: NSBackgroundActivityScheduler] = [:]
    private let activeTasks = OSAllocatedUnfairLock<[String: (id: UUID, task: Task<Void, Never>)]>(initialState: [:])

    deinit {
        for (_, scheduler) in schedulers {
            scheduler.invalidate()
        }
        let running = activeTasks.withLock { map -> [Task<Void, Never>] in
            let tasks = map.values.map(\.task)
            map.removeAll()
            return tasks
        }
        for task in running {
            task.cancel()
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
        let taskStore = activeTasks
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
            let runID = UUID()
            let task = Task(priority: taskPriority) {
                defer {
                    taskStore.withLock { map in
                        if map[identifier]?.id == runID {
                            map.removeValue(forKey: identifier)
                        }
                    }
                }
                await action()
                completion(.finished)
            }
            let replaced = taskStore.withLock { map -> Task<Void, Never>? in
                let previous = map[identifier]?.task
                map[identifier] = (runID, task)
                return previous
            }
            replaced?.cancel()
        }
        schedulers[identifier] = scheduler
    }

    func cancel(identifier: String) {
        schedulers[identifier]?.invalidate()
        schedulers.removeValue(forKey: identifier)
        let task = activeTasks.withLock { map -> Task<Void, Never>? in
            map.removeValue(forKey: identifier)?.task
        }
        task?.cancel()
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
                MainActor.assumeIsolated {
                    let box = retainedBox.takeRetainedValue()
                    box.monitor?.onChange(isAC)
                }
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
        let currentSource = source
        let currentBox = box
        if currentSource != nil || currentBox != nil {
            if Thread.isMainThread {
                if let currentSource {
                    CFRunLoopRemoveSource(CFRunLoopGetMain(), currentSource, .commonModes)
                    CFRunLoopSourceInvalidate(currentSource)
                }
                if let currentBox {
                    DispatchQueue.main.async {
                        currentBox.release()
                    }
                }
            } else {
                nonisolated(unsafe) let src = currentSource
                nonisolated(unsafe) let retainedBox = currentBox
                DispatchQueue.main.async {
                    if let src {
                        CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
                        CFRunLoopSourceInvalidate(src)
                    }
                    retainedBox?.release()
                }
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
