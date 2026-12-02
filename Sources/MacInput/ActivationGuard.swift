import AppKit
import Foundation
import HostKit
import MacSystem

/// The target app took the front after the host's input, and whether the user's app got it back.
public struct ActivationReport: Codable, Hashable, Sendable {
    public var targetPID: Int32
    public var userPID: Int32
    public var userWindowID: UInt32?
    /// Milliseconds from the end of the input to the moment the guard saw the target in front.
    public var afterMs: Double
    public var restored: Bool

    public var json: JSONValue {
        var data: [String: JSONValue] = [
            "target_pid": .number(Double(targetPID)), "user_pid": .number(Double(userPID)),
            "after_ms": .number(afterMs), "restored": .bool(restored),
        ]
        if let userWindowID { data["user_window_id"] = .number(Double(userWindowID)) }
        return .object(data)
    }
}

/// Some apps activate themselves when their controls are used, even from the background. For arc-cua's
/// 1.5 s after an input, the guard hands the front back to the user's app and key window when the target
/// took it. After that, switching to the app is the user's choice and is left alone.
public final class ActivationGuard: @unchecked Sendable {
    /// How long after an input the app counts as having activated itself because of it (arc-cua).
    public static let windowMs: Double = 1500

    /// What the guard reads and does, injectable for tests.
    public struct Environment: Sendable {
        public var now: @Sendable () -> Double
        public var frontPID: @Sendable () -> pid_t?
        public var keyWindow: @Sendable (pid_t) -> UInt32?
        /// Brings the user's app back to the front with that key window; true when it is front again.
        public var restore: @Sendable (pid_t, UInt32?) -> Bool
        /// Security UI in front (the lock screen) is never treated as the user's app to give the front back to.
        public var isProtected: @Sendable (pid_t) -> Bool

        public init(now: @escaping @Sendable () -> Double, frontPID: @escaping @Sendable () -> pid_t?,
                    keyWindow: @escaping @Sendable (pid_t) -> UInt32?, restore: @escaping @Sendable (pid_t, UInt32?) -> Bool,
                    isProtected: @escaping @Sendable (pid_t) -> Bool = { _ in false }) {
            self.now = now; self.frontPID = frontPID; self.keyWindow = keyWindow; self.restore = restore
            self.isProtected = isProtected
        }

        /// The window server's front process, accessibility's focused window, and FrontApp to restore.
        public static let live = Environment(
            now: { HostClock.nowMs() },
            frontPID: { SkyLight.frontPID() ?? NSWorkspace.shared.frontmostApplication?.processIdentifier },
            keyWindow: { LiveWindowDirectory().userKeyWindow(of: $0) },
            restore: { FrontApp.bringBack($0, window: $1) },
            isProtected: { ProtectedProcesses.contains($0) }
        )
    }

    struct Scope {
        var userPID: pid_t?
        var userWindow: UInt32?
        var lastInputMs: Double
    }

    let environment: Environment
    let ledger: LedgerRecorder?
    /// Poll interval while watching after an input; nil leaves checks to `check` callers (arc-cua's way).
    let watchIntervalMs: Double?
    private let lock = NSLock()
    private var scopes: [pid_t: Scope] = [:]
    private var reports: [ActivationReport] = []
    private var watching: Set<pid_t> = []
    private let queue = DispatchQueue(label: "com.thirdhand.host.input.activation")
    private let logger = HostLog.logger("input")

    public init(environment: Environment = .live, ledger: LedgerRecorder? = nil, watchIntervalMs: Double? = 50) {
        self.environment = environment
        self.ledger = ledger
        self.watchIntervalMs = watchIntervalMs
    }

    /// Before an input to `pid`: remembers the user's front app and key window, when that is another app.
    public func begin(_ pid: pid_t) {
        let front = environment.frontPID().flatMap { environment.isProtected($0) ? nil : $0 }
        let userWindow = front.flatMap { $0 != pid ? environment.keyWindow($0) : nil }
        let now = environment.now()
        lock.withLock {
            var scope = scopes[pid] ?? Scope(lastInputMs: now)
            if let front, front != pid {
                scope.userPID = front
                scope.userWindow = userWindow
            } else {
                // The user is in the target app themselves, or the screen is locked: no app to keep in front.
                scope.userPID = nil
                scope.userWindow = nil
            }
            scope.lastInputMs = now
            scopes[pid] = scope
        }
    }

    /// After an input to `pid`: checks now, then keeps watching for the rest of the window when configured.
    @discardableResult
    public func end(_ pid: pid_t) -> ActivationReport? {
        let now = environment.now()
        lock.withLock { scopes[pid]?.lastInputMs = now }
        if let report = check(pid) { return report }
        watch(pid)
        return nil
    }

    /// Hands the front back if `pid` took it within the window after its last input. Callers that observe or
    /// settle the app call this too, as arc-cua's `keep_behind` is called.
    @discardableResult
    public func check(_ pid: pid_t) -> ActivationReport? {
        let now = environment.now()
        guard let scope = lock.withLock({ scopes[pid] }), let user = scope.userPID,
              now - scope.lastInputMs <= ActivationGuard.windowMs, environment.frontPID() == pid else { return nil }
        let restored = environment.restore(user, scope.userWindow)
        let report = ActivationReport(targetPID: pid, userPID: user, userWindowID: scope.userWindow,
                                      afterMs: ((now - scope.lastInputMs) * 10).rounded() / 10, restored: restored)
        lock.withLock { reports.append(report) }
        if restored {
            logger.info("Process \(pid) took the front after input; handed it back to process \(user)")
        } else {
            logger.error("Process \(pid) took the front after input and process \(user) could not get it back")
            ledger?.record(LedgerEntry(kind: .focusChanged, subject: ["pid": .number(Double(pid)), "user_pid": .number(Double(user))],
                                       undo: .restoreFocus(pid: user, windowID: scope.userWindow), cleanupByDefault: true))
        }
        return report
    }

    /// Reports since the last call, oldest first, for the engine to attach to its results.
    public func drainReports() -> [ActivationReport] {
        lock.withLock {
            defer { reports.removeAll() }
            return reports
        }
    }

    private func watch(_ pid: pid_t) {
        guard let interval = watchIntervalMs, lock.withLock({ watching.insert(pid).inserted }) else { return }
        func tick() {
            let expired = lock.withLock { scopes[pid].map { environment.now() - $0.lastInputMs > ActivationGuard.windowMs } ?? true }
            if expired || check(pid) != nil {
                lock.withLock { _ = watching.remove(pid) }
                return
            }
            queue.asyncAfter(deadline: .now() + interval / 1000, execute: tick)
        }
        queue.asyncAfter(deadline: .now() + interval / 1000, execute: tick)
    }
}

/// Bringing an app back to the front, for the activation guard and foreground input.
public enum FrontApp {
    /// Activates `pid` and makes `window` its key window when known; true when the window server reports it in
    /// front. Activation is asked of AppKit first, then of the window server.
    public static func bringBack(_ pid: pid_t, window: UInt32?, timeoutMs: Double = 300) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        _ = app.activate(options: [])
        var front = waitUntilFront(pid, timeoutMs: timeoutMs)
        if !front, let psn = try? SkyLight.process(for: pid), (try? SkyLight.setFrontProcess(psn, window: window)) == true {
            front = waitUntilFront(pid, timeoutMs: timeoutMs)
        }
        if front, let window, let psn = try? SkyLight.process(owning: window, pid: pid) {
            _ = try? SkyLight.send(SkyLight.focusRecord(window: window, focused: true), to: psn)
        }
        return front
    }

    /// Whether `pid` is in front within the timeout. The window server posts nothing a thread without a run loop
    /// can wait on, so this polls, every 10 ms, for at most `timeoutMs`.
    public static func waitUntilFront(_ pid: pid_t, timeoutMs: Double) -> Bool {
        let deadline = HostClock.nowMs() + timeoutMs
        while true {
            if SkyLight.frontPID() == pid { return true }
            if HostClock.nowMs() >= deadline { return false }
            usleep(10_000)
        }
    }
}
