import Foundation
import os

struct LogEntry: Identifiable, Equatable, Sendable {
    enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let category: String
    let message: String
}

final class OrbitLogger: ObservableObject {
    static let shared = OrbitLogger()

    @Published private(set) var entries: [LogEntry] = []
    @Published private(set) var logFileExists: Bool

    let logFileURL: URL
    private let maxMemoryEntries = 250
    private let maxFileBytes: UInt64 = 1_048_576 // 1 MB rolling cap
    private let queue = DispatchQueue(label: "dev.nhm7.orbit.logger", qos: .background)
    private let systemLogger = Logger(subsystem: "dev.nhm7.orbit", category: "OrbitLogger")
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private init() {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        self.logFileURL = base.appendingPathComponent("Logs/Orbit/orbit.log", isDirectory: false)
        self.logFileExists = FileManager.default.fileExists(atPath: self.logFileURL.path)
    }

    func log(_ level: LogEntry.Level, category: String, _ message: String) {
        let entry = LogEntry(timestamp: Date(), level: level, category: category, message: message)
        DispatchQueue.main.async {
            self.entries.insert(entry, at: 0)
            if self.entries.count > self.maxMemoryEntries {
                self.entries.removeLast(self.entries.count - self.maxMemoryEntries)
            }
        }
        queue.async { [weak self] in
            self?.appendToFile(entry)
        }
    }

    func clear() {
        DispatchQueue.main.async {
            self.entries.removeAll()
        }
    }

    /// Waits briefly for pending background log writes to finish before app termination.
    func flush(timeout: TimeInterval = 1.0) {
        let sem = DispatchSemaphore(value: 0)
        queue.async {
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeout)
    }

    private func appendToFile(_ entry: LogEntry) {
        let fm = FileManager.default
        let dir = logFileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            systemLogger.error("Failed to create log directory: \(error.localizedDescription, privacy: .public)")
            return
        }

        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = attrs[.size] as? UInt64,
           size > maxFileBytes {
            let rotatedURL = dir.appendingPathComponent("orbit.log.1")
            try? fm.removeItem(at: rotatedURL)
            try? fm.moveItem(at: logFileURL, to: rotatedURL)
        }

        let line = "[\(formatter.string(from: entry.timestamp))] [\(entry.level.rawValue)] [\(entry.category)] \(entry.message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if fm.fileExists(atPath: logFileURL.path) {
            do {
                let handle = try FileHandle(forWritingTo: logFileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                markLogFileExists()
            } catch {
                // Never fall back to atomic overwrite when the file already exists.
                systemLogger.error("Failed to append to orbit.log: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            do {
                try data.write(to: logFileURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logFileURL.path)
                markLogFileExists()
            } catch {
                systemLogger.error("Failed to create orbit.log: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func markLogFileExists() {
        DispatchQueue.main.async {
            if !self.logFileExists {
                self.logFileExists = true
            }
        }
    }
}
