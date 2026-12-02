import Foundation
import HostKit

extension MCPSession {
    /// How a call runs: answered inline, or as a task whose handle is the answer.
    enum TaskMode {
        case inline
        case task(ttlMs: Int?)
    }

    nonisolated func listTools(_ params: JSONValue, _ envelope: Envelope) throws -> JSONValue {
        // One page holds every tool, so no cursor this server issued can exist.
        if let cursor = params["cursor"], cursor != .null { throw JSONRPCError.invalidParams("Invalid cursor") }
        var result: [String: JSONValue] = ["tools": .array(server.registry.tools.map { $0.json(for: envelope.era) })]
        if envelope.era.isModern {
            result["ttlMs"] = .number(Double(server.configuration.toolsListTTLMs))
            result["cacheScope"] = "public"
        }
        return .object(result)
    }

    /// arc-cua's `tools/call`: an unknown tool or bad arguments are tool errors (`unknown_tool`,
    /// `invalid_arguments`), not JSON-RPC errors, so its harness and models read them the same way.
    nonisolated func callTool(_ id: RequestID, _ params: JSONValue, _ envelope: Envelope, _ flag: CancellationFlag) async throws -> JSONValue {
        let name = params["name"]?.stringValue ?? ""
        guard let entry = server.registry.entry(named: name) else {
            return ToolResult.failure(HostError(.unknownTool, "Unknown tool '\(name)'"))
        }
        let arguments: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null?: arguments = [:]
        case .object(let object)?: arguments = object
        default: return ToolResult.failure(.invalidArguments("arguments must be an object"))
        }
        let session = sessionInfo(envelope)
        switch try taskMode(entry.tool, params, envelope) {
        case .inline:
            let context = RequestContext(requestID: id, session: session, flag: flag, sink: sink(envelope))
            let result = await server.execute(entry, arguments, context, lane: lane)
            context.finish()
            return result
        case .task(let ttl):
            // 2026-07-28 tasks carry no progress or logs; 2025-11-25 keeps the request's token for the task's life.
            let taskSink: @Sendable (String) -> ContextSink = { [weak self] taskID in
                guard let self, !envelope.era.isModern else { return .silent }
                return self.sink(envelope, relatedTask: taskID)
            }
            let server = self.server
            let lane = self.lane
            let task = await server.tasks.start(owner: self.id, ttlMs: ttl) { handle in
                let context = RequestContext(requestID: nil, session: session, taskID: handle.id, flag: handle.flag,
                                             sink: taskSink(handle.id), inputRequester: { try await handle.requestInput($0) })
                let result = await server.execute(entry, arguments, context, lane: lane)
                context.finish()
                return .result(result)
            }
            return envelope.era.isModern ? TaskWire.modernCreated(task) : TaskWire.legacyCreated(task)
        }
    }

    /// 2025-11-25: the client asks for a task with `params.task`, within the tool's `taskSupport`.
    /// 2026-07-28: the server decides; it makes a task of every call to a tool that allows one, when the client
    /// declared the extension.
    nonisolated func taskMode(_ tool: MCPTool, _ params: JSONValue, _ envelope: Envelope) throws -> TaskMode {
        guard envelope.tasks else {
            if envelope.era.isModern, tool.taskSupport == .required {
                throw JSONRPCError.missingClientCapability(["extensions": [MCPProtocol.tasksExtension: [:]]])
            }
            // Clients before 2025-11-25 cannot take a task, so even a task-only tool answers them inline.
            return .inline
        }
        if envelope.era.isModern { return tool.taskSupport == .forbidden ? .inline : .task(ttlMs: nil) }
        let requested = params["task"]
        switch (tool.taskSupport, requested?.objectValue != nil) {
        case (.forbidden, true):
            throw JSONRPCError(code: -32601, message: "Tool \(tool.name) cannot run as a task")
        case (.required, false):
            throw JSONRPCError(code: -32601, message: "Tool \(tool.name) runs only as a task; call it with params.task")
        case (_, true):
            return .task(ttlMs: requested?["ttl"]?.intValue)
        default:
            return .inline
        }
    }
}
