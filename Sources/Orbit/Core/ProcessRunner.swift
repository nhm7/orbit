import Foundation
import os

struct CommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool { exitCode == 0 }
}

enum ProcessRunner {
    /// Extended PATH so GUI apps launched from Finder/Login Items can locate Homebrew, npm, uv, etc.
    static var standardEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for path in extraPaths + existing where !merged.contains(path) {
            merged.append(path)
        }
        env["PATH"] = merged.joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["NONINTERACTIVE"] = "1"
        env["NO_COLOR"] = "1"
        return env
    }

    private static let maxOutputBytes = 16 * 1024 * 1024 // 16 MB cap per stream

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            && !isDir.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    static func resolveExecutable(_ name: String) -> String? {
        if name.hasPrefix("/") && isExecutableRegularFile(atPath: name) {
            return name
        }
        let pathValue = standardEnvironment["PATH"] ?? ""
        for dir in pathValue.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if isExecutableRegularFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private struct RunState: Sendable {
        var pid: pid_t = 0
        var timedOut = false
        var cancelled = false
        var exited = false
    }

    private static func terminateProcess(state: OSAllocatedUnfairLock<RunState>) {
        let pid = state.withLock { s -> pid_t in
            guard s.pid > 0, !s.exited else { return 0 }
            return s.pid
        }
        guard pid > 0 else { return }
        kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            let stillPID = state.withLock { s -> pid_t in
                guard s.pid == pid, !s.exited else { return 0 }
                return s.pid
            }
            if stillPID > 0 {
                kill(stillPID, SIGKILL)
            }
        }
    }

    private static func drainPipe(_ handle: FileHandle) -> Data {
        defer { try? handle.close() }
        var collected = Data()
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: 65_536)
            } catch {
                break
            }
            guard let chunk, !chunk.isEmpty else { break }
            if collected.count < maxOutputBytes {
                let remaining = maxOutputBytes - collected.count
                collected.append(chunk.prefix(remaining))
            }
        }
        return collected
    }

    /// Runs a command off the main actor, draining stdout and stderr concurrently to avoid pipe deadlocks.
    static func run(
        _ executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 120
    ) async -> CommandResult {
        guard let resolvedPath = resolveExecutable(executable) else {
            return CommandResult(exitCode: 127, stdout: "", stderr: "Executable not found: \(executable)")
        }

        let state = OSAllocatedUnfairLock(initialState: RunState())

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    if state.withLock({ $0.cancelled }) {
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Command cancelled"))
                        return
                    }

                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: resolvedPath)
                    process.arguments = arguments
                    process.environment = environment ?? standardEnvironment
                    process.qualityOfService = .utility
                    process.standardInput = FileHandle.nullDevice

                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = errPipe

                    do {
                        try process.run()
                    } catch {
                        try? outPipe.fileHandleForReading.close()
                        try? errPipe.fileHandleForReading.close()
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                        return
                    }

                    let pid = process.processIdentifier
                    let alreadyCancelled = state.withLock { s -> Bool in
                        s.pid = pid
                        return s.cancelled
                    }

                    var timer: DispatchSourceTimer?
                    if alreadyCancelled {
                        terminateProcess(state: state)
                    } else {
                        let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                        source.schedule(deadline: .now() + timeout)
                        source.setEventHandler {
                            let shouldTerminate = state.withLock { s -> Bool in
                                if s.timedOut || s.cancelled || s.exited { return false }
                                s.timedOut = true
                                return true
                            }
                            if shouldTerminate {
                                terminateProcess(state: state)
                            }
                        }
                        source.resume()
                        timer = source
                    }

                    // Drain stdout & stderr concurrently so neither >64KB buffer can deadlock.
                    let group = DispatchGroup()
                    let outBox = OSAllocatedUnfairLock(initialState: Data())
                    let errBox = OSAllocatedUnfairLock(initialState: Data())

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = drainPipe(outPipe.fileHandleForReading)
                        outBox.withLock { $0 = data }
                        group.leave()
                    }

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = drainPipe(errPipe.fileHandleForReading)
                        errBox.withLock { $0 = data }
                        group.leave()
                    }

                    group.wait()
                    process.waitUntilExit()
                    let finalState = state.withLock { s -> RunState in
                        s.exited = true
                        return s
                    }
                    timer?.cancel()

                    let stdout = String(decoding: outBox.withLock { $0 }, as: UTF8.self)
                    let stderr: String
                    if finalState.cancelled {
                        stderr = "Command cancelled"
                    } else if finalState.timedOut {
                        stderr = "Command timed out after \(Int(timeout))s"
                    } else {
                        stderr = String(decoding: errBox.withLock { $0 }, as: UTF8.self)
                    }

                    let exitCode: Int32
                    if finalState.timedOut || finalState.cancelled {
                        exitCode = -1
                    } else if process.terminationReason == .uncaughtSignal {
                        exitCode = 128 + process.terminationStatus
                    } else {
                        exitCode = process.terminationStatus
                    }

                    continuation.resume(returning: CommandResult(
                        exitCode: exitCode,
                        stdout: stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                        stderr: stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    ))
                }
            }
        } onCancel: {
            let shouldTerminate = state.withLock { s -> Bool in
                if s.cancelled || s.exited { return false }
                s.cancelled = true
                return true
            }
            if shouldTerminate {
                terminateProcess(state: state)
            }
        }
    }

    enum ProcessCheckResult: Sendable {
        case running
        case notRunning
        case unknown
    }

    /// Distinguishes "not running" (`pgrep` exit 1) from errors/timeouts/cancellation so cleaners fail closed.
    static func checkProcessRunning(named processName: String) async -> ProcessCheckResult {
        let res = await run("/usr/bin/pgrep", arguments: ["-q", "-x", processName], timeout: 5)
        switch res.exitCode {
        case 0: return .running
        case 1: return .notRunning
        default: return .unknown
        }
    }
}
