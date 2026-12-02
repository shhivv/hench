import Foundation
import HostKit

/// A durable record of work that outlives the request that started it: a task-augmented `tools/call`,
/// or a task the host's own `run_task` tool started.
public struct MCPTask: Hashable, Sendable {
    /// MCP's task states; the last three are terminal.
    public enum Status: String, Sendable {
        case working
        case inputRequired = "input_required"
        case completed
        case failed
        case cancelled

        /// Whether the state can no longer change.
        public var isTerminal: Bool { self == .completed || self == .failed || self == .cancelled }
    }

    /// How the work ended: what the request would have returned, or the JSON-RPC error it would have raised.
    public enum Outcome: Hashable, Sendable {
        /// The request's result; for a tool call, a `CallToolResult`, possibly with `isError`.
        case result(JSONValue)
        /// The JSON-RPC error the request raised.
        case error(JSONRPCError)
    }

    /// Unguessable (a random UUID): anyone holding it can read the task.
    public let id: String
    /// Where the task is in its lifecycle.
    public internal(set) var status: Status
    /// What the work is doing now, or why it ended, for people.
    public internal(set) var statusMessage: String?
    /// When the task was created.
    public let createdAt: Date
    /// When anything about the task last changed.
    public internal(set) var lastUpdatedAt: Date
    /// From creation; nil means kept until the server restarts.
    public internal(set) var ttlMs: Int?
    /// How often clients are asked to poll.
    public internal(set) var pollIntervalMs: Int?
    /// The session that created the task; 2025-11-25's `tasks/list` shows a session only its own.
    public let owner: String?
    /// Outstanding requests for the client while `input_required`, by key.
    public internal(set) var inputRequests: [String: JSONValue]
    /// How the work ended; nil while it runs, and for a task cancelled before it produced anything.
    public internal(set) var outcome: Outcome?
    /// The host's own detail (its task status, evidence), never sent by the MCP task methods.
    public internal(set) var metadata: JSONValue?

    /// When the server may forget the task.
    public var expiresAt: Date? { ttlMs.map { createdAt.addingTimeInterval(Double($0) / 1000) } }
}

/// Why a task could not be found.
public enum TaskLookupError: Error, Hashable, Sendable {
    /// No task ever had this id, or it expired too long ago to remember.
    case notFound(String)
    /// The task's TTL passed and it was dropped.
    case expired(String)

    /// The JSON-RPC error both task specifications prescribe (-32602).
    public var rpcError: JSONRPCError {
        switch self {
        case .notFound: return .invalidParams("Failed to retrieve task: Task not found")
        case .expired: return .invalidParams("Failed to retrieve task: Task has expired")
        }
    }

    /// The same failure as a tool error, for the host's own task tools.
    public var hostError: HostError {
        switch self {
        case .notFound(let id): return HostError(.notFound, "No task \(id)")
        case .expired(let id): return HostError(.notFound, "Task \(id) has expired")
        }
    }
}

/// The running work's view of its task.
public final class TaskHandle: Sendable {
    /// The task's id.
    public let id: String
    let store: TaskStore
    let flag = CancellationFlag()

    init(id: String, store: TaskStore) {
        self.id = id
        self.store = store
    }

    /// True once the task was cancelled or expired.
    public var isCancelled: Bool { flag.isSet || Task.isCancelled }

    /// Moves the task to `input_required` and waits for the client's answers.
    public func requestInput(_ requests: [String: JSONValue]) async throws -> [String: JSONValue] {
        try await store.requestInput(id, requests)
    }

    /// Describes what the work is doing now (any status).
    public func setStatusMessage(_ message: String?) async { await store.setStatusMessage(id, message) }

    /// Replaces the host's own detail on the task.
    public func setMetadata(_ metadata: JSONValue?) async { await store.setMetadata(id, metadata) }
}
