import Darwin
import Foundation
import HostKit

/// Processes this host started that outlive the call that started them (background commands, pty sessions).
/// The registry reaps them, and it is the only way a `.terminateProcess` undo acts: a pid it does not know,
/// or one that has already exited and may since belong to someone else, is never signalled.
public final class HostProcesses: @unchecked Sendable {
    public static let shared = HostProcesses()

    private struct Entry {
        var exited = false
        var waitStatus: Int32 = 0
        var waiters: [ResumeOnce<Bool>] = []
    }

    private let lock = NSLock()
    private var entries: [pid_t: Entry] = [:]

    /// Start tracking a child this process spawned. A thread waits for it to exit and reaps it; the reap
    /// happens under the lock, so `terminate` never signals a group id that has been freed.
    func register(_ pid: pid_t) {
        lock.withLock { entries[pid] = Entry() }
        let thread = Thread { [self] in
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
            let waiters: [ResumeOnce<Bool>] = lock.withLock {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                entries[pid]?.exited = true
                entries[pid]?.waitStatus = status
                defer { entries[pid]?.waiters = [] }
                return entries[pid]?.waiters ?? []
            }
            waiters.forEach { $0.resume(true) }
        }
        thread.name = "MacData.reaper \(pid)"
        thread.start()
    }

    /// Whether a process the host started is still running; nil when the host did not start it.
    public func isRunning(_ pid: Int32) -> Bool? {
        lock.withLock { entries[pid].map { !$0.exited } }
    }

    /// The exit code and signal of a process the host started, once it has exited.
    public func exitStatus(_ pid: Int32) -> (code: Int32?, signal: Int32?)? {
        lock.withLock {
            guard let entry = entries[pid], entry.exited else { return nil }
            return Spawner.decode(entry.waitStatus)
        }
    }

    /// Waits until the process exits; false on timeout.
    public func waitForExit(_ pid: Int32, timeout: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let alreadyDone: Bool = lock.withLock {
                guard let entry = entries[pid], !entry.exited else { return true }
                entries[pid]?.waiters.append(once)
                return false
            }
            if alreadyDone { once.resume(true); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds) { once.resume(false) }
        }
    }

    /// Ends a process the host started and its group: `signal` (SIGTERM; SIGHUP for a pty) to the group,
    /// then SIGKILL to whatever is left after `grace`. Pids the host did not start are `not_found`.
    public func terminate(_ pid: Int32, signal: Int32 = SIGTERM, grace: Duration = .seconds(3)) async throws -> TerminationResult {
        let wasRunning: Bool = try lock.withLock {
            guard let entry = entries[pid] else {
                throw HostError(.notFound, "Process \(pid) was not started by this host", details: ["pid": .number(Double(pid))])
            }
            if !entry.exited { ProcessGroup.signal(pid, signal) }
            return !entry.exited
        }
        var forced = false
        let exitedInTime = wasRunning ? await waitForExit(pid, timeout: grace) : true
        if wasRunning, !exitedInTime || !ProcessGroup.liveMembers(pid).isEmpty {
            forced = true
            lock.withLock {
                if entries[pid]?.exited == false {
                    ProcessGroup.signal(pid, SIGKILL)
                } else {
                    // The leader is reaped; the group id stays reserved only while members remain.
                    ProcessGroup.liveMembers(pid).forEach { _ = kill($0, SIGKILL) }
                }
            }
            _ = await waitForExit(pid, timeout: .seconds(2))
        }
        let status = exitStatus(pid)
        return TerminationResult(pid: pid, wasRunning: wasRunning, forced: forced, exitCode: status?.code, signal: status?.signal)
    }
}
