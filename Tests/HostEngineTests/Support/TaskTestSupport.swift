import Foundation
import HostKit
import XCTest
@testable import HostEngine

/// An executor from a closure.
struct ClosureExecutor: TaskExecutor {
    let body: @Sendable (TaskContext) async throws -> TaskOutcome
    init(_ body: @escaping @Sendable (TaskContext) async throws -> TaskOutcome) { self.body = body }
    func run(_ context: TaskContext) async throws -> TaskOutcome { try await body(context) }
}

/// A switch tests flip to let blocked executors finish.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false

    func open() {
        lock.lock(); defer { lock.unlock() }
        isOpen = true
    }

    var opened: Bool {
        lock.lock(); defer { lock.unlock() }
        return isOpen
    }

    /// Wait until opened, or throw the task's cancellation reason.
    func pass(_ context: TaskContext) async throws {
        while !opened {
            try context.checkCancelled()
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }
}

/// Counts executors running at once.
final class Concurrency: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var peak = 0

    var running: Int {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    func enter() {
        lock.lock(); defer { lock.unlock() }
        current += 1
        peak = max(peak, current)
    }

    func leave() {
        lock.lock(); defer { lock.unlock() }
        current -= 1
    }
}

/// A task environment rooted in a temporary directory, with a fake app table for policy.
func testEnvironment(_ dir: TemporaryDirectory, configure: (inout HostConfig) -> Void = { _ in }) throws -> TaskEnvironment {
    var config = HostConfig()
    configure(&config)
    let apps: [Int32: PolicyTarget] = [
        10: PolicyTarget(bundleID: "com.apple.mail", pid: 10, name: "Mail"),
        11: PolicyTarget(bundleID: "com.apple.Terminal", pid: 11, name: "Terminal"),
    ]
    return TaskEnvironment(
        config: config,
        policy: PolicyEngine(config: config) { apps[$0] },
        ledgerRoot: dir.path("ledgers"),
        storeRoot: dir.path("tasks"),
        audit: try AuditLog(directory: dir.path("audit")),
        traces: TraceRecorder(root: dir.path("traces"), enabled: false),
        approvals: ApprovalCenter(),
        undo: UndoRegistry(),
        checks: CheckRegistry(),
        resolver: StepResolver(secretStore: FakeSecrets(items: ["mail/me": "hunter2"]))
    )
}

/// An action log entry for tests.
func action(_ context: TaskContext, _ op: String, _ args: JSONValue = [:], status: String = "done") throws -> ActionLogEntry {
    ActionLogEntry(index: try context.beginAction(), stepID: "s\(context.actions.count)", op: op, args: args,
                   channel: ChannelUse(.accessibility, "ax.press"), status: status, startedAtMs: HostClock.epochMs(), elapsedMs: 1)
}
