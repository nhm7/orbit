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
        return env
    }

    static func resolveExecutable(_ name: String) -> String? {
        if name.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: name) {
            return name
        }
        let pathValue = standardEnvironment["PATH"] ?? ""
        for dir in pathValue.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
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

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: resolvedPath)
                process.arguments = arguments
                process.environment = environment ?? standardEnvironment
                process.qualityOfService = .utility

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                    return
                }

                let state = OSAllocatedUnfairLock(initialState: (timedOut: false, exited: false))
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + timeout)
                timer.setEventHandler {
                    let shouldTerminate = state.withLock { s -> Bool in
                        if s.timedOut || s.exited { return false }
                        s.timedOut = true
                        return true
                    }
                    guard shouldTerminate, process.isRunning else { return }
                    let pid = process.processIdentifier
                    process.terminate()
                    // Escalate to SIGKILL only if the exact child has not exited yet.
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                        let stillRunning = state.withLock { !$0.exited }
                        if stillRunning && process.isRunning && pid > 0 {
                            kill(pid, SIGKILL)
                        }
                    }
                }
                timer.resume()

                // Drain stdout & stderr concurrently so neither >64KB buffer can deadlock.
                let group = DispatchGroup()
                let outBox = OSAllocatedUnfairLock(initialState: Data())
                let errBox = OSAllocatedUnfairLock(initialState: Data())

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    outBox.withLock { $0 = data }
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    errBox.withLock { $0 = data }
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()
                state.withLock { $0.exited = true }
                timer.cancel()

                let timedOut = state.withLock { $0.timedOut }
                let stdout = String(data: outBox.withLock { $0 }, encoding: .utf8) ?? ""
                let stderr = timedOut
                    ? "Command timed out after \(Int(timeout))s"
                    : (String(data: errBox.withLock { $0 }, encoding: .utf8) ?? "")

                continuation.resume(returning: CommandResult(
                    exitCode: timedOut ? -1 : process.terminationStatus,
                    stdout: stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                    stderr: stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
        }
    }

    static func isProcessRunning(named processName: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-q", "-x", processName]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
