import Foundation
import HostKit
import XCTest
@testable import MCP

final class ToolCallTests: XCTestCase {
    private func call(_ fixture: Fixture, _ id: JSONValue, _ name: String, _ arguments: JSONValue = [:], meta: JSONValue? = nil) async throws -> JSONValue {
        var params: [String: JSONValue] = ["name": .string(name), "arguments": arguments]
        if let meta { params["_meta"] = meta }
        try await fixture.peer.request(id, "tools/call", .object(params))
        return try await fixture.peer.result(id)
    }

    func testSuccessTextIsCompactJSONOfStructuredContent() async throws {
        let fixture = Fixture()
        let result = try await call(fixture, 1, "echo", ["text": "héllo"])
        XCTAssertEqual(result["structuredContent"], ["text": "héllo", "path": "a/b"])
        XCTAssertEqual(result["content"]?[0]?["type"], "text")
        XCTAssertEqual(result["content"]?[0]?["text"], #"{"path":"a/b","text":"héllo"}"#)
        XCTAssertNil(result["isError"], "arc-cua leaves isError out on success")
        XCTAssertEqual(result["content"]?.arrayValue?.count, 1)
    }

    func testTextOverride() async throws {
        let fixture = Fixture()
        let result = try await call(fixture, 1, "texted")
        XCTAssertEqual(result["content"]?[0]?["text"], "All good")
        XCTAssertEqual(result["structuredContent"], ["ok": true])
    }

    func testToolErrorShapeMatchesArc() async throws {
        let fixture = Fixture()
        let result = try await call(fixture, 1, "fail")
        // arc-cua: {"content": [{"type": "text", "text": message}], "structuredContent": {"code", "message"}, "isError": true}
        XCTAssertEqual(result, [
            "content": [["type": "text", "text": "Accessibility permission is missing"]],
            "structuredContent": ["code": "permission_denied", "message": "Accessibility permission is missing"],
            "isError": true,
        ])
    }

    func testUnknownToolAndBadArgumentsAreToolErrors() async throws {
        let fixture = Fixture()
        let unknown = try await call(fixture, 1, "nope")
        XCTAssertEqual(unknown["structuredContent"], ["code": "unknown_tool", "message": "Unknown tool 'nope'"])
        XCTAssertEqual(unknown["isError"], true)

        let missing = try await call(fixture, 2, "echo", [:])
        XCTAssertEqual(missing["structuredContent"]?["code"], "invalid_arguments")
        let extra = try await call(fixture, 3, "echo", ["text": "a", "bogus": 1])
        XCTAssertEqual(extra["structuredContent"]?["message"], "echo got an unexpected argument bogus")
        let wrongType = try await call(fixture, 4, "echo", ["text": 5])
        XCTAssertEqual(wrongType["structuredContent"]?["message"], "text must be string")
        try await fixture.peer.request(5, "tools/call", ["name": "echo", "arguments": "text"])
        let notObject = try await fixture.peer.result(5)
        XCTAssertEqual(notObject["structuredContent"]?["code"], "invalid_arguments")
    }

    func testForeignErrorsBecomeInternalError() async throws {
        let fixture = Fixture()
        let result = try await call(fixture, 1, "crash")
        XCTAssertEqual(result["structuredContent"]?["code"], "internal_error")
        XCTAssertEqual(result["isError"], true)
    }

    func testImagesAreImageContent() async throws {
        let fixture = Fixture()
        let result = try await call(fixture, 1, "shot")
        XCTAssertEqual(result["structuredContent"], ["width": 1, "scale": 2.5])
        XCTAssertEqual(result["content"]?[1], ["type": "image", "data": .string(Fixture.png.base64EncodedString()), "mimeType": "image/png"])
        XCTAssertEqual(result["content"]?[0]?["text"], #"{"scale":2.5,"width":1}"#)
    }

    func testModernCallsCarryResultType() async throws {
        let fixture = Fixture()
        let result = try await call(fixture, 1, "echo", ["text": "x"], meta: modernMeta())
        XCTAssertEqual(result["resultType"], "complete")
        XCTAssertEqual(result["structuredContent"]?["text"], "x")
    }

    func testProgressIsMonotonicAndOnlyWithAToken() async throws {
        let fixture = Fixture()
        _ = try await call(fixture, 1, "progress", meta: ["progressToken": "p1"])
        let progress = await fixture.peer.inbox.messages.filter { $0["method"] == "notifications/progress" }
        XCTAssertEqual(progress.map { $0["params"]?["progress"] }, [1, 2])
        XCTAssertEqual(progress.first?["params"]?["progressToken"], "p1")
        XCTAssertEqual(progress.first?["params"]?["message"], "one")
        // Progress precedes the reply.
        let messages = await fixture.peer.inbox.messages
        XCTAssertLessThan(messages.firstIndex { $0["method"] == "notifications/progress" } ?? 99, messages.firstIndex { $0["id"] == 1 } ?? -1)

        let quiet = Fixture()
        _ = try await call(quiet, 1, "progress")
        let none = await quiet.peer.inbox.messages.filter { $0["method"] != nil }
        XCTAssertEqual(none, [], "no token, no level: no notifications")
    }

    func testLegacyLoggingFollowsSetLevel() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize()
        try await fixture.peer.request(1, "logging/setLevel", ["level": "info"])
        _ = try await fixture.peer.result(1)
        _ = try await call(fixture, 2, "progress")
        let logs = await fixture.peer.inbox.messages.filter { $0["method"] == "notifications/message" }
        XCTAssertEqual(logs.map { $0["params"] }, [["level": "warning", "logger": "test", "data": ["note": "careful"]]])

        try await fixture.peer.request(3, "logging/setLevel", ["level": "loud"])
        let invalid = try await fixture.peer.reply(3)
        XCTAssertEqual(invalid["error"]?["code"], -32602)
    }

    func testModernLoggingIsPerRequest() async throws {
        let fixture = Fixture()
        _ = try await call(fixture, 1, "progress", meta: modernMeta(logLevel: "debug"))
        let logs = await fixture.peer.inbox.messages.filter { $0["method"] == "notifications/message" }
        XCTAssertEqual(logs.count, 2)
        _ = try await call(fixture, 2, "progress", meta: modernMeta())
        let after = await fixture.peer.inbox.messages.filter { $0["method"] == "notifications/message" }
        XCTAssertEqual(after.count, 2, "a request without a log level gets no logs")
    }
}
