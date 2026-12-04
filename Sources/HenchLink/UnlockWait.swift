import Foundation
import HostEngine
import HostKit

/// Work that needs their computer's screen, waiting for it to be unlocked: the task it belongs to, what is left to do
/// (in the planner's words), and since when. Kept with its thread, so it outlives a restart; never sent to phones.
public struct LinkUnlockWait: Codable, Hashable, Sendable {
    public var taskID: String
    public var task: String
    public var since: Int64

    public init(taskID: String, task: String, since: Int64) {
        self.taskID = taskID; self.task = task; self.since = since
    }

    enum CodingKeys: String, CodingKey {
        case task, since
        case taskID = "task_id"
    }
}

/// The `wait_for_unlock` operation: the planner hands Hench what's left of a task that can only be done in a window
/// while the screen is locked. The operation only checks and answers; the coordinator, which sees the call in the
/// planner's stream, texts the person once, ends the turn as waiting, and starts a turn for it when the screen unlocks.
/// Only the Hench app offers it.
public enum UnlockOperation {
    public static let name = "wait_for_unlock"

    public static func register(_ registry: OperationRegistry, screen: ScreenLockSource) {
        registry.register(OperationSpec(
            name: name, title: "Wait for the computer to be unlocked",
            description: """
            Only while their computer is locked, for what can only be done in a window (observe, act, screenshot, \
            clicks and typing). Do everything else first. task: what's left to do once it's unlocked, in a line you'll \
            understand then, with names and details. Hench texts them that you'll do it then, and starts you again when \
            it's unlocked; end your turn without a reply.
            """,
            inputSchema: Schema.object([
                "task": Schema.string("What's left to do once it's unlocked"),
            ], required: ["task"]),
            opClass: .data, group: .system, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            let task = try args.string("task").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !task.isEmpty else { throw HostError(.invalidArguments, "Say what's left to do in task.") }
            guard screen.isLocked else {
                throw HostError(.invalidArguments, "Their computer isn't locked: do it now.")
            }
            return OperationResult([
                "waiting": true,
                "next": "Hench texts them that you'll do this once their computer is unlocked, and starts you again then. End your turn now, without a reply.",
            ], channel: ChannelUse(.data, "unlock_wait"))
        }
    }
}
