import Foundation
import Darwin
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
    private let maxFileBytes: off_t = 1_048_576 // 1 MB rolling cap
    private let queue = DispatchQueue(label: "dev.nhm7.orbit.logger", qos: .background)
    private let systemLogger = Logger(subsystem: "dev.nhm7.orbit", category: "OrbitLogger")
    private var markedExists = false
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private init() {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        self.logFileURL = base.appendingPathComponent("Logs/Orbit/orbit.log", isDirectory: false)
        let exists = FileManager.default.fileExists(atPath: self.logFileURL.path)
        self.logFileExists = exists
        self.markedExists = exists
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

    private func openLogFileDescriptor() -> Int32 {
        Darwin.open(logFileURL.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
    }

    private func appendToFile(_ entry: LogEntry) {
        let fm = FileManager.default
        let dir = logFileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        } catch {
            systemLogger.error("Failed to create log directory: \(error.localizedDescription, privacy: .public)")
            return
        }

        var fd = openLogFileDescriptor()
        if fd < 0 {
            let err = errno
            systemLogger.error("Failed to open orbit.log (errno \(err, privacy: .public))")
            return
        }

        var st = stat()
        if fstat(fd, &st) == 0, st.st_size > maxFileBytes {
            Darwin.close(fd)
            let rotatedURL = dir.appendingPathComponent("orbit.log.1")
            do {
                if fm.fileExists(atPath: rotatedURL.path) {
                    try fm.removeItem(at: rotatedURL)
                }
                try fm.moveItem(at: logFileURL, to: rotatedURL)
            } catch {
                systemLogger.error("Failed to rotate orbit.log: \(error.localizedDescription, privacy: .public)")
            }
            fd = openLogFileDescriptor()
            if fd < 0 {
                let err = errno
                systemLogger.error("Failed to reopen orbit.log after rotation (errno \(err, privacy: .public))")
                return
            }
        }
        defer { Darwin.close(fd) }

        let safeCategory = entry.category
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let safeMessage = entry.message
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let line = "[\(formatter.string(from: entry.timestamp))] [\(entry.level.rawValue)] [\(safeCategory)] \(safeMessage)\n"
        guard let data = line.data(using: .utf8) else { return }

        let wroteAll = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                totalWritten += written
            }
            return true
        }

        if wroteAll {
            if !markedExists {
                markedExists = true
                DispatchQueue.main.async {
                    if !self.logFileExists {
                        self.logFileExists = true
                    }
                }
            }
        } else {
            let err = errno
            systemLogger.error("Failed to append to orbit.log (errno \(err, privacy: .public))")
        }
    }
}
