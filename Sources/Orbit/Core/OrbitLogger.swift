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
    private let queue = DispatchQueue(label: "dev.nhm7.orbit.logger", qos: .utility)
    private let systemLogger = Logger(subsystem: "dev.nhm7.orbit", category: "OrbitLogger")
    private var markedExists = false
    private var lastRotationFailureSize: off_t?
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

    func refreshLogFileExists() {
        queue.async { [weak self] in
            guard let self else { return }
            let exists = FileManager.default.fileExists(atPath: self.logFileURL.path)
            self.markedExists = exists
            DispatchQueue.main.async {
                if self.logFileExists != exists {
                    self.logFileExists = exists
                }
            }
        }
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

    private static func sanitizeLogField(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            if scalar.value == 0x0A || scalar.value == 0x0D || scalar.value == 0x09 {
                result.append(" ")
            } else if scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) {
                continue
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private func appendToFile(_ entry: LogEntry) {
        let fm = FileManager.default
        let dir = logFileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attrs = try fm.attributesOfItem(atPath: dir.path)
            guard attrs[.type] as? FileAttributeType != .typeSymbolicLink else {
                systemLogger.error("Refusing to write orbit.log through a symbolic link directory")
                return
            }
            let currentMode = (attrs[.posixPermissions] as? NSNumber)?.intValue
            if currentMode != 0o700 {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            }
        } catch {
            systemLogger.error("Failed to prepare log directory: \(error.localizedDescription, privacy: .public)")
            return
        }

        var fd = openLogFileDescriptor()
        if fd < 0 {
            let err = errno
            systemLogger.error("Failed to open orbit.log (errno \(err, privacy: .public))")
            return
        }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            systemLogger.error("Refusing to write to non-regular orbit.log")
            return
        }
        if st.st_size > maxFileBytes {
            let shouldRetryRotation: Bool
            if let failedSize = lastRotationFailureSize {
                shouldRetryRotation = st.st_size >= failedSize + 262_144
            } else {
                shouldRetryRotation = true
            }
            if shouldRetryRotation {
                Darwin.close(fd)
                let rotatedURL = dir.appendingPathComponent("orbit.log.1")
                if Darwin.rename(logFileURL.path, rotatedURL.path) != 0 {
                    let err = errno
                    lastRotationFailureSize = st.st_size
                    systemLogger.error("Failed to rotate orbit.log atomically (errno \(err, privacy: .public))")
                } else {
                    lastRotationFailureSize = nil
                }
                fd = openLogFileDescriptor()
                if fd < 0 {
                    let err = errno
                    systemLogger.error("Failed to reopen orbit.log after rotation (errno \(err, privacy: .public))")
                    return
                }
                var reopenedSt = stat()
                guard fstat(fd, &reopenedSt) == 0, (reopenedSt.st_mode & S_IFMT) == S_IFREG else {
                    Darwin.close(fd)
                    return
                }
            }
        } else {
            lastRotationFailureSize = nil
        }
        defer { Darwin.close(fd) }

        let safeCategory = Self.sanitizeLogField(entry.category)
        let safeMessage = Self.sanitizeLogField(entry.message)
        let line = "[\(formatter.string(from: entry.timestamp))] [\(entry.level.rawValue)] [\(safeCategory)] \(safeMessage)\n"
        guard let data = line.data(using: .utf8) else { return }

        let writeResult: (ok: Bool, err: Int32) = data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return (true, 0) }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    let currentErr = errno
                    if currentErr == EINTR { continue }
                    return (false, currentErr)
                }
                totalWritten += written
            }
            return (true, 0)
        }

        if writeResult.ok {
            if !markedExists {
                markedExists = true
                DispatchQueue.main.async {
                    if !self.logFileExists {
                        self.logFileExists = true
                    }
                }
            }
        } else {
            systemLogger.error("Failed to append to orbit.log (errno \(writeResult.err, privacy: .public))")
        }
    }
}
