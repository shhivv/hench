import Foundation
import HostKit
import XCTest
@testable import MCP

/// arc-cua's own benchmark client (`benchmarks/mcp_client.py`), unchanged, against this server. The client
/// spawns a command and speaks stdio to it; `nc -U <socket>` stands in for the stdio process, so the test needs
/// no extra executable. Set `ARC_CUA_DIR` when arc-cua is not at ~/Desktop/code/arc-cua.
final class ArcCompatibilityTests: XCTestCase {
    private static let driver = """
    import json, sys
    sys.path.insert(0, sys.argv[1])
    from mcp_client import MCPClient, MCPError
    client = MCPClient(["nc", "-U", sys.argv[2]])
    try:
        listed, _ = client.request("tools/list", {})
        echo, size, _ = client.call("echo", text="h\\u00e9llo")
        shot, _, _ = client.call("shot")
        try:
            client.call("fail")
            failed = None
        except MCPError as error:
            failed = str(error)
        ping, _ = client.request("ping", {})
    finally:
        client.close()
    print(json.dumps({"tools": [tool["name"] for tool in listed["tools"]], "echo": echo, "shot": shot, "failed": failed, "ping": ping}))
    """

    private var sockets: [TemporarySocket] = []

    override func tearDown() { sockets.forEach { $0.cleanUp() } }

    private func newSocket() -> TemporarySocket {
        let socket = TemporarySocket()
        sockets.append(socket)
        return socket
    }

    private func arcBenchmarks() throws -> String {
        let root = ProcessInfo.processInfo.environment["ARC_CUA_DIR"] ?? NSHomeDirectory() + "/Desktop/code/arc-cua"
        let benchmarks = root + "/benchmarks"
        guard FileManager.default.fileExists(atPath: benchmarks + "/mcp_client.py") else {
            throw XCTSkip("arc-cua's benchmarks/mcp_client.py is not at \(benchmarks)")
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), FileManager.default.isExecutableFile(atPath: "/usr/bin/nc") else {
            throw XCTSkip("python3 or nc is missing")
        }
        return benchmarks
    }

    /// Runs arc's client against a socket; returns what the driver printed.
    private func runArcClient(socketPath: String) async throws -> JSONValue {
        let benchmarks = try arcBenchmarks()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        // -B keeps Python from writing bytecode into arc-cua's tree; -I ignores the environment's Python paths.
        process.arguments = ["-B", "-I", "-c", Self.driver, benchmarks, socketPath]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let exited = await eventually(30) { !process.isRunning }
        if !exited {
            process.terminate()
            process.waitUntilExit()
        }
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(exited, "arc's client did not finish")
        XCTAssertEqual(process.terminationStatus, 0, complaint)
        return try Wire.decode(printed)
    }

    private func assertArcSawTheServer(_ report: JSONValue, _ server: MCPServer, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(report["tools"]?.arrayValue?.compactMap(\.stringValue), server.registry.tools.map(\.name), file: file, line: line)
        XCTAssertEqual(report["echo"], ["text": "héllo", "path": "a/b"], file: file, line: line)
        XCTAssertEqual(report["shot"], ["width": 1, "scale": 2.5], file: file, line: line)
        XCTAssertEqual(report["failed"], "fail: Accessibility permission is missing", file: file, line: line)
        XCTAssertEqual(report["ping"], [:], file: file, line: line)
    }

    private func makeServer() -> MCPServer {
        let server = MCPServer(configuration: .init(name: "third-hand-host", version: "1"))
        Fixture.registerTools(server.registry, gate: Gate(), recorder: Recorder())
        return server
    }

    func testArcBenchmarkClientAgainstTheHostSocket() async throws {
        _ = try arcBenchmarks()
        let host = newSocket()
        let server = makeServer()
        let listener = try server.listen(on: host.path)
        defer { listener.stop() }
        let report = try await runArcClient(socketPath: host.path)
        assertArcSawTheServer(report, server)
    }

    /// arc's client → nc → a socket whose connections are relayed by the bridge → the host's socket.
    func testArcBenchmarkClientThroughTheBridge() async throws {
        _ = try arcBenchmarks()
        let host = newSocket()
        let front = newSocket()
        let server = makeServer()
        let listener = try server.listen(on: host.path)
        defer { listener.stop() }
        let relays = Locked(0)
        let bridgeFront = UnixSocketServer(path: front.path) { transport, _ in
            relays.withLock { $0 += 1 }
            Task { await MCPBridge.relay(client: transport, socketPath: host.path) {} }
        }
        try bridgeFront.start()
        defer { bridgeFront.stop() }
        let report = try await runArcClient(socketPath: front.path)
        assertArcSawTheServer(report, server)
        XCTAssertEqual(relays.current, 1)
    }

    /// The same sequence in Swift, byte for byte as Python's `json.dumps` writes it (spaced separators,
    /// non-ASCII escaped), checked the way `mcp_client.py` reads the replies.
    func testArcSequenceReplica() async throws {
        let host = newSocket()
        let server = makeServer()
        let listener = try server.listen(on: host.path)
        defer { listener.stop() }
        let peer = RawPeer(try UnixSocketClient.connect(path: host.path))
        try await peer.sendRaw(#"{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "arc-driver-bench", "version": "0"}}}"#)
        let initialized = try await peer.result(1)
        XCTAssertEqual(initialized["protocolVersion"], "2025-06-18")
        try await peer.sendRaw(#"{"jsonrpc": "2.0", "method": "notifications/initialized"}"#)
        try await peer.sendRaw(#"{"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}}"#)
        let listed = try await peer.result(2)
        XCTAssertEqual(listed["tools"]?.arrayValue?.count, server.registry.tools.count)
        try await peer.sendRaw(#"{"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "echo", "arguments": {"text": "héllo"}}}"#)
        let echo = try await peer.result(3)
        XCTAssertNil(echo["isError"])
        XCTAssertEqual(echo["structuredContent"], ["text": "héllo", "path": "a/b"])
        try await peer.sendRaw(#"{"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "fail", "arguments": {}}}"#)
        let failed = try await peer.result(4)
        XCTAssertEqual(failed["isError"], true)
        let text = failed["content"]?.arrayValue?.compactMap { $0["text"]?.stringValue }.joined(separator: " ")
        XCTAssertEqual(text, "Accessibility permission is missing")
        let messages = await peer.inbox.messages
        XCTAssertEqual(messages.compactMap { $0["id"] }, [1, 2, 3, 4], "one reply per request, in order, nothing else")
        peer.transport.close()
    }
}
