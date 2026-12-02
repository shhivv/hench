import Foundation
import HostKit

/// What `get_task` returns: status, timings, the evidence (actions, checks, ledger, cleanup) and whatever the
/// task is waiting for. Every key is snake_case, including those of nested records.
public struct TaskReport: Codable, Hashable, Sendable {
    /// One action the task took.
    public struct Action: Codable, Hashable, Sendable {
        public var index: Int
        public var stepID: String?
        public var op: String
        public var args: JSONValue
        public var channel: ChannelUse?
        public var status: String
        public var error: HostError?
        public var startedAtMs: Int64
        public var elapsedMs: Double
        public var summary: JSONValue?

        enum CodingKeys: String, CodingKey {
            case index, op, args, channel, status, error, summary
            case stepID = "step_id", startedAtMs = "started_at_ms", elapsedMs = "elapsed_ms"
        }

        init(_ entry: ActionLogEntry) {
            index = entry.index; stepID = entry.stepID; op = entry.op; args = entry.args; channel = entry.channel
            status = entry.status; error = entry.error; startedAtMs = entry.startedAtMs; elapsedMs = entry.elapsedMs; summary = entry.summary
        }
    }

    /// One verification check and its result.
    public struct Check: Codable, Hashable, Sendable {
        public var kind: String
        public var description: String?
        public var args: [String: JSONValue]
        public var passed: Bool
        public var observed: JSONValue?
        public var message: String?
        public var channel: ChannelUse?
        public var elapsedMs: Double

        enum CodingKeys: String, CodingKey {
            case kind, description, args, passed, observed, message, channel
            case elapsedMs = "elapsed_ms"
        }

        init(_ result: CheckResult) {
            kind = result.check.kind; description = result.check.description; args = result.check.args; passed = result.passed
            observed = result.observed; message = result.message; channel = result.channel; elapsedMs = result.elapsedMs
        }
    }

    /// One change the task made to the Mac.
    public struct LedgerItem: Codable, Hashable, Sendable {
        public var id: String
        public var kind: LedgerEntry.Kind
        public var atMs: Int64
        public var subject: [String: JSONValue]
        /// The undo case, such as quit_app; nil when the change cannot be reversed.
        public var undo: String?
        public var cleanupByDefault: Bool

        enum CodingKeys: String, CodingKey {
            case id, kind, subject, undo
            case atMs = "at_ms", cleanupByDefault = "cleanup_by_default"
        }

        init(_ entry: LedgerEntry) {
            id = entry.id; kind = entry.kind; atMs = entry.atMs; subject = entry.subject; undo = entry.undo?.key.rawValue
            cleanupByDefault = entry.cleanupByDefault
        }
    }

    public var taskID: String
    public var status: TaskStatus
    public var goal: String
    public var app: String?
    public var caller: String
    public var createdAtMs: Int64
    public var startedAtMs: Int64?
    public var finishedAtMs: Int64?
    /// From start (or creation, if it never started) to finish, or to now while it runs.
    public var elapsedMs: Int64
    public var history: [StatusChange]
    public var actions: [Action]
    public var checks: [Check]
    public var ledger: [LedgerItem]
    public var cleanup: [CleanupOutcome]
    /// Ledger entries that can still be undone on request.
    public var undoable: [String]
    public var question: TaskQuestion?
    public var approval: ApprovalRequest?
    public var result: JSONValue?
    public var error: HostError?

    enum CodingKeys: String, CodingKey {
        case status, goal, app, caller, history, actions, checks, ledger, cleanup, undoable, question, approval, result, error
        case taskID = "task_id", createdAtMs = "created_at_ms", startedAtMs = "started_at_ms", finishedAtMs = "finished_at_ms"
        case elapsedMs = "elapsed_ms"
    }

    /// A report from a record; `undoable` comes from the ledger, which only the manager can read.
    init(_ record: TaskRecord, undoable: [String] = [], now: Int64 = HostClock.epochMs()) {
        taskID = record.id
        status = record.status
        goal = record.spec.goal
        app = record.spec.app
        caller = record.caller.description
        createdAtMs = record.createdAtMs
        startedAtMs = record.startedAtMs
        finishedAtMs = record.finishedAtMs
        elapsedMs = (finishedAtMs ?? now) - (startedAtMs ?? createdAtMs)
        history = record.history
        actions = record.actions.map(Action.init)
        checks = record.checks.map(Check.init)
        ledger = record.ledger.map(LedgerItem.init)
        cleanup = record.cleanup
        self.undoable = undoable
        question = record.question
        approval = record.approval
        result = record.result
        error = record.error
    }
}
