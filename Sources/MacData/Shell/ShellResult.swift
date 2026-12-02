import Foundation

/// How a command ended and what it printed.
public struct ShellResult: Codable, Hashable, Sendable {
    public var pid: Int32
    /// The exit status, nil when a signal ended the process.
    public var exitCode: Int32?
    /// The signal that ended the process, if one did.
    public var signal: Int32?
    public var stdout: String
    public var stderr: String
    public var stdoutTruncated: Bool
    public var stderrTruncated: Bool
    /// Bytes each stream produced in all, including what the output limit cut.
    public var stdoutBytes: Int
    public var stderrBytes: Int
    /// The timeout ended the command (its whole process group).
    public var timedOut: Bool
    /// Processes the command left running in its group, which the host ended when it exited.
    public var stragglersTerminated: Int
    public var elapsedMs: Double

    /// Exited with status 0 within the timeout.
    public var succeeded: Bool { exitCode == 0 && !timedOut }

    enum CodingKeys: String, CodingKey {
        case pid, signal, stdout, stderr
        case exitCode = "exit_code", stdoutTruncated = "stdout_truncated", stderrTruncated = "stderr_truncated"
        case stdoutBytes = "stdout_bytes", stderrBytes = "stderr_bytes", timedOut = "timed_out"
        case stragglersTerminated = "stragglers_terminated", elapsedMs = "elapsed_ms"
    }

    init(pid: Int32, outcome: ProcessSupervisor.Outcome, elapsedMs: Double) {
        let ended = Spawner.decode(outcome.waitStatus)
        self.pid = pid
        exitCode = ended.code
        signal = ended.signal
        stdout = String(decoding: outcome.stdout.data, as: UTF8.self)
        stderr = String(decoding: outcome.stderr.data, as: UTF8.self)
        stdoutTruncated = outcome.stdout.truncated
        stderrTruncated = outcome.stderr.truncated
        stdoutBytes = outcome.stdout.totalBytes
        stderrBytes = outcome.stderr.totalBytes
        timedOut = outcome.timedOut
        stragglersTerminated = outcome.stragglers
        self.elapsedMs = elapsedMs
    }
}

/// A process the host started that outlives the call: a background command or a pty session.
public struct BackgroundProcess: Codable, Hashable, Sendable {
    public var pid: Int32
    /// The executable's name; arguments are left out because they may hold secrets.
    public var label: String
    public var logFile: String?
    public var startedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case pid, label
        case logFile = "log_file", startedAtMs = "started_at_ms"
    }
}

/// What happened when the host ended a process it started.
public struct TerminationResult: Codable, Hashable, Sendable {
    public var pid: Int32
    /// It was still running when asked to stop.
    public var wasRunning: Bool
    /// SIGKILL was needed.
    public var forced: Bool
    public var exitCode: Int32?
    public var signal: Int32?

    enum CodingKeys: String, CodingKey {
        case pid, forced, signal
        case wasRunning = "was_running", exitCode = "exit_code"
    }
}
