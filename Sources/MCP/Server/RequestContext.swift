import Foundation
import HostKit

/// Who is calling: the connection, the protocol revision the request used, and the client.
public struct SessionInfo: Sendable {
    /// The connection's id. Under 2026-07-28 a connection is not a conversation; use it only for bookkeeping.
    public let sessionID: String
    public let era: ProtocolEra
    /// From `initialize` (legacy) or the request's own `_meta` (modern).
    public let client: Implementation?
    public let clientCapabilities: JSONValue
    /// The process on the other end of a Unix socket; nil for stdio and in-memory transports.
    public let peer: PeerInfo?

    public init(sessionID: String, era: ProtocolEra, client: Implementation?, clientCapabilities: JSONValue = [:], peer: PeerInfo? = nil) {
        self.sessionID = sessionID
        self.era = era
        self.client = client
        self.clientCapabilities = clientCapabilities
        self.peer = peer
    }

    /// The protocol revision of the request.
    public var protocolVersion: String { era.version }
}

/// Where a context's notifications go and which of them the client asked for.
struct ContextSink: Sendable {
    var send: @Sendable (JSONRPCMessage) -> Void
    var progressToken: JSONValue?
    var logThreshold: @Sendable () -> LogLevel?
    /// Set for task work under 2025-11-25, which tags every task-related message.
    var relatedTask: String?

    static let silent = ContextSink(send: { _ in }, progressToken: nil, logThreshold: { nil }, relatedTask: nil)
}

/// A cancellation flag shared between the server and a request's work.
final class CancellationFlag: Sendable {
    private let state = Locked(false)
    var isSet: Bool { state.current }
    func set() { state.withLock { $0 = true } }
}

/// Everything a tool handler can do besides return: notice cancellation, report progress, log, and,
/// inside a task, ask the client for input.
public final class RequestContext: @unchecked Sendable {
    /// The `tools/call` request's id; nil inside a task, whose request was answered when the task was created.
    public let requestID: RequestID?
    public let session: SessionInfo
    /// The task this work belongs to, if it runs as one.
    public let taskID: String?

    private let flag: CancellationFlag
    private let sink: ContextSink
    private let inputRequester: (@Sendable ([String: JSONValue]) async throws -> [String: JSONValue])?
    private struct Progress { var finished = false; var last: Double? }
    private let progressState = Locked(Progress())

    init(requestID: RequestID?, session: SessionInfo, taskID: String? = nil, flag: CancellationFlag = CancellationFlag(),
         sink: ContextSink = .silent,
         inputRequester: (@Sendable ([String: JSONValue]) async throws -> [String: JSONValue])? = nil) {
        self.requestID = requestID
        self.session = session
        self.taskID = taskID
        self.flag = flag
        self.sink = sink
        self.inputRequester = inputRequester
    }

    /// A context for calling a handler outside any connection (tests, the host's own task runner).
    public static func detached(session: SessionInfo) -> RequestContext { RequestContext(requestID: nil, session: session) }

    /// True once the client cancelled the request or task. The work's Swift task is cancelled too.
    public var isCancelled: Bool { flag.isSet || Task.isCancelled }

    /// Throws `CancellationError` once cancelled.
    public func checkCancellation() throws {
        if isCancelled { throw CancellationError() }
    }

    /// Reports progress when the client sent a progress token. Values that do not increase are dropped.
    public func progress(_ progress: Double, total: Double? = nil, message: String? = nil) {
        guard let token = sink.progressToken, !isCancelled else { return }
        let accepted = progressState.withLock { state -> Bool in
            guard !state.finished, state.last.map({ progress > $0 }) ?? true else { return false }
            state.last = progress
            return true
        }
        guard accepted else { return }
        var params: [String: JSONValue] = ["progressToken": token, "progress": .number(progress)]
        if let total { params["total"] = .number(total) }
        if let message { params["message"] = .string(message) }
        send("notifications/progress", params)
    }

    /// Sends a log message when the client asked for this level (deprecated in 2026-07-28, still served).
    /// Never log secrets or screen contents here.
    public func log(_ level: LogLevel, _ data: JSONValue, logger: String? = nil) {
        guard let threshold = sink.logThreshold(), level >= threshold, !progressState.current.finished else { return }
        var params: [String: JSONValue] = ["level": .string(level.rawValue), "data": data]
        if let logger { params["logger"] = .string(logger) }
        send("notifications/message", params)
    }

    /// Inside a task: moves it to `input_required`, shows the client these requests (keyed, each key used once
    /// per task), and waits for the answers. Throws `invalid_arguments` outside a task.
    public func requestInput(_ requests: [String: JSONValue]) async throws -> [String: JSONValue] {
        guard let inputRequester else { throw HostError.invalidArguments("Only work running as a task can ask for input") }
        return try await inputRequester(requests)
    }

    /// Stops further notifications, which must not follow the response.
    func finish() { progressState.withLock { $0.finished = true } }

    private func send(_ method: String, _ params: [String: JSONValue]) {
        var params = params
        if let task = sink.relatedTask { params["_meta"] = [MCPProtocol.Meta.relatedTask: ["taskId": .string(task)]] }
        sink.send(.notification(method: method, params: .object(params)))
    }
}
