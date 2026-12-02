import Foundation
import HostKit
import XCTest
@testable import MCP

/// A socket path in its own temporary directory, which the server creates and `cleanUp` removes.
struct TemporarySocket {
    let directory: String
    let path: String

    init(_ name: String = "mcp.sock") {
        directory = (NSTemporaryDirectory() as NSString).appendingPathComponent("mcp-\(UUID().uuidString.prefix(8).lowercased())")
        path = (directory as NSString).appendingPathComponent(name)
    }

    func cleanUp() { try? FileManager.default.removeItem(atPath: directory) }
}

/// True when the transport's input ends within the timeout.
func inputEnds(_ transport: Transport, within timeout: TimeInterval) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        group.addTask {
            for await _ in transport.incoming {}
            return !Task.isCancelled
        }
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            return false
        }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
    }
}

/// Polls until `condition` holds or the timeout passes.
func eventually(_ timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return await condition()
}

/// The credentials the kernel reports for this test process, read through a real socket connection.
func ownPeerInfo() async throws -> PeerInfo {
    let socket = TemporarySocket()
    defer { socket.cleanUp() }
    let seen = Locked<PeerInfo?>(nil)
    let server = UnixSocketServer(path: socket.path) { transport, peer in
        seen.withLock { $0 = peer }
        transport.close()
    }
    try server.start()
    defer { server.stop() }
    let client = try UnixSocketClient.connect(path: socket.path)
    defer { client.close() }
    _ = await eventually { seen.current != nil }
    return try XCTUnwrap(seen.current)
}

/// A host for bridge tests: an MCP server with the test tools that listens on a socket on demand.
final class SocketHost: @unchecked Sendable {
    let server: MCPServer
    let gate = Gate()
    let recorder = Recorder()
    let path: String
    private let listener = Locked<UnixSocketServer?>(nil)
    let starts = Locked(0)

    init(path: String) {
        self.path = path
        server = MCPServer(configuration: .init(name: "socket-host", version: "1"))
        Fixture.registerTools(server.registry, gate: gate, recorder: recorder)
    }

    func listen() throws {
        let socket = try server.listen(on: path)
        listener.withLock { $0 = socket }
    }

    /// Stops listening and drops every connection, as a host that quits would.
    func stop() {
        let socket = listener.withLock { current -> UnixSocketServer? in
            defer { current = nil }
            return current
        }
        socket?.stop()
    }

    /// A `startHost` that counts its calls and starts listening, after `delay` if given.
    func starter(delay: TimeInterval = 0) -> @Sendable () async throws -> Void {
        { [self] in
            starts.withLock { $0 += 1 }
            if delay == 0 { return try listen() }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                try? self.listen()
            }
        }
    }
}
