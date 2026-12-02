import Darwin
import Foundation

/// Waits for any process to exit (an app, not just the host's children) with a kernel event, not polling.
enum ProcessExit {
    /// True when the process exited within the timeout (or was already gone).
    static func wait(pid: pid_t, timeout: Duration) async -> Bool {
        let queue = DispatchQueue(label: "MacData.exit.\(pid)")
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler { once.resume(true); source.cancel() }
            source.resume()
            // Registered after a fast exit, the source never fires; check once it is armed.
            if !isRunning(pid) { once.resume(true); source.cancel(); return }
            queue.asyncAfter(deadline: .now() + timeout.seconds) { once.resume(false); source.cancel() }
        }
    }

    /// Whether the process exists and is not a zombie.
    static func isRunning(_ pid: pid_t) -> Bool { ProcessGroup.isLive(pid) }
}
