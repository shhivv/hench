import Foundation
import HostEngine
import HostKit
import MCP
import XCTest
@testable import HenchSDK

/// A planner that disconnects keeps what it did, but no window it parked stays out of the user's sight.
final class SessionEndTests: XCTestCase {
    final class Undone: @unchecked Sendable {
        private let lock = NSLock()
        private var kinds: [String] = []
        func add(_ kind: String) { lock.withLock { kinds.append(kind) } }
        var all: [String] { lock.withLock { kinds } }
    }

    func testADisconnectPutsParkedWindowsBackAndKeepsTheRest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("session-end-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let host = ActionHost(options: .init(supportDirectory: root, loadSettings: false, startKillSwitch: false, persistTasks: false))
        let undone = Undone()
        host.undo.register(.unpark) { _, _ in undone.add("unpark") }
        host.undo.register(.quitApp) { _, _ in undone.add("quit") }
        let sdk = HenchServer(host: host)
        // Stands in for a step that parked a window of an app it launched, in the caller's own session.
        sdk.server.registry.register(MCPTool(name: "test_park")) { _, request in
            let ledger = host.sessions.ledger(for: request.session.sessionID)
            ledger.record(LedgerEntry(kind: .appLaunched, subject: [:], undo: .quitApp(pid: 1, bundleID: "x"), cleanupByDefault: true))
            ledger.record(LedgerEntry(kind: .windowParked, subject: [:], undo: .unpark(pid: 1, windowID: 2), cleanupByDefault: true))
            return ToolOutput(structured: ["ok": true])
        }

        let (client, serverEnd) = InMemoryTransport.pair()
        let serving = Task { await sdk.server.serve(serverEnd) }
        func send(_ message: JSONValue) async throws { try await client.send(Data(message.jsonString().utf8)) }
        try await send(["jsonrpc": "2.0", "id": 1, "method": "initialize",
                        "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "0"]]])
        try await send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        try await send(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "test_park", "arguments": [:]]])
        var answered = false
        for await line in client.incoming {
            let message = try JSONDecoder().decode(JSONValue.self, from: line)
            if message["id"] == 2 { XCTAssertEqual(message["result"]?["structuredContent"]?["ok"], true); answered = true; break }
        }
        XCTAssertTrue(answered)
        XCTAssertEqual(undone.all, [], "nothing is undone while the planner is connected")

        client.closeWrite()
        await serving.value
        XCTAssertEqual(undone.all, ["unpark"], "the window goes back; the app the planner launched stays")
    }
}
