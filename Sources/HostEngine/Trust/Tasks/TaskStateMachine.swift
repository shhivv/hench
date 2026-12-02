import Foundation
import HostKit

/// One status a task entered, and when.
public struct StatusChange: Codable, Hashable, Sendable {
    public var status: TaskStatus
    public var atMs: Int64

    public init(_ status: TaskStatus, atMs: Int64 = HostClock.epochMs()) {
        self.status = status
        self.atMs = atMs
    }

    enum CodingKeys: String, CodingKey {
        case status
        case atMs = "at_ms"
    }
}

/// The legal moves between task statuses. Terminal statuses never change again.
public enum TaskStateMachine {
    /// The statuses each status may move to. Terminal statuses have none.
    public static let transitions: [TaskStatus: Set<TaskStatus>] = [
        .queued: [.running, .cancelled, .failed],
        .running: [.needsInput, .needsApproval, .complete, .blocked, .failed, .cancelled],
        .needsInput: [.running, .blocked, .failed, .cancelled],
        .needsApproval: [.running, .blocked, .failed, .cancelled],
        .complete: [], .blocked: [], .failed: [], .cancelled: [],
    ]

    /// Whether `from` may move to `to`.
    public static func canMove(from: TaskStatus, to: TaskStatus) -> Bool {
        transitions[from]?.contains(to) ?? false
    }

    /// Throws `illegal_transition` for a move the machine does not allow.
    public static func check(from: TaskStatus, to: TaskStatus) throws {
        guard canMove(from: from, to: to) else {
            throw HostError(.illegalTransition, "A task cannot go from \(from.rawValue) to \(to.rawValue)")
        }
    }
}

public extension TaskStatus {
    /// Started and not finished: running or waiting on a person.
    var isActive: Bool { self == .running || self == .needsInput || self == .needsApproval }
}
