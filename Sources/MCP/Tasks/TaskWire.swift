import Foundation
import HostKit

/// Tasks as each protocol revision writes them. 2025-11-25 (core, experimental) and the 2026-07-28 tasks
/// extension differ in field names, in where the result goes, and in how a tool error ends a task.
enum TaskWire {
    // MARK: 2025-11-25

    /// The `Task` object: `ttl` and `pollInterval`, no result.
    static func legacy(_ task: MCPTask) -> JSONValue {
        var object = common(task)
        object["status"] = .string(legacyStatus(task))
        object["ttl"] = task.ttlMs.map { .number(Double($0)) } ?? .null
        if let poll = task.pollIntervalMs { object["pollInterval"] = .number(Double(poll)) }
        return .object(object)
    }

    /// 2025-11-25 fails a tool task whose result has `isError`; the extension completes it.
    static func legacyStatus(_ task: MCPTask) -> String {
        if task.status == .completed, case .result(let result)? = task.outcome, ToolResult.isError(result) { return "failed" }
        return task.status.rawValue
    }

    /// `CreateTaskResult`: the task under `task`.
    static func legacyCreated(_ task: MCPTask) -> JSONValue { ["task": legacy(task)] }

    /// What `tasks/result` returns for a terminal task.
    static func legacyOutcome(_ task: MCPTask) -> Result<JSONValue, JSONRPCError> {
        let related: JSONValue = [MCPProtocol.Meta.relatedTask: ["taskId": .string(task.id)]]
        switch task.outcome {
        case .result(var result)?:
            if case .object(var object) = result {
                object["_meta"] = related
                result = .object(object)
            }
            return .success(result)
        case .error(let error)?:
            return .failure(error)
        case nil:
            // Cancelled before it produced anything: answer as a tool error, the way arc-cua reports cancellation.
            var result = ToolResult.failure(HostError(.cancelled, task.statusMessage ?? "The task was cancelled"))
            if case .object(var object) = result {
                object["_meta"] = related
                result = .object(object)
            }
            return .success(result)
        }
    }

    // MARK: 2026-07-28 extension

    /// The `DetailedTask`: `ttlMs` and `pollIntervalMs`, with `inputRequests`, `result` or `error` by status.
    static func modern(_ task: MCPTask, detailed: Bool = true) -> JSONValue {
        var object = common(task)
        object["status"] = .string(task.status.rawValue)
        object["ttlMs"] = task.ttlMs.map { .number(Double($0)) } ?? .null
        if let poll = task.pollIntervalMs { object["pollIntervalMs"] = .number(Double(poll)) }
        guard detailed else { return .object(object) }
        switch (task.status, task.outcome) {
        case (.inputRequired, _): object["inputRequests"] = .object(task.inputRequests)
        case (.completed, .result(let result)?): object["result"] = result
        case (.failed, .error(let error)?): object["error"] = error.json
        default: break
        }
        return .object(object)
    }

    /// `CreateTaskResult`: the task's fields inline, `resultType` "task".
    static func modernCreated(_ task: MCPTask) -> JSONValue {
        guard case .object(var object) = modern(task, detailed: false) else { return .null }
        object["resultType"] = "task"
        return .object(object)
    }

    private static func common(_ task: MCPTask) -> [String: JSONValue] {
        var object: [String: JSONValue] = [
            "taskId": .string(task.id),
            "createdAt": .string(Timestamp.string(task.createdAt)),
            "lastUpdatedAt": .string(Timestamp.string(task.lastUpdatedAt)),
        ]
        if let message = task.statusMessage { object["statusMessage"] = .string(message) }
        return object
    }
}
