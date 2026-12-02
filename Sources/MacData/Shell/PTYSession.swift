import Darwin
import Foundation
import HostKit

/// A program running under a pseudo-terminal, for tools that need a TTY (REPLs, prompts, curses programs).
/// The child leads its own session with the terminal as its controlling terminal, so closing the session
/// hangs up everything it started. Output is buffered as it arrives (up to 4 MiB, oldest dropped).
public final class PTYSession: @unchecked Sendable {
    public let pid: Int32
    /// The executable's name.
    public let label: String
    /// The terminal device, such as /dev/ttys004.
    public var terminalPath: String { channel.terminalPath }

    private let channel: PTYChannel
    private let lock = NSLock()
    private var closed = false

    /// Starts `command` under a new terminal of the given size. Records `.processSpawned` with a
    /// `.terminateProcess` undo, cleaned up by default.
    public init(
        _ command: ShellCommand, cwd: String? = nil, env: [String: String] = [:], inherit: [String] = [], columns: Int = 120,
        rows: Int = 40, shell: Shell = Shell(), ledger: LedgerRecorder? = nil
    ) throws {
        guard columns > 0, rows > 0 else { throw HostError.invalidArguments("columns and rows must be positive") }
        let prepared = try shell.prepare(command, cwd: cwd, env: env, inherit: inherit, extra: ["TERM": "xterm-256color"])
        let channel = try PTYChannel()
        let holder = try channel.openTerminal()
        defer { Darwin.close(holder) }
        try channel.resize(columns: columns, rows: rows, using: holder)
        // The terminal is opened in the child after it starts a new session, which makes it the
        // controlling terminal; standard output and error are copies of it.
        let pid = try Spawner.spawn(.init(
            executable: prepared.executable, argv: prepared.argv, environment: prepared.environment, cwd: prepared.cwd,
            descriptors: [.open(channel.terminalPath, flags: O_RDWR, to: 0), .dup(0, to: 1), .dup(0, to: 2)],
            newSession: true
        ))
        HostProcesses.shared.register(pid)
        channel.startReading()
        self.pid = pid
        self.label = prepared.label
        self.channel = channel
        ledger?.record(LedgerEntry(
            kind: .processSpawned,
            subject: ["pid": .number(Double(pid)), "label": .string(prepared.label), "pty": true],
            undo: .terminateProcess(pid: pid), cleanupByDefault: true
        ))
        dataLog.info("started pty \(prepared.label, privacy: .public) pid \(pid)")
    }

    deinit {
        guard !lock.withLock({ closed }) else { return }
        let pid = self.pid
        Task.detached { _ = try? await HostProcesses.shared.terminate(pid, signal: SIGHUP, grace: .seconds(2)) }
    }

    /// Whether the program is still running.
    public var isRunning: Bool { HostProcesses.shared.isRunning(pid) ?? false }

    /// Bytes dropped because output was not read and the buffer filled.
    public var droppedBytes: Int { channel.droppedBytes }

    /// Sends bytes to the program, as if typed. Fails with `timeout` if it stops reading its input.
    public func write(_ data: Data, timeout: Duration = .seconds(5)) async throws {
        try await channel.write(data, timeout: timeout)
    }

    /// Sends text to the program, as if typed; include "\n" (or "\r") to press Return.
    public func write(_ text: String, timeout: Duration = .seconds(5)) async throws {
        try await channel.write(Data(text.utf8), timeout: timeout)
    }

    /// Takes the output buffered so far, waiting up to `timeout` for some to arrive when there is none.
    public func read(timeout: Duration = .seconds(1), maxBytes: Int = 65536) async -> Data {
        if channel.peek().isEmpty && !channel.reachedEOF { await channel.waitForOutput(timeout: timeout) }
        return channel.take(max: maxBytes)
    }

    /// Takes output up to and including the first `pattern`. Throws `timeout` (or `app_not_running` if the
    /// program exits first) with the unmatched tail in the details.
    public func read(until pattern: String, timeout: Duration = .seconds(10)) async throws -> String {
        let needle = Data(pattern.utf8)
        let deadline = ContinuousClock.now + timeout
        while true {
            if let taken = channel.take(through: needle) { return String(decoding: taken, as: UTF8.self) }
            let tail = String(decoding: channel.peek().suffix(2000), as: UTF8.self)
            if channel.reachedEOF {
                throw HostError(.appNotRunning, "The program exited before printing \(pattern)", details: ["output": .string(tail)])
            }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else {
                throw HostError(.timeout, "Timed out waiting for \(pattern)", details: ["output": .string(tail)])
            }
            await channel.waitForOutput(timeout: remaining)
        }
    }

    /// Changes the terminal size; the program gets SIGWINCH.
    public func resize(columns: Int, rows: Int) throws {
        guard columns > 0, rows > 0 else { throw HostError.invalidArguments("columns and rows must be positive") }
        try channel.resize(columns: columns, rows: rows)
    }

    /// Hangs up the program and its session (SIGHUP, then SIGKILL after `grace`) and releases the terminal.
    @discardableResult
    public func close(grace: Duration = .seconds(2)) async -> TerminationResult {
        lock.withLock { closed = true }
        let result = (try? await HostProcesses.shared.terminate(pid, signal: SIGHUP, grace: grace))
            ?? TerminationResult(pid: pid, wasRunning: false, forced: false)
        if !channel.reachedEOF {
            // Something outside the session still holds the terminal open.
            await channel.waitForOutput(timeout: .milliseconds(500))
            if !channel.reachedEOF { channel.revokeTerminal() }
        }
        return result
    }
}
