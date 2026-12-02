import Foundation
import HostKit
import XCTest
@testable import MCP

/// A planner on the far side of two pipes, as a spawned stdio server sees it.
final class PipePlanner: @unchecked Sendable {
    let toBridge = Pipe()
    let fromBridge = Pipe()
    let peer: RawPeer

    init() {
        peer = RawPeer(FileDescriptorTransport(
            readFD: fromBridge.fileHandleForReading.fileDescriptor, writeFD: toBridge.fileHandleForWriting.fileDescriptor,
            ownsDescriptors: false, label: "test.planner"))
    }

    /// Runs the bridge on the pipes' other ends.
    func runBridge(socketPath: String, options: MCPBridge.Options = MCPBridge.Options(),
                   startHost: @escaping @Sendable () async throws -> Void) -> Task<Void, Never> {
        let input = toBridge.fileHandleForReading
        let output = fromBridge.fileHandleForWriting
        return Task.detached {
            await MCPBridge.run(stdin: input, stdout: output, socketPath: socketPath, options: options, startHost: startHost)
        }
    }

    /// The planner closes its end of standard input, as a planner that exits does.
    func closeInput() { try? toBridge.fileHandleForWriting.close() }

    /// Lets the planner's reader finish once the bridge is done.
    func finish() { try? fromBridge.fileHandleForWriting.close() }
}

final class BridgeTests: XCTestCase {
    private var socket = TemporarySocket()

    override func setUp() { socket = TemporarySocket() }
    override func tearDown() { socket.cleanUp() }

    private func finished(_ task: Task<Void, Never>, within timeout: TimeInterval) async -> Bool {
        let done = Locked(false)
        Task { await task.value; done.withLock { $0 = true } }
        return await eventually(timeout) { done.current }
    }

    func testRelaysBothWaysAndExitsWhenInputEnds() async throws {
        let host = SocketHost(path: socket.path)
        try host.listen()
        defer { host.stop() }
        let planner = PipePlanner()
        defer { planner.finish() }
        let bridge = planner.runBridge(socketPath: socket.path, startHost: host.starter())

        let negotiated = try await planner.peer.initialize("2025-06-18")
        XCTAssertEqual(negotiated["serverInfo"]?["name"], "socket-host")
        try await planner.peer.request(1, "tools/call", ["name": "echo", "arguments": ["text": "through"]])
        let echo = try await planner.peer.result(1)
        XCTAssertEqual(echo["content"]?[0]?["text"], #"{"path":"a/b","text":"through"}"#)
        try await planner.peer.request(2, "tools/call", ["name": "progress", "_meta": ["progressToken": "p"]])
        _ = try await planner.peer.result(2)
        let progress = try await planner.peer.notification("notifications/progress")
        XCTAssertEqual(progress["params"]?["progressToken"], "p")
        try await planner.peer.sendRaw("not json")
        let parseError = try await planner.peer.inbox.wait("parse error") { $0["error"]?["code"] == -32700 }
        XCTAssertEqual(parseError["id"], .null)

        planner.closeInput()
        let exited = await finished(bridge, within: 3)
        XCTAssertTrue(exited)
        XCTAssertEqual(host.starts.current, 0, "the host was already running")
    }

    func testStartsTheHostAndWaitsForItsSocket() async throws {
        let host = SocketHost(path: socket.path)
        defer { host.stop() }
        let planner = PipePlanner()
        defer { planner.finish() }
        // The host takes a moment to listen, as an app launching would.
        let bridge = planner.runBridge(socketPath: socket.path, startHost: host.starter(delay: 0.3))

        let negotiated = try await planner.peer.initialize("2025-11-25")
        XCTAssertEqual(negotiated["protocolVersion"], "2025-11-25")
        XCTAssertEqual(host.starts.current, 1)
        planner.closeInput()
        let exited = await finished(bridge, within: 3)
        XCTAssertTrue(exited)
    }

    func testAFailedStartAnswersRequestsAtOnce() async throws {
        let starts = Locked(0)
        let planner = PipePlanner()
        defer { planner.finish() }
        let bridge = planner.runBridge(socketPath: socket.path) {
            starts.withLock { $0 += 1 }
            throw HostError(.targetUnavailable, "no app")
        }
        let began = Date()
        try await planner.peer.request(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:]])
        let failure = try await planner.peer.reply(1)
        XCTAssertEqual(failure["error"]?["code"], -32603)
        XCTAssertEqual(failure["error"]?["data"]?["reason"], "host_unavailable")
        XCTAssertTrue(failure["error"]?["message"]?.stringValue?.contains("could not be started") == true)
        try await planner.peer.request(2, "ping")
        let again = try await planner.peer.reply(2)
        XCTAssertEqual(again["error"]?["data"]?["reason"], "host_unavailable")
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(starts.current, 1, "no restart storm within the cooldown")
        // Notifications need no answer and get none.
        try await planner.peer.notify("notifications/initialized")
        planner.closeInput()
        let exited = await finished(bridge, within: 3)
        XCTAssertTrue(exited)
        let messages = await planner.peer.inbox.messages
        XCTAssertEqual(messages.count, 2)
    }

    func testGivesUpWhenTheHostNeverListens() async throws {
        var options = MCPBridge.Options()
        options.startTimeout = 0.3
        let planner = PipePlanner()
        defer { planner.finish() }
        let began = Date()
        let bridge = planner.runBridge(socketPath: socket.path, options: options) {}
        try await planner.peer.request(1, "tools/list")
        let failure = try await planner.peer.reply(1)
        XCTAssertEqual(failure["error"]?["data"]?["reason"], "host_unavailable")
        XCTAssertTrue(failure["error"]?["message"]?.stringValue?.contains("nothing listened") == true, Wire.text(failure))
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        planner.closeInput()
        let exited = await finished(bridge, within: 3)
        XCTAssertTrue(exited)
    }

    func testHostLossFailsInFlightRequestsThenReconnects() async throws {
        let host = SocketHost(path: socket.path)
        try host.listen()
        defer { host.stop() }
        let planner = PipePlanner()
        defer { planner.finish() }
        let bridge = planner.runBridge(socketPath: socket.path, startHost: host.starter())
        _ = try await planner.peer.initialize("2025-06-18")

        try await planner.peer.request(1, "tools/call", ["name": "slow", "arguments": ["tag": "lost"]])
        try await host.recorder.wait(for: "lost:start")
        host.stop()
        let lost = try await planner.peer.reply(1)
        XCTAssertEqual(lost["error"]?["code"], -32603)
        XCTAssertEqual(lost["error"]?["data"]?["reason"], "host_disconnected")
        await host.gate.release()

        // The next request starts the host again; the bridge replays initialize and hides its reply.
        try await planner.peer.request(2, "tools/call", ["name": "echo", "arguments": ["text": "again"]])
        let again = try await planner.peer.result(2)
        XCTAssertEqual(again["structuredContent"]?["text"], "again")
        XCTAssertEqual(host.starts.current, 1)
        let replies = await planner.peer.inbox.messages.compactMap { $0["id"] }
        XCTAssertEqual(replies, ["init", 1, 2], "exactly one reply per planner request")

        planner.closeInput()
        let exited = await finished(bridge, within: 3)
        XCTAssertTrue(exited)
    }

    func testOwedRepliesAreDeliveredAfterInputEnds() async throws {
        let host = SocketHost(path: socket.path)
        try host.listen()
        defer { host.stop() }
        let planner = PipePlanner()
        defer { planner.finish() }
        let bridge = planner.runBridge(socketPath: socket.path, startHost: host.starter())
        try await planner.peer.request(1, "tools/call", ["name": "slow", "arguments": ["tag": "owed"]])
        try await host.recorder.wait(for: "owed:start")
        planner.closeInput()
        try await Task.sleep(nanoseconds: 100_000_000)
        await host.gate.release()
        let result = try await planner.peer.result(1)
        XCTAssertEqual(result["structuredContent"], ["tag": "owed"])
        let exited = await finished(bridge, within: 3)
        XCTAssertTrue(exited)
    }

    func testCancellationPassesThroughAndIsNotOwed() async throws {
        let host = SocketHost(path: socket.path)
        try host.listen()
        defer { host.stop() }
        let planner = PipePlanner()
        defer { planner.finish() }
        let bridge = planner.runBridge(socketPath: socket.path, startHost: host.starter())
        try await planner.peer.request(1, "tools/call", ["name": "slow", "arguments": ["tag": "x"]])
        try await host.recorder.wait(for: "x:start")
        try await planner.peer.cancel(1)
        try await host.recorder.wait(for: "x:cancelled:true")
        // With nothing owed, the bridge leaves as soon as input ends.
        planner.closeInput()
        let exited = await finished(bridge, within: 2)
        XCTAssertTrue(exited)
        let answered = await planner.peer.hasReply(1)
        XCTAssertFalse(answered)
    }
}
