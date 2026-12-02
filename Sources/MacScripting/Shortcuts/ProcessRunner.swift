import Foundation
import HostKit

/// Runs a command-line tool with a timeout, collecting its output. Arguments go to the tool as an
/// argument vector, never through a shell.
enum ProcessRunner {
    struct Output: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: Data
        var timedOut: Bool
        var cancelled: Bool
        var text: String { String(decoding: stdout, as: UTF8.self) }
        var errorText: String { String(decoding: stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// How long a tool gets to exit after SIGTERM before SIGKILL.
    static let killGrace: TimeInterval = 2

    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let state = RunState()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                let group = DispatchGroup()
                let out = Collected(), err = Collected()
                // Read both pipes to the end on their own threads, so a full pipe never blocks the tool.
                group.enter()
                DispatchQueue.global().async { out.set(stdout.fileHandleForReading.readDataToEndOfFile()); group.leave() }
                group.enter()
                DispatchQueue.global().async { err.set(stderr.fileHandleForReading.readDataToEndOfFile()); group.leave() }
                group.enter()
                process.terminationHandler = { _ in group.leave() }
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: HostError(.internalError, "Could not start \(executable.lastPathComponent): \(error.localizedDescription)"))
                    return
                }
                state.started(process)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { state.stop(.timedOut) }
                group.notify(queue: .global()) {
                    let reason = state.finish()
                    continuation.resume(returning: Output(status: process.terminationStatus, stdout: out.data, stderr: err.data,
                                                          timedOut: reason == .timedOut, cancelled: reason == .cancelled))
                }
            }
        } onCancel: {
            state.stop(.cancelled)
        }
    }

    final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Data()
        var data: Data { lock.withLock { value } }
        func set(_ data: Data) { lock.withLock { value = data } }
    }

    /// The process and why it was stopped, shared by the timeout, cancellation and completion.
    final class RunState: @unchecked Sendable {
        enum Reason { case timedOut, cancelled }
        private let lock = NSLock()
        private var process: Process?
        private var reason: Reason?
        private var pendingStop: Reason?
        private var done = false

        func started(_ process: Process) {
            let pending: Reason? = lock.withLock {
                self.process = process
                return pendingStop
            }
            if let pending { stop(pending) }
        }

        func stop(_ why: Reason) {
            let target: Process? = lock.withLock {
                guard !done, reason == nil else { return nil }
                guard let process else { pendingStop = why; return nil }
                reason = why
                return process
            }
            guard let target, target.isRunning else { return }
            target.terminate()
            let pid = target.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + ProcessRunner.killGrace) {
                if target.isRunning { kill(pid, SIGKILL) }
            }
        }

        func finish() -> Reason? {
            lock.withLock {
                done = true
                return reason
            }
        }
    }
}
