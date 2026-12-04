import Foundation
import HostEngine
import HostKit
import MCP

/// The task-level tools: a planner hands over a whole task and polls for the checked result.
/// Calls answer within `wait_s` (at most 100 s), inside the 120 s many MCP clients wait for a call.
enum TaskTools {
    static let maxWait: Double = 100

    static func register(on hostServer: HenchServer, remote: Bool) {
        let registry = hostServer.server.registry
        let host = hostServer.host

        registry.register(MCPTool(
            name: "run_task", title: "Run a task",
            description: """
            Hand the host a bounded task: goal, steps (each {op, args, id?, expect?, on_failure?} where op is one of this \
            server's tools), verification checks the host runs itself, inputs (refer to them in args as {"$input": name}; \
            secret_inputs are never echoed; a secret may be "keychain:service/account"), allowed_risks (delete, send, \
            purchase, close), max_actions, timeout_s, and cleanup: restore (default: close what the task opened, put back \
            focus and clipboard), keep, or undo_all. Refer to an earlier step's result as {"$step": id, "path": "a.b.0"}. \
            Returns the task report; with wait_s, waits up to that long for it to finish.
            """,
            inputSchema: Schema.object([
                "task": ["type": "object", "description": "The task spec."],
                "wait_s": Schema.number("Wait up to this many seconds for the task to finish (max 100).", minimum: 0, maximum: maxWait),
            ], required: ["task"]),
            annotations: MCPTool.Annotations(title: "Run a task", readOnlyHint: false, destructiveHint: true, openWorldHint: true)
        )) { arguments, request in
            guard let raw = arguments["task"] else { throw HostError.invalidArguments("task is required") }
            let spec: TaskSpec
            do { spec = try raw.decode(TaskSpec.self) } catch { throw HostError.invalidArguments("task is not a valid task spec: \(error)") }
            let record = try await host.tasks.create(spec: spec, caller: hostServer.caller(request, remote: remote))
            return try await report(host, record.id, waitS: try arguments.optionalDouble("wait_s"), until: .terminal, since: nil)
        }

        registry.register(MCPTool(
            name: "get_task", title: "Get a task's report",
            description: "The task's report: status, actions, checks, what it changed, and any question or approval it is waiting on. With wait_s, waits for the status to change (or the task to finish, with until: terminal).",
            inputSchema: Schema.object([
                "task_id": Schema.string(),
                "wait_s": Schema.number("Wait up to this many seconds (max 100).", minimum: 0, maximum: maxWait),
                "until": Schema.string(nil, enum: ["status_change", "terminal"]),
            ], required: ["task_id"]),
            annotations: MCPTool.Annotations(title: "Get a task's report", readOnlyHint: true),
            concurrent: true
        )) { arguments, _ in
            let id = try arguments.string("task_id")
            let until = TaskWaitCondition(rawValue: try arguments.optionalString("until") ?? "status_change") ?? .statusChange
            let current = try await host.tasks.get(id)
            return try await report(host, id, waitS: try arguments.optionalDouble("wait_s"), until: until, since: current.status)
        }

        registry.register(MCPTool(
            name: "respond_task", title: "Answer a task",
            description: "Answer a task waiting in NEEDS_INPUT with input: {field: value}. Approvals of risky actions come from the person, in the app or on their phone, not from the planner.",
            inputSchema: Schema.object([
                "task_id": Schema.string(),
                "input": ["type": "object", "description": "Values for the fields the task asked for."],
            ], required: ["task_id", "input"]),
            annotations: MCPTool.Annotations(title: "Answer a task", readOnlyHint: false)
        )) { arguments, request in
            let id = try arguments.string("task_id")
            guard let input = arguments["input"]?.objectValue else { throw HostError.invalidArguments("input must be an object") }
            let report = try await host.tasks.respond(id, .input(input), from: hostServer.caller(request, remote: remote))
            return ToolOutput(structured: try JSONValue.encode(report))
        }

        registry.register(MCPTool(
            name: "cancel_task", title: "Cancel a task",
            description: "Stop a task. What it opened is cleaned up as its cleanup mode says.",
            inputSchema: Schema.object(["task_id": Schema.string()], required: ["task_id"]),
            annotations: MCPTool.Annotations(title: "Cancel a task", readOnlyHint: false, idempotentHint: true)
        )) { arguments, _ in
            ToolOutput(structured: try JSONValue.encode(try await host.tasks.cancel(try arguments.string("task_id"))))
        }

        registry.register(MCPTool(
            name: "list_tasks", title: "List tasks",
            description: "Recent tasks, newest first.",
            inputSchema: Schema.object([
                "status": Schema.array(Schema.string()),
                "limit": Schema.integer(minimum: 1, maximum: 200),
            ]),
            annotations: MCPTool.Annotations(title: "List tasks", readOnlyHint: true),
            concurrent: true
        )) { arguments, _ in
            let statuses = try arguments.strings("status").compactMap(TaskStatus.init(rawValue:))
            let filter = TaskFilter(statuses: statuses.isEmpty ? nil : Set(statuses), limit: try arguments.optionalInt("limit") ?? 50)
            let tasks = await host.tasks.list(filter)
            return ToolOutput(structured: ["tasks": try JSONValue.encode(tasks)])
        }

        registry.register(MCPTool(
            name: "undo_task", title: "Undo a task's changes",
            description: "Reverse what a finished task changed: every reversible change, or only entry_ids from its report's ledger.",
            inputSchema: Schema.object([
                "task_id": Schema.string(),
                "entry_ids": Schema.array(Schema.string()),
            ], required: ["task_id"]),
            annotations: MCPTool.Annotations(title: "Undo a task's changes", readOnlyHint: false, destructiveHint: true)
        )) { arguments, _ in
            let id = try arguments.string("task_id")
            var entries = Set(try arguments.strings("entry_ids"))
            if entries.isEmpty {
                entries = Set(try await host.tasks.get(id).ledger.filter { $0.undo != nil }.map(\.id))
            }
            return ToolOutput(structured: try JSONValue.encode(try await host.tasks.undo(id, entryIDs: entries)))
        }

        registry.register(MCPTool(
            name: "session_cleanup", title: "Clean up this session",
            description: "Put back what direct tool calls in this connection changed: restore (close what was opened, put windows, focus and clipboard back), keep, or undo_all.",
            inputSchema: Schema.object(["mode": Schema.string(nil, enum: ["restore", "keep", "undo_all"])]),
            annotations: MCPTool.Annotations(title: "Clean up this session", readOnlyHint: false, destructiveHint: true)
        )) { arguments, request in
            let mode = CleanupMode(rawValue: try arguments.optionalString("mode") ?? "restore") ?? .restore
            let outcomes = await host.sessions.cleanup(request.session.sessionID, mode: mode, undo: host.undo)
            return ToolOutput(structured: ["cleanup": try JSONValue.encode(outcomes)])
        }

        if !remote {
            registry.register(MCPTool(
                name: "session_allow_risks", title: "Allow risky controls in this session",
                description: "Let direct tool calls in this connection activate controls whose labels delete, send, purchase or close. Tasks declare allowed_risks instead. Recorded in the audit log.",
                inputSchema: Schema.object(["risks": Schema.array(Schema.string(nil, enum: RiskCategory.allCases.map(\.rawValue)))], required: ["risks"]),
                annotations: MCPTool.Annotations(title: "Allow risky controls", readOnlyHint: false)
            )) { arguments, request in
                let risks = Set(try arguments.strings("risks").compactMap(RiskCategory.init(rawValue:)))
                hostServer.sessions.allow(risks, for: request.session.sessionID)
                OperationTools.audit(host, caller: hostServer.caller(request, remote: remote), op: "session_allow_risks", status: "done",
                                     channel: nil, error: nil, elapsedMs: 0, session: request.session.sessionID)
                return ToolOutput(structured: ["allowed_risks": .array(risks.map(\.rawValue).sorted().map(JSONValue.string))])
            }
        }
    }

    static func report(_ host: ActionHost, _ id: String, waitS: Double?, until: TaskWaitCondition, since: TaskStatus?) async throws -> ToolOutput {
        let report: TaskReport
        if let waitS, waitS > 0 {
            report = try await host.tasks.wait(id, until: until, since: since, timeout: min(waitS, maxWait))
        } else {
            report = try await host.tasks.get(id)
        }
        return ToolOutput(structured: try JSONValue.encode(report))
    }
}
