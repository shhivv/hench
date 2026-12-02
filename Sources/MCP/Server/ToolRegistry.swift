import Foundation
import HostKit

/// The tools a server offers. Change it at any time; servers tell their clients with
/// `notifications/tools/list_changed`.
public final class ToolRegistry: @unchecked Sendable {
    struct Entry: Sendable {
        let tool: MCPTool
        let handler: ToolHandler
    }

    private struct State {
        var entries: [Entry] = []
        var observers: [UUID: @Sendable () -> Void] = [:]
    }

    private let state = Locked(State())

    public init() {}

    /// Adds a tool, or replaces the one with the same name in place.
    public func register(_ tool: MCPTool, handler: @escaping ToolHandler) {
        if tool.concurrent, !tool.runsConcurrently {
            log.error("Tool \(tool.name, privacy: .public) asks to run concurrently but is not read-only; it runs in turn")
        }
        let observers = state.withLock { state -> [@Sendable () -> Void] in
            let entry = Entry(tool: tool, handler: handler)
            if let index = state.entries.firstIndex(where: { $0.tool.name == tool.name }) { state.entries[index] = entry }
            else { state.entries.append(entry) }
            return Array(state.observers.values)
        }
        observers.forEach { $0() }
    }

    /// Removes a tool; false when there was none by that name.
    @discardableResult
    public func unregister(_ name: String) -> Bool {
        let observers = state.withLock { state -> [@Sendable () -> Void]? in
            guard let index = state.entries.firstIndex(where: { $0.tool.name == name }) else { return nil }
            state.entries.remove(at: index)
            return Array(state.observers.values)
        }
        observers?.forEach { $0() }
        return observers != nil
    }

    /// The tools, in the order they were first registered (a stable order helps clients cache the list).
    public var tools: [MCPTool] { state.withLock { $0.entries.map(\.tool) } }

    /// One tool's definition.
    public func tool(named name: String) -> MCPTool? { entry(named: name)?.tool }

    func entry(named name: String) -> Entry? { state.withLock { $0.entries.first { $0.tool.name == name } } }

    /// Calls `observer` after every change, until the returned token is passed to `removeObserver`.
    func addObserver(_ observer: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        state.withLock { $0.observers[token] = observer }
        return token
    }

    func removeObserver(_ token: UUID) { state.withLock { _ = $0.observers.removeValue(forKey: token) } }
}
