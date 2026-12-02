import Foundation
import HostKit

/// A small MCP client over any transport, for tests and the host's own health checks.
/// It sends requests and matches replies by id; it answers no server requests (servers here send none).
public actor MCPClient {
    /// Why a request did not return a result.
    public enum Failure: Error, Hashable, Sendable {
        /// The server answered with a JSON-RPC error.
        case rpc(JSONRPCError)
        /// The connection closed before the answer.
        case closed
        /// No answer within the timeout; the request was cancelled.
        case timeout
    }

    private let transport: Transport
    private let clientInfo: Implementation
    private var nextID = 0
    private var waiting: [RequestID: CheckedContinuation<JSONValue, Error>] = [:]
    private var modernMeta: [String: JSONValue]?
    private var closed = false
    private let sink: AsyncStream<JSONRPCMessage>.Continuation

    /// Notifications from the server, and errors it sent without an id (such as parse errors).
    public nonisolated let notifications: AsyncStream<JSONRPCMessage>

    public init(transport: Transport, clientInfo: Implementation = Implementation(name: "thirdhand-mcp-client", version: "1")) {
        self.transport = transport
        self.clientInfo = clientInfo
        (notifications, sink) = AsyncStream<JSONRPCMessage>.makeStream()
        Task { await self.readLoop() }
    }

    /// A client on a new connection to a server's Unix socket.
    public static func connect(socketPath: String, clientInfo: Implementation = Implementation(name: "thirdhand-mcp-client", version: "1")) throws -> MCPClient {
        MCPClient(transport: try UnixSocketClient.connect(path: socketPath), clientInfo: clientInfo)
    }

    /// From now on, every request carries 2026-07-28 metadata instead of relying on `initialize`.
    public func useModernProtocol(version: String = MCPProtocol.modernVersions[0], capabilities: JSONValue = [:]) {
        modernMeta = [
            MCPProtocol.Meta.protocolVersion: .string(version),
            MCPProtocol.Meta.clientCapabilities: capabilities,
            MCPProtocol.Meta.clientInfo: clientInfo.json,
        ]
    }

    /// The legacy handshake: `initialize`, then `notifications/initialized`. Returns the server's answer.
    @discardableResult
    public func initialize(protocolVersion: String = MCPProtocol.latestLegacyVersion, capabilities: JSONValue = [:]) async throws -> JSONValue {
        let result = try await request("initialize", params: [
            "protocolVersion": .string(protocolVersion), "capabilities": capabilities, "clientInfo": clientInfo.json,
        ])
        try await notify("notifications/initialized")
        return result
    }

    /// `server/discover` (2026-07-28): versions, capabilities and identity.
    public func discover() async throws -> JSONValue { try await request("server/discover") }

    /// Round trip with `ping`.
    public func ping(timeout: TimeInterval? = nil) async throws { _ = try await request("ping", timeout: timeout) }

    /// The server's tool definitions.
    public func listTools() async throws -> [JSONValue] { try await request("tools/list")["tools"]?.arrayValue ?? [] }

    /// Calls a tool and returns the `CallToolResult` (or `CreateTaskResult`), tool errors included.
    public func callTool(_ name: String, arguments: [String: JSONValue] = [:], extra: [String: JSONValue] = [:],
                         timeout: TimeInterval? = nil) async throws -> JSONValue {
        var params = extra
        params["name"] = .string(name)
        params["arguments"] = .object(arguments)
        return try await request("tools/call", params: params, timeout: timeout)
    }

    /// Sends a request and waits for its result. With a timeout, an unanswered request is cancelled.
    public func request(_ method: String, params: [String: JSONValue] = [:], id: RequestID? = nil, timeout: TimeInterval? = nil) async throws -> JSONValue {
        guard !closed else { throw Failure.closed }
        let id = id ?? nextRequestID()
        var params = params
        if let modernMeta {
            params["_meta"] = .object((params["_meta"]?.objectValue ?? [:]).merging(modernMeta) { mine, _ in mine })
        }
        let line = JSONRPCMessage.request(id, method: method, params: .object(params)).encoded()
        let transport = self.transport
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            Task {
                do { try await transport.send(line) } catch { self.resolve(id, .failure(Failure.closed)) }
            }
            if let timeout {
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    await self.expire(id)
                }
            }
        }
    }

    /// Sends a notification.
    public func notify(_ method: String, params: JSONValue? = nil) async throws {
        try await transport.send(JSONRPCMessage.notification(method: method, params: params).encoded())
    }

    /// Cancels a request the client sent; the server sends it no reply.
    public func cancel(_ id: RequestID, reason: String? = nil) async throws {
        var params: [String: JSONValue] = ["requestId": id.value]
        if let reason { params["reason"] = .string(reason) }
        try await notify("notifications/cancelled", params: .object(params))
    }

    /// Closes the connection; waiting requests fail with `closed`.
    public func close() {
        transport.close()
    }

    private func nextRequestID() -> RequestID {
        nextID += 1
        return RequestID(nextID)
    }

    private func resolve(_ id: RequestID, _ outcome: Result<JSONValue, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: outcome)
    }

    private func expire(_ id: RequestID) async {
        guard waiting[id] != nil else { return }
        resolve(id, .failure(Failure.timeout))
        try? await cancel(id, reason: "timed out")
    }

    private func readLoop() async {
        for await line in transport.incoming {
            guard let message = try? JSONRPCMessage(parsing: line) else { continue }
            switch message {
            case .result(let id, let result): resolve(id, .success(result))
            case .error(let id?, let error): resolve(id, .failure(Failure.rpc(error)))
            case .error(nil, _), .notification: sink.yield(message)
            case .request(let id, let method, _):
                try? await transport.send(JSONRPCMessage.error(id, .methodNotFound(method)).encoded())
            }
        }
        closed = true
        for continuation in waiting.values { continuation.resume(throwing: Failure.closed) }
        waiting = [:]
        sink.finish()
    }
}
