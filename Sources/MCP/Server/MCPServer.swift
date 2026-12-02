import Foundation
import HostKit

/// An MCP server: one tool registry and one task store, served over any number of connections.
///
/// Each connection is a session that answers `ping` and takes `notifications/cancelled` the moment they arrive,
/// and runs other requests one at a time in arrival order (arc-cua's semantics). Read-only tools may opt out of
/// the queue; task methods and subscriptions never wait in it.
public final class MCPServer: @unchecked Sendable {
    /// What the server says about itself and how it runs calls.
    public struct Configuration: Sendable {
        /// The server's name and version, as `serverInfo`.
        public var info: Implementation
        /// Guidance for the model, sent with `initialize` and `server/discover`.
        public var instructions: String?
        /// Whether serial tools take turns across all connections or within each.
        public var serialScope: SerialScope = .server
        /// Offer tasks: 2025-11-25's core utility and the 2026-07-28 extension.
        public var tasksEnabled = true
        /// How long a 2026-07-28 client may cache `tools/list`; 0 because the registry can change at any time.
        public var toolsListTTLMs = 0
        /// How long a 2026-07-28 client may cache `server/discover`.
        public var discoverTTLMs = 300_000

        public init(name: String, version: String, title: String? = nil, instructions: String? = nil) {
            info = Implementation(name: name, version: version, title: title)
            self.instructions = instructions
        }
    }

    /// Which calls a serial tool waits for.
    public enum SerialScope: Sendable {
        /// Every connection's serial calls take turns: one planner drives the Mac at a time.
        case server
        /// Each connection takes its own turns, as one arc-cua process does.
        case session
    }

    /// How the server describes itself and runs calls.
    public let configuration: Configuration
    /// The tools; changing it notifies every connection.
    public let registry: ToolRegistry
    /// Every task, shared by all connections and by the host's own task tools.
    public let tasks: TaskStore
    let lane = SerialLane()
    private let sessions = Locked([String: MCPSession]())
    private let registryToken = Locked<UUID?>(nil)
    private let taskListener = Locked<Task<Void, Never>?>(nil)
    private let sessionEndHandler = Locked<(@Sendable (String) async -> Void)?>(nil)

    /// Called with a connection's session id once it has closed and every request it sent was answered: the host
    /// puts back what that session left in a state the user cannot see.
    public func onSessionEnded(_ handler: @escaping @Sendable (String) async -> Void) {
        sessionEndHandler.withLock { $0 = handler }
    }

    public init(configuration: Configuration, registry: ToolRegistry = ToolRegistry(), tasks: TaskStore = TaskStore()) {
        self.configuration = configuration
        self.registry = registry
        self.tasks = tasks
        let token = registry.addObserver { [weak self] in self?.toolsChanged() }
        registryToken.withLock { $0 = token }
        let listener = Task { [weak self, tasks] in
            for await task in await tasks.updates() {
                guard let self else { return }
                await self.taskChanged(task)
            }
        }
        taskListener.withLock { $0 = listener }
    }

    deinit {
        if let token = registryToken.current { registry.removeObserver(token) }
        taskListener.current?.cancel()
    }

    /// Serves one connection until the client closes its side and every request it sent has been answered.
    public func serve(_ transport: Transport, peer: PeerInfo? = nil) async {
        let session = MCPSession(server: self, transport: transport, peer: peer)
        sessions.withLock { $0[session.id] = session }
        await session.run()
        sessions.withLock { $0[session.id] = nil }
        if let handler = sessionEndHandler.current { await handler(session.id) }
    }

    /// Serves standard input and output until standard input ends (the stdio transport).
    public func serveStandardIO() async {
        await serve(FileDescriptorTransport.standardIO())
    }

    /// Listens on a Unix socket; every authenticated connection is served as its own session.
    public func listen(on path: String = UnixSocketServer.defaultPath, policy: PeerPolicy = .sameUser) throws -> UnixSocketServer {
        let socket = UnixSocketServer(path: path, policy: policy) { [weak self] transport, peer in
            guard let self else { return transport.close() }
            Task { await self.serve(transport, peer: peer) }
        }
        try socket.start()
        return socket
    }

    /// Runs `body` in the turn serial tools take, for host work that drives the Mac outside a tool call.
    public func inSerialTurn<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        try await lane.run(body)
    }

    /// Ends open subscriptions with a final result, then closes every connection.
    public func shutdown() async {
        for session in sessions.current.values { await session.shutdown() }
    }

    /// Open connections, for status displays.
    public var sessionCount: Int { sessions.current.count }

    private func toolsChanged() {
        let open = Array(sessions.current.values)
        Task { for session in open { await session.toolsChanged() } }
    }

    private func taskChanged(_ task: MCPTask) async {
        for session in sessions.current.values { await session.taskChanged(task) }
    }
}

extension MCPServer {
    /// Runs one call to a `CallToolResult`. It never throws: every failure becomes an arc-cua tool error.
    func execute(_ entry: ToolRegistry.Entry, _ arguments: [String: JSONValue], _ context: RequestContext, lane: SerialLane) async -> JSONValue {
        let inTurn = !entry.tool.runsConcurrently
        do {
            try ArgumentCheck.validate(arguments, against: entry.tool.inputSchema, tool: entry.tool.name)
            // A call cancelled while it waits for its turn is never performed.
            if inTurn { try await lane.acquire() }
        } catch {
            return ToolResult.failure(HostError.from(error))
        }
        let outcome: Result<ToolOutput, Error>
        do { outcome = .success(try await entry.handler(Arguments(arguments), context)) }
        catch { outcome = .failure(error) }
        if inTurn { await lane.release() }
        switch outcome {
        case .success(let output):
            return ToolResult.success(output)
        case .failure(let error):
            let failure = HostError.from(error)
            if failure.code == .internalError {
                log.error("Tool \(entry.tool.name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
            return ToolResult.failure(failure)
        }
    }
}
