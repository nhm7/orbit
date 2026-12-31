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
        return env
    }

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
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription))
                        return
                    }

                    let pid = process.processIdentifier
                    let alreadyCancelled = state.withLock { s -> Bool in
                        s.pid = pid
                        return s.cancelled
                    }
                    if alreadyCancelled {
                        terminateProcess(state: state)
                    }

                    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                    timer.schedule(deadline: .now() + timeout)
                    timer.setEventHandler {
                        let shouldTerminate = state.withLock { s -> Bool in
                            if s.timedOut || s.exited { return false }
                            s.timedOut = true
                            return true
                        }
                        if shouldTerminate {
                            terminateProcess(state: state)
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
                    let finalState = state.withLock { s -> RunState in
                        s.exited = true
                        return s
                    }
                    timer.cancel()

                    let stdout = String(decoding: outBox.withLock { $0 }, as: UTF8.self)
                    let stderr: String
                    if finalState.timedOut {
                        stderr = "Command timed out after \(Int(timeout))s"
                    } else if finalState.cancelled {
                        stderr = "Command cancelled"
                    } else {
                        stderr = String(decoding: errBox.withLock { $0 }, as: UTF8.self)
                    }

                    continuation.resume(returning: CommandResult(
                        exitCode: (finalState.timedOut || finalState.cancelled) ? -1 : process.terminationStatus,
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

    static func isProcessRunning(named processName: String) async -> Bool {
        let res = await run("/usr/bin/pgrep", arguments: ["-q", "-x", processName], timeout: 5)
        return res.succeeded
    }
}
