import Foundation
import HostKit
import XCTest
@testable import MCP

final class SocketTests: XCTestCase {
    private var socket = TemporarySocket()

    override func setUp() { socket = TemporarySocket() }
    override func tearDown() { socket.cleanUp() }

    func testTwoClientsAtOnceOverTheSocket() async throws {
        let gate = Gate()
        let recorder = Recorder()
        let server = MCPServer(configuration: .init(name: "socket-host", version: "1"))
        Fixture.registerTools(server.registry, gate: gate, recorder: recorder)
        let listener = try server.listen(on: socket.path)
        defer { listener.stop() }

        let a = try MCPClient.connect(socketPath: socket.path)
        let b = try MCPClient.connect(socketPath: socket.path)
        let negotiatedA = try await a.initialize(protocolVersion: "2025-06-18")
        let negotiatedB = try await b.initialize(protocolVersion: "2025-11-25")
        XCTAssertEqual(negotiatedA["protocolVersion"], "2025-06-18")
        XCTAssertEqual(negotiatedB["protocolVersion"], "2025-11-25")
        let connected = await eventually { server.sessionCount == 2 }
        XCTAssertTrue(connected)

        async let slow = a.callTool("slow", arguments: ["tag": "a"])
        try await recorder.wait(for: "a:start")
        // B is answered while A's tool runs: ping and a concurrent read-only tool do not wait.
        try await b.ping(timeout: 2)
        let peek = try await b.callTool("peek", timeout: 2)
        XCTAssertEqual(peek["structuredContent"], ["peeked": true])
        // A serial tool from B waits for A's turn to end.
        async let echo = b.callTool("echo", arguments: ["text": "b"])
        try await Task.sleep(nanoseconds: 50_000_000)
        let early = await recorder.events
        XCTAssertEqual(early, ["a:start", "peek"])
        await gate.release()
        let (slowResult, echoResult) = try await (slow, echo)
        XCTAssertEqual(slowResult["structuredContent"], ["tag": "a"])
        XCTAssertEqual(echoResult["structuredContent"]?["text"], "b")

        let tools = try await b.listTools()
        XCTAssertEqual(tools.count, server.registry.tools.count)
        await a.close()
        await b.close()
        let closed = await eventually { server.sessionCount == 0 }
        XCTAssertTrue(closed, "sessions end when their clients leave")
    }

    func testSocketAndDirectoryArePrivate() throws {
        let server = UnixSocketServer(path: socket.path) { transport, _ in transport.close() }
        try server.start()
        defer { server.stop() }
        var info = stat()
        XCTAssertEqual(lstat(socket.directory, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertEqual(info.st_uid, geteuid())
        XCTAssertEqual(lstat(socket.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    func testLooseDirectoryIsTightened() throws {
        try FileManager.default.createDirectory(atPath: socket.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let server = UnixSocketServer(path: socket.path) { transport, _ in transport.close() }
        try server.start()
        defer { server.stop() }
        var info = stat()
        XCTAssertEqual(lstat(socket.directory, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
    }

    func testStaleSocketIsReplaced() async throws {
        try FileManager.default.createDirectory(atPath: socket.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // A socket file nobody listens on, as a crashed host leaves behind.
        let stale = try UnixSocket.makeSocket()
        try UnixSocket.bind(stale, socket.path)
        Darwin.close(stale)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket.path))

        let server = MCPServer(configuration: .init(name: "h", version: "1"))
        let listener = try server.listen(on: socket.path)
        defer { listener.stop() }
        let client = try MCPClient.connect(socketPath: socket.path)
        try await client.ping(timeout: 2)
        await client.close()
    }

    func testLiveSocketIsNotTaken() async throws {
        let server = MCPServer(configuration: .init(name: "h", version: "1"))
        let first = try server.listen(on: socket.path)
        defer { first.stop() }
        XCTAssertThrowsError(try server.listen(on: socket.path)) { error in
            guard case TransportError.addressInUse = error else { return XCTFail("expected addressInUse, got \(error)") }
        }
        let client = try MCPClient.connect(socketPath: socket.path)
        try await client.ping(timeout: 2)
        await client.close()
    }

    func testOtherFilesAtThePathAreLeftAlone() throws {
        try FileManager.default.createDirectory(atPath: socket.directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(FileManager.default.createFile(atPath: socket.path, contents: Data("keep".utf8)))
        let server = UnixSocketServer(path: socket.path) { transport, _ in transport.close() }
        XCTAssertThrowsError(try server.start()) { error in
            guard case TransportError.notASocket = error else { return XCTFail("expected notASocket, got \(error)") }
        }
        XCTAssertEqual(FileManager.default.contents(atPath: socket.path), Data("keep".utf8))
    }

    func testStopRemovesTheSocketAndClosesConnections() async throws {
        let server = MCPServer(configuration: .init(name: "h", version: "1"))
        let listener = try server.listen(on: socket.path)
        let client = try UnixSocketClient.connect(path: socket.path)
        let connected = await eventually { server.sessionCount == 1 }
        XCTAssertTrue(connected)
        listener.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socket.path))
        let ended = await inputEnds(client, within: 2)
        XCTAssertTrue(ended, "the client sees the connection close")
        XCTAssertThrowsError(try UnixSocketClient.connect(path: socket.path))
    }

    func testOverlongPathIsRefused() {
        let long = socket.directory + "/" + String(repeating: "x", count: 120)
        XCTAssertThrowsError(try UnixSocketClient.connect(path: long)) { error in
            guard case TransportError.pathTooLong = error else { return XCTFail("expected pathTooLong, got \(error)") }
        }
    }

    func testLongLinesAndSplitWritesArriveWhole() async throws {
        let server = MCPServer(configuration: .init(name: "h", version: "1"))
        server.registry.register(MCPTool(name: "size", inputSchema: ["type": "object", "properties": ["blob": ["type": "string"]]])) { arguments, _ in
            ToolOutput(structured: ["length": .number(Double(try arguments.string("blob").count))])
        }
        let listener = try server.listen(on: socket.path)
        defer { listener.stop() }
        let client = try MCPClient.connect(socketPath: socket.path)
        let blob = String(repeating: "a", count: 3_000_000)
        let result = try await client.callTool("size", arguments: ["blob": .string(blob)], timeout: 10)
        XCTAssertEqual(result["structuredContent"], ["length": 3_000_000])
        await client.close()
    }
}
