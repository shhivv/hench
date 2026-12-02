import Foundation
import HostKit

/// A question a running task asks its caller (NEEDS_INPUT).
public struct TaskQuestion: Codable, Hashable, Sendable {
    public var id: String
    public var prompt: String
    /// Names of the values the task needs back.
    public var fields: [String]
    /// Fields whose answers are secret: redacted everywhere from then on.
    public var secretFields: [String]
    public var askedAtMs: Int64

    public init(id: String = UUID().uuidString, prompt: String, fields: [String], secretFields: [String] = [], askedAtMs: Int64 = HostClock.epochMs()) {
        self.id = id; self.prompt = prompt; self.fields = fields; self.secretFields = secretFields; self.askedAtMs = askedAtMs
    }

    enum CodingKeys: String, CodingKey {
        case id, prompt, fields
        case secretFields = "secret_fields", askedAtMs = "asked_at_ms"
    }
}

/// An answer to a task that is waiting.
public enum TaskResponse: Sendable {
    /// Values for a NEEDS_INPUT question, by field name.
    case input([String: JSONValue])
    /// A decision on a NEEDS_APPROVAL action. Approving must present the action hash shown with the approval.
    case approval(approve: Bool, actionHash: String?, signature: String?)
}

/// What to wait for in `TaskManager.wait`.
public enum TaskWaitCondition: String, Codable, Sendable {
    /// Any status change.
    case statusChange = "status_change"
    /// A final status.
    case terminal
}

/// Something that happened to a task, for live updates.
public struct TaskEvent: Codable, Hashable, Sendable {
    /// What the event is about.
    public enum Kind: String, Codable, Sendable { case created, status, action, question, approval }

    public var taskID: String
    public var kind: Kind
    public var status: TaskStatus
    public var atMs: Int64
    /// The action, question or approval, redacted.
    public var detail: JSONValue?

    public init(taskID: String, kind: Kind, status: TaskStatus, atMs: Int64 = HostClock.epochMs(), detail: JSONValue? = nil) {
        self.taskID = taskID; self.kind = kind; self.status = status; self.atMs = atMs; self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case kind, status, detail
        case taskID = "task_id", atMs = "at_ms"
    }
}

/// Which tasks `list` returns.
public struct TaskFilter: Sendable {
    public var statuses: Set<TaskStatus>?
    public var caller: Caller.Kind?
    /// Newest first, at most this many.
    public var limit: Int?

    public init(statuses: Set<TaskStatus>? = nil, caller: Caller.Kind? = nil, limit: Int? = nil) {
        self.statuses = statuses; self.caller = caller; self.limit = limit
    }
}

/// How an executor's run ended. The manager still verifies the end state before calling it complete.
public struct TaskOutcome: Sendable {
    /// `complete`, `blocked` or `failed`.
    public var status: TaskStatus
    /// What the task produced, for the caller. Redacted before it is stored.
    public var result: JSONValue?
    public var error: HostError?

    public init(status: TaskStatus, result: JSONValue? = nil, error: HostError? = nil) {
        self.status = status; self.result = result; self.error = error
    }

    /// The goal was reached; the manager still runs the verification checks.
    public static func complete(_ result: JSONValue? = nil) -> TaskOutcome { TaskOutcome(status: .complete, result: result) }
    /// Stopped by policy, consent or a person; retrying as-is will not help.
    public static func blocked(_ error: HostError) -> TaskOutcome { TaskOutcome(status: .blocked, error: error) }
    /// Something went wrong while acting.
    public static func failed(_ error: HostError) -> TaskOutcome { TaskOutcome(status: .failed, error: error) }
}

/// Runs a task's steps. The integrator supplies it (the driver and channel router); the manager owns
/// everything around it: status, cancellation, approvals, verification, cleanup and the evidence.
public protocol TaskExecutor: Sendable {
    func run(_ context: TaskContext) async throws -> TaskOutcome
}

/// A task in a list.
public struct TaskSummary: Codable, Hashable, Sendable {
    public var taskID: String
    public var status: TaskStatus
    public var goal: String
    public var caller: String
    public var createdAtMs: Int64
    public var updatedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case status, goal, caller
        case taskID = "task_id", createdAtMs = "created_at_ms", updatedAtMs = "updated_at_ms"
    }
}
