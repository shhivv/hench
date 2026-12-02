import Foundation
import HostKit
import XCTest
@testable import MCP

final class ClientTests: XCTestCase {
    private func connected(_ fixture: Fixture) -> MCPClient {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let server = fixture.server
        Task { await server.serve(serverEnd) }
        return MCPClient(transport: clientEnd)
    }

    func testRoundTrip() async throws {
        let fixture = Fixture()
        let client = connected(fixture)
        let negotiated = try await client.initialize()
        XCTAssertEqual(negotiated["protocolVersion"], "2025-11-25")
        try await client.ping()
        let tools = try await client.listTools()
        XCTAssertEqual(tools.first?["name"], "echo")
        let echo = try await client.callTool("echo", arguments: ["text": "hi"])
        XCTAssertEqual(echo["structuredContent"]?["text"], "hi")
        let failed = try await client.callTool("fail")
        XCTAssertEqual(failed["isError"], true, "tool errors are results, not throws")
        do {
            _ = try await client.request("resources/list")
            XCTFail("expected an error")
        } catch let MCPClient.Failure.rpc(error) {
            XCTAssertEqual(error.code, -32601)
        }
    }

    func testTimeoutCancelsTheRequestOnTheServer() async throws {
        let fixture = Fixture()
        let client = connected(fixture)
        do {
            _ = try await client.callTool("slow", arguments: ["tag": "t"], timeout: 0.1)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(error as? MCPClient.Failure, .timeout)
        }
        try await fixture.recorder.wait(for: "t:cancelled:true")
    }

    func testClosedConnectionFailsWaitingRequests() async throws {
        let (clientEnd, serverEnd) = InMemoryTransport.pair()
        let client = MCPClient(transport: clientEnd)
        async let answer = client.ping()
        try await Task.sleep(nanoseconds: 20_000_000)
        serverEnd.close()
        do {
            try await answer
            XCTFail("expected closed")
        } catch {
            XCTAssertEqual(error as? MCPClient.Failure, .closed)
        }
        do {
            try await client.ping()
            XCTFail("expected closed")
        } catch {
            XCTAssertEqual(error as? MCPClient.Failure, .closed)
        }
    }

    func testModernClientAndNotifications() async throws {
        let fixture = Fixture()
        let client = connected(fixture)
        await client.useModernProtocol(capabilities: ["extensions": ["io.modelcontextprotocol/tasks": [:]]])
        let discovered = try await client.discover()
        XCTAssertEqual(discovered["supportedVersions"]?[0], "2026-07-28")
        let created = try await client.callTool("longjob")
        XCTAssertEqual(created["resultType"], "task")

        let collected = Task { () -> [JSONRPCMessage] in
            var messages: [JSONRPCMessage] = []
            for await message in client.notifications {
                messages.append(message)
                if messages.count == 2 { break }
            }
            return messages
        }
        _ = try await client.callTool("progress", extra: ["_meta": ["progressToken": 9]])
        let messages = await collected.value
        let methods = messages.compactMap { message -> String? in
            if case .notification(let method, _) = message { return method }
            return nil
        }
        XCTAssertEqual(methods, ["notifications/progress", "notifications/progress"])
    }
}
