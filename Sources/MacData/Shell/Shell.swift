import Darwin
import Foundation
import HostKit

/// Runs commands for the data tier. Argument vectors run directly (a login shell only when asked), each command
/// leads its own process group with a scrubbed environment, output is bounded, and a timeout or cancellation
/// ends the whole group, not just the first process.
public struct Shell: Sendable {
    public var protectedPaths: ProtectedPaths
    /// Time between SIGTERM and SIGKILL when a command has to be ended.
    public var killGrace: Duration

    public init(protectedPaths: ProtectedPaths = .standard, killGrace: Duration = .seconds(2)) {
        self.protectedPaths = protectedPaths
        self.killGrace = killGrace
    }

    struct Prepared {
        var executable: String
        var argv: [String]
        var environment: [String: String]
        var cwd: String?
        var label: String
    }

    /// Runs a command to completion. On timeout the group is ended and the result has `timedOut` with the output
    /// so far; on cancellation the group is ended and `cancelled` is thrown.
    public func run(
        _ command: ShellCommand, cwd: String? = nil, env: [String: String] = [:], inherit: [String] = [], stdin: Data? = nil,
        timeout: Duration = .seconds(60), outputLimit: Int = 1 << 20
    ) async throws -> ShellResult {
        guard timeout > .zero else { throw HostError.invalidArguments("timeout must be positive") }
        guard outputLimit >= 0 else { throw HostError.invalidArguments("output limit must not be negative") }
        let prepared = try prepare(command, cwd: cwd, env: env, inherit: inherit)
        guard !Task.isCancelled else { throw HostError(.cancelled, "Cancelled before \(prepared.label) started") }

        let (outRead, outWrite) = try FD.pipe()
        let (errRead, errWrite) = try FD.pipe()
        var input: (read: Int32, write: Int32)?
        if stdin != nil { input = try FD.pipe() }
        var descriptors: [Spawner.Descriptor] = [.dup(outWrite, to: 1), .dup(errWrite, to: 2)]
        descriptors.append(input.map { .dup($0.read, to: 0) } ?? .open("/dev/null", flags: O_RDONLY, to: 0))

        let started = HostClock.nowMs()
        let pid: pid_t
        do {
            pid = try Spawner.spawn(.init(executable: prepared.executable, argv: prepared.argv, environment: prepared.environment,
                                          cwd: prepared.cwd, descriptors: descriptors))
        } catch {
            [outRead, outWrite, errRead, errWrite, input?.read, input?.write].compactMap { $0 }.forEach { close($0) }
            throw error
        }
        [outWrite, errWrite, input?.read].compactMap { $0 }.forEach { close($0) }

        let options = ProcessSupervisor.Options(timeout: timeout.seconds, outputLimit: outputLimit, killGrace: killGrace.seconds)
        let supervisor = ProcessSupervisor(pid: pid, stdout: outRead, stderr: errRead, stdin: input?.write, input: stdin ?? Data(), options: options)
        let outcome = await withTaskCancellationHandler {
            await onDedicatedThread("MacData.shell \(pid)") { supervisor.run() }
        } onCancel: {
            supervisor.cancel()
        }
        let result = ShellResult(pid: pid, outcome: outcome, elapsedMs: HostClock.elapsedMs(since: started))
        dataLog.debug("shell \(prepared.label, privacy: .public) pid \(pid) exit \(result.exitCode ?? -1) signal \(result.signal ?? 0) timed out \(result.timedOut)")
        if outcome.cancelled {
            throw HostError(.cancelled, "\(prepared.label) was cancelled and its process group ended", details: ["pid": .number(Double(pid))])
        }
        return result
    }

    /// Runs an argument vector directly, without a shell.
    public func run(
        _ argv: [String], cwd: String? = nil, env: [String: String] = [:], stdin: Data? = nil, timeout: Duration = .seconds(60),
        outputLimit: Int = 1 << 20
    ) async throws -> ShellResult {
        try await run(.argv(argv), cwd: cwd, env: env, stdin: stdin, timeout: timeout, outputLimit: outputLimit)
    }

    /// Starts a long-lived command in its own process group, output appended to `logFile` (or discarded).
    /// Records `.processSpawned` with a `.terminateProcess` undo, cleaned up by default.
    public func spawnBackground(
        _ command: ShellCommand, cwd: String? = nil, env: [String: String] = [:], inherit: [String] = [], logFile: String? = nil,
        ledger: LedgerRecorder? = nil
    ) throws -> BackgroundProcess {
        let prepared = try prepare(command, cwd: cwd, env: env, inherit: inherit)
        let log = try logFile.map { try protectedPaths.check($0, .write) }
        let output: Spawner.Descriptor = log.map { .open($0, flags: O_WRONLY | O_CREAT | O_APPEND, to: 1) }
            ?? .open("/dev/null", flags: O_WRONLY, to: 1)
        let pid = try Spawner.spawn(.init(
            executable: prepared.executable, argv: prepared.argv, environment: prepared.environment, cwd: prepared.cwd,
            descriptors: [.open("/dev/null", flags: O_RDONLY, to: 0), output, .dup(1, to: 2)]
        ))
        HostProcesses.shared.register(pid)
        let process = BackgroundProcess(pid: pid, label: prepared.label, logFile: log, startedAtMs: HostClock.epochMs())
        var subject: [String: JSONValue] = ["pid": .number(Double(pid)), "label": .string(prepared.label)]
        if let log { subject["log_file"] = .string(log) }
        if let cwd = prepared.cwd { subject["cwd"] = .string(cwd) }
        ledger?.record(LedgerEntry(kind: .processSpawned, subject: subject, undo: .terminateProcess(pid: pid), cleanupByDefault: true))
        dataLog.info("started background \(prepared.label, privacy: .public) pid \(pid)")
        return process
    }

    /// Ends a background process or pty session this host started, with its process group.
    public static func terminate(pid: Int32, grace: Duration = .seconds(3)) async throws -> TerminationResult {
        try await HostProcesses.shared.terminate(pid, grace: grace)
    }

    func prepare(_ command: ShellCommand, cwd: String?, env: [String: String], inherit: [String], extra: [String: String] = [:]) throws -> Prepared {
        let argv = try command.validated()
        var environment = try ShellEnvironment.make(inherit: inherit, explicit: extra.merging(env) { _, explicit in explicit })
        var directory: String?
        if let cwd {
            let canonical = try protectedPaths.check(cwd, .read)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw HostError.invalidArguments("cwd is not a directory: \(cwd)")
            }
            directory = canonical
            environment["PWD"] = canonical
        }
        let executable = try ShellEnvironment.resolveExecutable(argv[0], path: environment["PATH"])
        return Prepared(executable: executable, argv: argv, environment: environment, cwd: directory, label: command.label)
    }
}
