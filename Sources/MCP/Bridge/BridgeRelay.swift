import Foundation
import HostKit

/// The bridge's state: the host connection, the requests the host still owes, and the handshake to replay.
actor BridgeRelay {
    /// The parts of a line the relay needs, read without decoding large payloads into `JSONValue`.
    struct Peek {
        var isObject = false
        var id: RequestID?
        var method: String?
        var cancels: RequestID?
        var isResponse: Bool { isObject && method == nil && id != nil }
        var isRequest: Bool { method != nil && id != nil }

        init(_ line: Data) {
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
            isObject = true
            id = RequestID(json: object["id"].map { JSONValue(any: $0) })
            method = object["method"] as? String
            if method == "notifications/cancelled", let params = object["params"] as? [String: Any] {
                cancels = RequestID(json: params["requestId"].map { JSONValue(any: $0) })
            }
        }
    }

    private let client: Transport
    private let socketPath: String
    private let options: MCPBridge.Options
    private let startHost: @Sendable () async throws -> Void

    private var host: FileDescriptorTransport?
    private var generation = 0
    private var everConnected = false
    private var owed: [RequestID] = []
    private var replays: Set<RequestID> = []
    private var initializeLine: Data?
    private var sawInitialized = false
    private var lastFailure: (at: Date, detail: String)?
    private var drained: CheckedContinuation<Void, Never>?

    init(client: Transport, socketPath: String, options: MCPBridge.Options, startHost: @escaping @Sendable () async throws -> Void) {
        self.client = client
        self.socketPath = socketPath
        self.options = options
        self.startHost = startHost
    }

    func run() async {
        await connect(replay: false)
        for await line in client.incoming { await forward(line) }
        // The planner is done: let the host finish what it owes, within a bound, then leave.
        host?.closeWrite()
        await waitForDrain()
        host?.close()
        client.close()
    }

    // MARK: Planner to host

    private func forward(_ line: Data) async {
        let peek = Peek(line)
        if let id = peek.id, peek.isRequest {
            if peek.method == "initialize" {
                initializeLine = line
                sawInitialized = false
            }
            owed.append(id)
        } else if peek.method == "notifications/initialized" {
            sawInitialized = true
        } else if let cancelled = peek.cancels {
            // A cancelled request gets no reply from the host, so none is owed.
            owed.removeAll { $0 == cancelled }
        }
        if host == nil {
            guard peek.isObject else { return await reply(.error(nil, .parseError)) }
            guard let id = peek.id, peek.isRequest else { return }
            await connect(replay: peek.method != "initialize")
            guard host != nil else {
                owed.removeAll { $0 == id }
                return await reply(MCPBridge.unavailable(id, lastFailure?.detail ?? "no connection"))
            }
        }
        guard let host else { return }
        do { try await host.send(line) }
        catch { await hostClosed(generation) }
    }

    // MARK: Host to planner

    private func received(_ line: Data) async {
        let peek = Peek(line)
        if peek.isResponse, let id = peek.id {
            if replays.remove(id) != nil { return }
            owed.removeAll { $0 == id }
        }
        await reply(line)
        if owed.isEmpty { finishDrain() }
    }

    private func hostClosed(_ closedGeneration: Int) async {
        guard closedGeneration == generation, let closing = host else { return }
        host = nil
        closing.close()
        replays = []
        let lost = owed
        owed = []
        if !lost.isEmpty { log.error("The host closed the connection with \(lost.count) requests unanswered") }
        for id in lost { await reply(MCPBridge.disconnected(id)) }
        finishDrain()
    }

    // MARK: Connecting

    /// Connects, starting the host and waiting for it if nothing listens. Leaves `host` nil on failure.
    private func connect(replay: Bool) async {
        guard host == nil else { return }
        if let transport = try? UnixSocketClient.connect(path: socketPath) { return await attach(transport, replay: replay) }
        if let failure = lastFailure, Date().timeIntervalSince(failure.at) < options.restartCooldown { return }
        do {
            try await startHost()
        } catch {
            lastFailure = (Date(), "starting it failed: \(error)")
            log.error("Could not start the host: \(String(describing: error), privacy: .public)")
            return
        }
        let deadline = Date().addingTimeInterval(options.startTimeout)
        var delay = options.initialBackoff
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if let transport = try? UnixSocketClient.connect(path: socketPath) {
                lastFailure = nil
                return await attach(transport, replay: replay)
            }
            delay = min(delay * 2, options.maxBackoff)
        }
        lastFailure = (Date(), "nothing listened on \(socketPath) within \(Int(options.startTimeout)) s of starting it")
    }

    private func attach(_ transport: FileDescriptorTransport, replay: Bool) async {
        generation += 1
        let attached = generation
        host = transport
        Task { [self] in
            for await line in transport.incoming { await self.received(line) }
            await self.hostClosed(attached)
        }
        // A new host connection is a new session: replay the planner's handshake so a legacy client goes on as if
        // nothing happened. The replayed reply is swallowed.
        if replay, everConnected, let initializeLine, let rewritten = Self.withID(initializeLine, RequestID("thirdhand-bridge-reinit-\(attached)")) {
            replays.insert(rewritten.id)
            try? await transport.send(rewritten.line)
            if sawInitialized {
                try? await transport.send(JSONRPCMessage.notification(method: "notifications/initialized", params: nil).encoded())
            }
        }
        everConnected = true
    }

    private static func withID(_ line: Data, _ id: RequestID) -> (id: RequestID, line: Data)? {
        guard case .object(var object)? = try? Wire.decode(line) else { return nil }
        object["id"] = id.value
        return (id, Wire.encode(.object(object)))
    }

    // MARK: Output and draining

    private func reply(_ message: JSONRPCMessage) async { await reply(message.encoded()) }

    private func reply(_ line: Data) async {
        // A failed write means the planner is gone; its input ends too, which ends the relay.
        try? await client.send(line)
    }

    private func waitForDrain() async {
        guard host != nil, !owed.isEmpty else { return }
        let timeout = options.drainTimeout
        await withCheckedContinuation { continuation in
            drained = continuation
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self.finishDrain()
            }
        }
    }

    private func finishDrain() {
        drained?.resume()
        drained = nil
    }
}
