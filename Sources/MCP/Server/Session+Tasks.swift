import Foundation
import HostKit

/// The task methods of both revisions on one store. 2025-11-25 has `tasks/result` (blocking) and `tasks/list`;
/// the 2026-07-28 extension drops both, inlines the result in `tasks/get`, and adds `tasks/update` for input.
extension MCPSession {
    nonisolated func getTask(_ params: JSONValue, _ envelope: Envelope) async throws -> JSONValue {
        try requireExtension(envelope)
        let task = try await lookup(try taskID(params))
        return envelope.era.isModern ? TaskWire.modern(task) : TaskWire.legacy(task)
    }

    /// 2025-11-25: blocks until the task is terminal, then answers exactly as the original request would have.
    nonisolated func taskResult(_ params: JSONValue, _ envelope: Envelope) async throws -> JSONValue {
        guard !envelope.era.isModern else { throw JSONRPCError.methodNotFound("tasks/result") }
        let id = try taskID(params)
        let task: MCPTask
        do { task = try await server.tasks.waitUntilTerminal(id) }
        catch let error as TaskLookupError { throw error.rpcError }
        switch TaskWire.legacyOutcome(task) {
        case .success(let result): return result
        case .failure(let error): throw error
        }
    }

    /// 2025-11-25: this connection's own tasks, so one client never learns another's task ids.
    nonisolated func listTasks(_ params: JSONValue, _ envelope: Envelope) async throws -> JSONValue {
        guard !envelope.era.isModern else { throw JSONRPCError.methodNotFound("tasks/list") }
        if let cursor = params["cursor"], cursor != .null { throw JSONRPCError.invalidParams("Invalid cursor") }
        let tasks = await server.tasks.tasks(owner: id)
        return ["tasks": .array(tasks.map(TaskWire.legacy))]
    }

    /// 2025-11-25 refuses a terminal task and returns the cancelled one; the extension only acknowledges.
    nonisolated func cancelTask(_ params: JSONValue, _ envelope: Envelope) async throws -> JSONValue {
        try requireExtension(envelope)
        let id = try taskID(params)
        let task = try await lookup(id)
        if envelope.era.isModern {
            _ = try await mapLookup { try await server.tasks.cancel(id) }
            return [:]
        }
        guard !task.status.isTerminal else {
            throw JSONRPCError.invalidParams("Cannot cancel task: already in terminal status '\(TaskWire.legacyStatus(task))'")
        }
        return TaskWire.legacy(try await mapLookup { try await server.tasks.cancel(id) })
    }

    /// Answers a task's outstanding input requests.
    nonisolated func updateTask(_ params: JSONValue, _ envelope: Envelope) async throws -> JSONValue {
        try requireExtension(envelope)
        let id = try taskID(params)
        guard let responses = params["inputResponses"]?.objectValue else { throw JSONRPCError.invalidParams("inputResponses must be an object") }
        try await mapLookup { try await server.tasks.provideInput(id, responses) }
        return [:]
    }

    // MARK: Helpers

    private nonisolated func taskID(_ params: JSONValue) throws -> String {
        guard let id = params["taskId"]?.stringValue else { throw JSONRPCError.invalidParams("taskId must be a string") }
        return id
    }

    /// A 2026-07-28 client must declare the extension to use the task methods.
    private nonisolated func requireExtension(_ envelope: Envelope) throws {
        guard envelope.era.isModern, !envelope.tasks else { return }
        throw JSONRPCError.missingClientCapability(["extensions": [MCPProtocol.tasksExtension: [:]]])
    }

    private nonisolated func lookup(_ id: String) async throws -> MCPTask {
        try await mapLookup { try await server.tasks.task(id) }
    }

    private nonisolated func mapLookup<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let error as TaskLookupError { throw error.rpcError }
    }
}
