import Foundation
import HostKit
import MacSystem

/// One `AXApp` per process, so every caller shares its queue, element ids and notification journal.
public final class AXAppRegistry: @unchecked Sendable {
    /// The host's registry.
    public static let shared = AXAppRegistry()

    /// Settings each `AXApp` it starts gets.
    public let messagingTimeout: Double
    /// The read path each app's observations use.
    public let readPreference: ReadPreference
    /// How much each observation may read.
    public let limits: ReadLimits
    private let lock = NSLock()
    private var apps: [pid_t: AXApp] = [:]

    /// A registry of its own, for tests or other settings; the host uses `shared`.
    public init(messagingTimeout: Double = 0.5, readPreference: ReadPreference = .automatic, limits: ReadLimits = ReadLimits()) {
        self.messagingTimeout = messagingTimeout
        self.readPreference = readPreference
        self.limits = limits
    }

    /// The app's `AXApp`, started on first use; one whose process has quit is started again (and fails with
    /// `target_unavailable`).
    public func app(_ pid: pid_t) throws -> AXApp {
        if let app = existing(pid) {
            if app.isRunning { return app }
            release(pid)
        }
        let started = try AXApp(pid: pid, messagingTimeout: messagingTimeout, readPreference: readPreference, limits: limits)
        let (kept, duplicate) = lock.withLock { () -> (AXApp, AXApp?) in
            // Another caller may have started one meanwhile; keep the first.
            if let first = apps[pid] { return (first, started) }
            apps[pid] = started
            return (started, nil)
        }
        duplicate?.release()
        return kept
    }

    /// The app's `AXApp` if one was started.
    public func existing(_ pid: pid_t) -> AXApp? { lock.withLock { apps[pid] } }

    /// Stop observing one app; false when it was not observed.
    @discardableResult
    public func release(_ pid: pid_t) -> Bool {
        guard let app = lock.withLock({ apps.removeValue(forKey: pid) }) else { return false }
        app.release()
        return true
    }

    /// Stop observing every app; the pids released.
    @discardableResult
    public func releaseAll() -> [pid_t] {
        let released = lock.withLock { () -> [pid_t: AXApp] in
            defer { apps.removeAll() }
            return apps
        }
        released.values.forEach { $0.release() }
        return released.keys.sorted()
    }

    /// The processes observed now.
    public var pids: [pid_t] { lock.withLock { apps.keys.sorted() } }
}
