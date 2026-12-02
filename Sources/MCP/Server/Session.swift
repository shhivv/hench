import Foundation
import HostKit

/// One connection. A reader takes each line as it arrives: `ping`, cancellation, task methods and subscriptions
/// are handled at once; everything else joins a queue that runs one request at a time, in order.
/// A cancelled request that is still queued is skipped; a running one is told to stop; neither gets a reply.
actor MCPSession {
    enum Reply: Sendable {
        case result(JSONValue)
        case error(JSONRPCError)
        case none
    }

    struct Inbound: Sendable {
        let id: RequestID
        let method: String
        let params: JSONValue?
    }

    private struct Running {
        let flag: CancellationFlag
        let task: Task<Void, Never>
        /// Waits on something other than its own work (a subscription, `tasks/result`); ended when input ends.
        let longLived: Bool
    }

    struct Subscription {
        var tools: Bool
        var taskIDs: Set<String>
        var end: CheckedContinuation<Bool, Never>?
    }

    /// Answered without waiting in the queue.
    private static let immediate: Set<String> = [
        "ping", "server/discover", "logging/setLevel", "tasks/get", "tasks/list", "tasks/cancel", "tasks/update",
        "tasks/result", "subscriptions/listen",
    ]
    private static let longLived: Set<String> = ["tasks/result", "subscriptions/listen"]

    nonisolated let id = UUID().uuidString.lowercased()
    nonisolated let server: MCPServer
    nonisolated let transport: Transport
    nonisolated let peer: PeerInfo?
    nonisolated let lane: SerialLane
    nonisolated let legacyLogLevel = Locked<LogLevel?>(nil)
    private nonisolated let sendChain = Locked<Task<Void, Never>?>(nil)
    private let queue: AsyncStream<Inbound>.Continuation
    private let queued: AsyncStream<Inbound>

    // The legacy handshake; a 2026-07-28 request ignores all of it.
    var legacyVersion: String?
    var legacyClient: Implementation?
    var legacyCapabilities: JSONValue = [:]
    var initialized = false

    private var pending: Set<RequestID> = []
    var cancelled: Set<RequestID> = []
    private var running: [RequestID: Running] = [:]
    var subscriptions: [RequestID: Subscription] = [:]
    var inputEnded = false

    init(server: MCPServer, transport: Transport, peer: PeerInfo?) {
        self.server = server
        self.transport = transport
        self.peer = peer
        lane = server.configuration.serialScope == .server ? server.lane : SerialLane()
        (queued, queue) = AsyncStream<Inbound>.makeStream()
    }

    /// Serves until input ends, every read request has finished, and the replies are written.
    func run() async {
        let worker = Task { await self.drainQueue() }
        for await line in transport.incoming { receive(line) }
        inputEnded = true
        queue.finish()
        await worker.value
        endLongLived()
        while let next = running.values.first { await next.task.value }
        await flushOutput()
        transport.close()
    }

    /// Ends subscriptions with a final result, writes what is queued, and closes the connection.
    func shutdown() async {
        let open = subscriptions
        subscriptions = [:]
        for subscription in open.values { subscription.end?.resume(returning: true) }
        for id in open.keys { await running[id]?.task.value }
        await flushOutput()
        transport.close()
    }

    // MARK: Output

    /// Queues a message. Messages go out in the order they were queued, from any thread.
    nonisolated func emit(_ message: JSONRPCMessage) {
        let data = message.encoded()
        let transport = self.transport
        sendChain.withLock { last in
            let previous = last
            last = Task {
                await previous?.value
                // A failed write means the client is gone; later replies are dropped the same way.
                try? await transport.send(data)
            }
        }
    }

    private func flushOutput() async {
        await sendChain.current?.value
    }

    // MARK: Input

    private func receive(_ line: Data) {
        guard line.contains(where: { $0 != 0x20 && $0 != 0x09 }) else { return }
        let message: JSONRPCMessage
        do {
            message = try JSONRPCMessage(parsing: line)
        } catch {
            emit(.error(nil, error as? JSONRPCError ?? .parseError))
            return
        }
        switch message {
        case .notification(let method, let params):
            if method == "notifications/cancelled" {
                cancel(RequestID(json: params?["requestId"]), reason: params?["reason"]?.stringValue)
            } else if method == "notifications/initialized" {
                initialized = true
            }
        case .request(let id, let method, let params):
            accept(Inbound(id: id, method: method, params: params))
        case .result, .error:
            log.debug("Ignoring a response from an MCP client; this server sends no requests")
        }
    }

    private func accept(_ inbound: Inbound) {
        guard !pending.contains(inbound.id) else {
            emit(.error(inbound.id, .invalidRequest("Request id \(inbound.id) is already in use")))
            return
        }
        pending.insert(inbound.id)
        if runsImmediately(inbound) { launch(inbound) }
        else { queue.yield(inbound) }
    }

    private func runsImmediately(_ inbound: Inbound) -> Bool {
        if Self.immediate.contains(inbound.method) { return true }
        guard inbound.method == "tools/call", let name = inbound.params?["name"]?.stringValue else { return false }
        return server.registry.tool(named: name)?.runsConcurrently == true
    }

    private func drainQueue() async {
        for await inbound in queued {
            if cancelled.contains(inbound.id) {
                forget(inbound.id)
                continue
            }
            await launch(inbound).value
        }
    }

    @discardableResult
    private func launch(_ inbound: Inbound) -> Task<Void, Never> {
        let flag = CancellationFlag()
        let task = Task.detached { [self] in
            let reply = await self.reply(to: inbound, flag: flag)
            await self.finish(inbound.id, reply)
        }
        running[inbound.id] = Running(flag: flag, task: task, longLived: Self.longLived.contains(inbound.method))
        return task
    }

    private func cancel(_ id: RequestID?, reason: String?) {
        // Unknown or already answered: the race the specification tells servers to ignore.
        guard let id, pending.contains(id) else { return }
        cancelled.insert(id)
        if let entry = running[id] {
            entry.flag.set()
            entry.task.cancel()
        }
        subscriptions.removeValue(forKey: id)?.end?.resume(returning: false)
        log.info("MCP request \(id.description, privacy: .public) cancelled: \(reason ?? "no reason", privacy: .public)")
    }

    private func finish(_ id: RequestID, _ reply: Reply) {
        let dropped = cancelled.contains(id)
        forget(id)
        guard !dropped else { return }
        switch reply {
        case .result(let result): emit(.result(id, result))
        case .error(let error): emit(.error(id, error))
        case .none: break
        }
    }

    private func forget(_ id: RequestID) {
        pending.remove(id)
        cancelled.remove(id)
        running[id] = nil
    }

    private func endLongLived() {
        let open = subscriptions
        subscriptions = [:]
        for subscription in open.values { subscription.end?.resume(returning: false) }
        for entry in running.values where entry.longLived {
            entry.flag.set()
            entry.task.cancel()
        }
    }
}
