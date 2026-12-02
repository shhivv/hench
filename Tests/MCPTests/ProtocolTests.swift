import Foundation
import HostKit
import XCTest
@testable import MCP

final class ProtocolTests: XCTestCase {
    func testMessagesKeepNumericAndStringIDsApart() throws {
        let numeric = try JSONRPCMessage(parsing: Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8))
        let text = try JSONRPCMessage(parsing: Data(#"{"jsonrpc":"2.0","id":"1","method":"ping"}"#.utf8))
        guard case .request(let a, _, _) = numeric, case .request(let b, _, _) = text else { return XCTFail("not requests") }
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(String(decoding: numeric.encoded(), as: UTF8.self), #"{"id":1,"jsonrpc":"2.0","method":"ping"}"#)
        // A null id is a notification, as arc-cua treats it.
        guard case .notification = try JSONRPCMessage(parsing: Data(#"{"jsonrpc":"2.0","id":null,"method":"x"}"#.utf8)) else {
            return XCTFail("null id should be a notification")
        }
        XCTAssertThrowsError(try JSONRPCMessage(parsing: Data("nope".utf8))) { XCTAssertEqual($0 as? JSONRPCError, .parseError) }
    }

    func testInitializeEchoesSupportedLegacyVersions() async throws {
        let fixture = Fixture()
        let result = try await fixture.peer.initialize("2025-06-18")
        XCTAssertEqual(result["protocolVersion"], "2025-06-18")
        XCTAssertEqual(result["serverInfo"]?["name"], "test-host")
        XCTAssertEqual(result["instructions"], "Test instructions")
        XCTAssertEqual(result["capabilities"]?["tools"], ["listChanged": true])
        XCTAssertNil(result["capabilities"]?["tasks"], "2025-06-18 has no tasks")
        XCTAssertNil(result["resultType"], "legacy results stay as they were")

        let newer = fixture.connect()
        let negotiated = try await newer.initialize("2025-11-25")
        XCTAssertEqual(negotiated["protocolVersion"], "2025-11-25")
        XCTAssertEqual(negotiated["capabilities"]?["tasks"]?["requests"]?["tools"]?["call"], [:])
    }

    func testInitializeOffersNewestLegacyVersionForUnknownOnes() async throws {
        let fixture = Fixture()
        for (index, requested) in ["2024-11-05", "2099-01-01", "2026-07-28"].enumerated() {
            try await fixture.peer.request(.number(Double(index)), "initialize", ["protocolVersion": .string(requested), "capabilities": [:]])
            let result = try await fixture.peer.result(.number(Double(index)))
            XCTAssertEqual(result["protocolVersion"], "2025-11-25", "for \(requested)")
        }
    }

    func testDiscoverListsVersionsCapabilitiesAndCachingHints() async throws {
        let fixture = Fixture()
        try await fixture.peer.request(1, "server/discover", ["_meta": modernMeta()])
        let result = try await fixture.peer.result(1)
        XCTAssertEqual(result["resultType"], "complete")
        XCTAssertEqual(result["supportedVersions"], ["2026-07-28", "2025-11-25", "2025-06-18"])
        XCTAssertEqual(result["capabilities"]?["extensions"]?["io.modelcontextprotocol/tasks"], [:])
        XCTAssertEqual(result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"], "test-host")
        XCTAssertEqual(result["cacheScope"], "public")
        XCTAssertNotNil(result["ttlMs"]?.intValue)

        // A dual-era client may probe with no metadata at all; it still gets a modern answer.
        try await fixture.peer.request(2, "server/discover")
        let value1 = try await fixture.peer.result(2)["resultType"]
        XCTAssertEqual(value1, "complete")
    }

    func testModernRequestsAreCheckedAndDecorated() async throws {
        let fixture = Fixture()
        try await fixture.peer.request(1, "tools/list", ["_meta": modernMeta(version: "1900-01-01")])
        let unsupported = try await fixture.peer.reply(1)["error"]
        XCTAssertEqual(unsupported?["code"], -32022)
        XCTAssertEqual(unsupported?["data"]?["requested"], "1900-01-01")
        XCTAssertEqual(unsupported?["data"]?["supported"]?[0], "2026-07-28")

        try await fixture.peer.request(2, "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]])
        let value2 = try await fixture.peer.reply(2)["error"]?["code"]
        XCTAssertEqual(value2, -32602, "clientCapabilities is required")

        try await fixture.peer.request(3, "tools/list", ["_meta": modernMeta()])
        let list = try await fixture.peer.result(3)
        XCTAssertEqual(list["resultType"], "complete")
        XCTAssertEqual(list["ttlMs"], 0)
        XCTAssertEqual(list["cacheScope"], "public")
        XCTAssertEqual(list["_meta"]?["io.modelcontextprotocol/serverInfo"]?["version"], "1.0")

        // Removed in 2026-07-28.
        try await fixture.peer.request(4, "logging/setLevel", ["level": "info", "_meta": modernMeta()])
        let value3 = try await fixture.peer.reply(4)["error"]?["code"]
        XCTAssertEqual(value3, -32601)
    }

    func testToolsListIsOrderedAndShowsTaskSupportOnlyTo20251125() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize("2025-06-18")
        try await fixture.peer.request(1, "tools/list")
        let tools = try await fixture.peer.result(1)["tools"]?.arrayValue ?? []
        XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue }, fixture.server.registry.tools.map(\.name))
        XCTAssertEqual(tools.first?["annotations"], ["readOnlyHint": true])
        XCTAssertNil(tools.first { $0["name"] == "slow" }?["execution"])

        let newer = fixture.connect()
        _ = try await newer.initialize("2025-11-25")
        try await newer.request(1, "tools/list")
        let newerTools = try await newer.result(1)["tools"]?.arrayValue ?? []
        XCTAssertEqual(newerTools.first { $0["name"] == "slow" }?["execution"], ["taskSupport": "optional"])
        XCTAssertNil(newerTools.first { $0["name"] == "echo" }?["execution"], "forbidden is the default and left out")

        try await newer.request(2, "tools/list", ["cursor": "made-up"])
        let value4 = try await newer.reply(2)["error"]?["code"]
        XCTAssertEqual(value4, -32602)
    }

    func testParseErrorGetsArcsReply() async throws {
        let fixture = Fixture()
        try await fixture.peer.sendRaw("this is not json")
        let reply = try await fixture.peer.inbox.wait("parse error") { $0["error"] != nil }
        XCTAssertEqual(reply, ["jsonrpc": "2.0", "id": nil, "error": ["code": -32700, "message": "Parse error"]])
        // The connection survives it.
        try await fixture.peer.request(1, "ping")
        let value5 = try await fixture.peer.result(1)
        XCTAssertEqual(value5, [:])
    }

    func testUnknownMethodsAndNotifications() async throws {
        let fixture = Fixture()
        try await fixture.peer.notify("notifications/whatever")
        try await fixture.peer.request(1, "resources/list")
        let reply = try await fixture.peer.reply(1)
        XCTAssertEqual(reply["error"], ["code": -32601, "message": "Unknown method resources/list"])
        let messages = await fixture.peer.inbox.messages
        XCTAssertEqual(messages.count, 1, "a notification never gets a reply")
    }

    func testDuplicateInFlightIDIsRefused() async throws {
        let fixture = Fixture()
        try await fixture.peer.request(7, "tools/call", ["name": "slow", "arguments": [:]])
        try await fixture.recorder.wait(for: "slow:start")
        try await fixture.peer.request(7, "ping")
        let refusal = try await fixture.peer.reply(7)
        XCTAssertEqual(refusal["error"]?["code"], -32600)
        await fixture.gate.release()
    }
}
