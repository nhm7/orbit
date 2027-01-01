import Foundation
import Darwin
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
        let systemPaths = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let extraPaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin"
        ]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let userExisting = existing.filter { $0.hasPrefix("/") && !systemPaths.contains($0) }
        var merged: [String] = []
        for path in userExisting + extraPaths + systemPaths where !merged.contains(path) {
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
        if name.hasPrefix("/") {
            return isExecutableRegularFile(atPath: name) ? name : nil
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

    private static let activeRuns = OSAllocatedUnfairLock<[UUID: OSAllocatedUnfairLock<RunState>]>(initialState: [:])

    /// Signals every active child process group on app shutdown so grandchildren are not orphaned.
    static func terminateAllActive() {
        let states = activeRuns.withLock { Array($0.values) }
        for state in states {
            state.withLock { s in
                s.cancelled = true
                if s.pid > 0 && !s.exited {
                    Darwin.kill(-s.pid, SIGTERM)
                }
            }
        }
    }

    private static func terminateProcessGroup(state: OSAllocatedUnfairLock<RunState>) {
        let pid = state.withLock { s -> pid_t in
            guard s.pid > 0, !s.exited else { return 0 }
            Darwin.kill(-s.pid, SIGTERM)
            return s.pid
        }
        guard pid > 0 else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            state.withLock { s in
                if s.pid == pid && !s.exited {
                    Darwin.kill(-s.pid, SIGKILL)
                }
            }
        }
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func setCloseOnExec(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC)
        }
    }

    private static func drainFD(_ fd: Int32, stopFlag: OSAllocatedUnfairLock<Bool>) -> Data {
        defer { Darwin.close(fd) }
        setNonBlocking(fd)
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)

        while true {
            if stopFlag.withLock({ $0 }) { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, 150)
            if pr < 0 {
                if errno == EINTR { continue }
                break
            }
            if pr == 0 {
                continue
            }
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base, raw.count)
            }
            if n > 0 {
                if collected.count < maxOutputBytes {
                    let remaining = maxOutputBytes - collected.count
                    collected.append(contentsOf: buffer.prefix(min(n, remaining)))
                }
            } else if n == 0 {
                break
            } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                continue
            } else {
                break
            }
        }
        return collected
    }

    private static func waitForExit(pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while true {
            let res = Darwin.waitpid(pid, &status, 0)
            if res == pid { break }
            if res < 0 && errno == EINTR { continue }
            return -1
        }
        let signal = status & 0x7f
        if signal == 0 {
            return (status >> 8) & 0xff
        }
        if signal != 0x7f {
            return 128 + signal
        }
        return -1
    }

    /// Runs a command inside its own process group off the main actor using `posix_spawn`,
    /// draining stdout/stderr concurrently with bounded post-exit grace timeout so grandchildren
    /// cannot deadlock or outlive cancellation/timeout.
    static func run(
        _ executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        timeout: TimeInterval = 120
    ) async -> CommandResult {
        guard let resolvedPath = resolveExecutable(executable) else {
            return CommandResult(exitCode: 127, stdout: "", stderr: "Executable not found: \(executable)")
        }

        let safeTimeout = (timeout.isFinite && timeout > 0) ? timeout : 120
        let runID = UUID()
        let state = OSAllocatedUnfairLock(initialState: RunState())
        activeRuns.withLock { $0[runID] = state }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    defer {
                        activeRuns.withLock { $0.removeValue(forKey: runID) }
                    }

                    if state.withLock({ $0.cancelled }) {
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Command cancelled"))
                        return
                    }

                    var outFDs: [Int32] = [-1, -1]
                    var errFDs: [Int32] = [-1, -1]
                    guard Darwin.pipe(&outFDs) == 0 else {
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Could not create stdout pipe (errno \(errno))"))
                        return
                    }
                    guard Darwin.pipe(&errFDs) == 0 else {
                        let pipeErrno = errno
                        Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Could not create stderr pipe (errno \(pipeErrno))"))
                        return
                    }
                    setCloseOnExec(outFDs[0]); setCloseOnExec(outFDs[1])
                    setCloseOnExec(errFDs[0]); setCloseOnExec(errFDs[1])

                    var fileActions: posix_spawn_file_actions_t?
                    guard posix_spawn_file_actions_init(&fileActions) == 0 else {
                        Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                        Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Could not initialize spawn file actions"))
                        return
                    }
                    defer { posix_spawn_file_actions_destroy(&fileActions) }

                    var faStatus = posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
                    if faStatus == 0 { faStatus = posix_spawn_file_actions_adddup2(&fileActions, outFDs[1], STDOUT_FILENO) }
                    if faStatus == 0 { faStatus = posix_spawn_file_actions_adddup2(&fileActions, errFDs[1], STDERR_FILENO) }
                    for fd in [outFDs[0], errFDs[0], outFDs[1], errFDs[1]] where fd > STDERR_FILENO && faStatus == 0 {
                        faStatus = posix_spawn_file_actions_addclose(&fileActions, fd)
                    }
                    guard faStatus == 0 else {
                        Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                        Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Could not configure spawn file actions (\(String(cString: strerror(faStatus))))"))
                        return
                    }

                    var attrs: posix_spawnattr_t?
                    guard posix_spawnattr_init(&attrs) == 0 else {
                        Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                        Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Could not initialize spawn attributes"))
                        return
                    }
                    defer { posix_spawnattr_destroy(&attrs) }

                    var attrStatus = posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
                    if attrStatus == 0 { attrStatus = posix_spawnattr_setpgroup(&attrs, 0) }
                    if attrStatus == 0 { attrStatus = posix_spawnattr_set_qos_class_np(&attrs, QOS_CLASS_UTILITY) }
                    guard attrStatus == 0 else {
                        Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                        Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Could not configure spawn attributes (\(String(cString: strerror(attrStatus))))"))
                        return
                    }

                    let envMap = environment ?? standardEnvironment
                    let argStrings = [resolvedPath] + arguments
                    let envStrings = envMap.map { "\($0.key)=\($0.value)" }
                    var argv: [UnsafeMutablePointer<CChar>?] = []
                    argv.reserveCapacity(argStrings.count + 1)
                    var envp: [UnsafeMutablePointer<CChar>?] = []
                    envp.reserveCapacity(envStrings.count + 1)
                    defer {
                        for ptr in argv { free(ptr) }
                        for ptr in envp { free(ptr) }
                    }
                    for s in argStrings {
                        guard let dup = strdup(s) else {
                            Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                            Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
                            continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Out of memory building process arguments"))
                            return
                        }
                        argv.append(dup)
                    }
                    argv.append(nil)
                    for s in envStrings {
                        guard let dup = strdup(s) else {
                            Darwin.close(outFDs[0]); Darwin.close(outFDs[1])
                            Darwin.close(errFDs[0]); Darwin.close(errFDs[1])
                            continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: "Out of memory building process environment"))
                            return
                        }
                        envp.append(dup)
                    }
                    envp.append(nil)

                    var pid: pid_t = 0
                    let spawnStatus = posix_spawn(&pid, resolvedPath, &fileActions, &attrs, argv, envp)

                    // Always close write ends in parent immediately so EOF arrives when the child closes them.
                    Darwin.close(outFDs[1])
                    Darwin.close(errFDs[1])

                    guard spawnStatus == 0 else {
                        Darwin.close(outFDs[0])
                        Darwin.close(errFDs[0])
                        let msg = String(cString: strerror(spawnStatus))
                        continuation.resume(returning: CommandResult(exitCode: -1, stdout: "", stderr: msg))
                        return
                    }

                    let alreadyCancelled = state.withLock { s -> Bool in
                        s.pid = pid
                        return s.cancelled
                    }

                    let stopDrain = OSAllocatedUnfairLock(initialState: false)
                    let group = DispatchGroup()
                    let outBox = OSAllocatedUnfairLock(initialState: Data())
                    let errBox = OSAllocatedUnfairLock(initialState: Data())

                    let outReadFD = outFDs[0]
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = drainFD(outReadFD, stopFlag: stopDrain)
                        outBox.withLock { $0 = data }
                        group.leave()
                    }

                    let errReadFD = errFDs[0]
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = drainFD(errReadFD, stopFlag: stopDrain)
                        errBox.withLock { $0 = data }
                        group.leave()
                    }

                    var timer: DispatchSourceTimer?
                    if alreadyCancelled {
                        terminateProcessGroup(state: state)
                    } else {
                        let source = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                        source.schedule(deadline: .now() + safeTimeout)
                        source.setEventHandler {
                            let shouldTerminate = state.withLock { s -> Bool in
                                if s.timedOut || s.cancelled || s.exited { return false }
                                s.timedOut = true
                                return true
                            }
                            if shouldTerminate {
                                terminateProcessGroup(state: state)
                            }
                        }
                        source.resume()
                        timer = source
                    }

                    let rawExitCode = waitForExit(pid: pid)
                    let finalState = state.withLock { s -> RunState in
                        s.exited = true
                        return s
                    }
                    timer?.cancel()

                    // Give descendants that kept stdout/stderr open a short grace window, then stop draining cleanly.
                    if group.wait(timeout: .now() + 2.0) == .timedOut {
                        stopDrain.withLock { $0 = true }
                        group.wait()
                    }

                    let stdout = String(decoding: outBox.withLock { $0 }, as: UTF8.self)
                    let stderr: String
                    if finalState.cancelled {
                        stderr = "Command cancelled"
                    } else if finalState.timedOut {
                        stderr = "Command timed out after \(Int(safeTimeout))s"
                    } else {
                        stderr = String(decoding: errBox.withLock { $0 }, as: UTF8.self)
                    }

                    let exitCode = (finalState.timedOut || finalState.cancelled) ? -1 : rawExitCode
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
                terminateProcessGroup(state: state)
            }
        }
    }

    enum ProcessCheckResult: Sendable {
        case running
        case notRunning
        case unknown
    }

    /// Distinguishes "not running" (`pgrep` exit 1) from errors/timeouts/cancellation so cleaners fail closed.
    /// Scoped to the current user (`-u`) so another user's process does not block cleanup.
    static func checkProcessRunning(named processName: String) async -> ProcessCheckResult {
        let uid = String(getuid())
        let res = await run("/usr/bin/pgrep", arguments: ["-u", uid, "-q", "-x", "--", processName], timeout: 5)
        switch res.exitCode {
        case 0: return .running
        case 1: return .notRunning
        default: return .unknown
        }
    }

    /// Matches script-based or versioned-binary processes by full command line for the current user.
    static func checkProcessMatching(pattern: String) async -> ProcessCheckResult {
        let uid = String(getuid())
        let res = await run("/usr/bin/pgrep", arguments: ["-u", uid, "-q", "-f", "--", pattern], timeout: 5)
        switch res.exitCode {
        case 0: return .running
        case 1: return .notRunning
        default: return .unknown
        }
    }
}
