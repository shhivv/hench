import Foundation
import HostKit

/// Change notifications. 2025-11-25 and earlier push them to an initialized connection; 2026-07-28 sends them
/// only on a `subscriptions/listen` stream that asked for them, tagged with the subscription's id.
extension MCPSession {
    /// Opens a subscription and holds the request open until the client cancels it or the server shuts down.
    nonisolated func listen(_ id: RequestID, _ params: JSONValue, _ envelope: Envelope) async throws -> JSONValue? {
        guard envelope.era.isModern else { throw JSONRPCError.methodNotFound("subscriptions/listen") }
        let filter = params["notifications"]?.objectValue ?? [:]
        let requestedTasks = filter["taskIds"]?.arrayValue?.compactMap(\.stringValue)
        if requestedTasks != nil, !envelope.tasks {
            throw JSONRPCError.missingClientCapability(["extensions": [MCPProtocol.tasksExtension: [:]]])
        }
        var known: [String] = []
        for taskID in requestedTasks ?? [] where (try? await server.tasks.task(taskID)) != nil { known.append(taskID) }
        let tools = filter["toolsListChanged"]?.boolValue == true
        guard await subscribe(id, tools: tools, taskIDs: requestedTasks.map { _ in known }) else { return nil }
        return ["_meta": [MCPProtocol.Meta.subscriptionID: id.value]]
    }

    /// Acknowledges, then waits. True when the server ended the subscription (a final result is due).
    private func subscribe(_ id: RequestID, tools: Bool, taskIDs: [String]?) async -> Bool {
        guard !cancelled.contains(id), !inputEnded else { return false }
        var accepted: [String: JSONValue] = [:]
        if tools { accepted["toolsListChanged"] = true }
        if let taskIDs { accepted["taskIds"] = .array(taskIDs.map(JSONValue.string)) }
        // The acknowledgement must precede every notification of the subscription; both are queued from here.
        emit(.notification(method: "notifications/subscriptions/acknowledged",
                           params: ["_meta": [MCPProtocol.Meta.subscriptionID: id.value], "notifications": .object(accepted)]))
        return await withCheckedContinuation { continuation in
            subscriptions[id] = Subscription(tools: tools, taskIDs: Set(taskIDs ?? []), end: continuation)
        }
    }

    func toolsChanged() {
        if legacyVersion != nil, initialized { emit(.notification(method: "notifications/tools/list_changed", params: nil)) }
        for (id, subscription) in subscriptions where subscription.tools {
            emit(.notification(method: "notifications/tools/list_changed", params: ["_meta": [MCPProtocol.Meta.subscriptionID: id.value]]))
        }
    }

    func taskChanged(_ task: MCPTask) {
        if task.owner == id, let version = legacyVersion, initialized, server.configuration.tasksEnabled, MCPProtocol.legacyHasTasks(version) {
            emit(.notification(method: "notifications/tasks/status", params: TaskWire.legacy(task)))
        }
        for (subscriptionID, subscription) in subscriptions where subscription.taskIDs.contains(task.id) {
            guard case .object(var params) = TaskWire.modern(task) else { continue }
            params["_meta"] = [MCPProtocol.Meta.subscriptionID: subscriptionID.value]
            emit(.notification(method: "notifications/tasks", params: .object(params)))
        }
    }
}
