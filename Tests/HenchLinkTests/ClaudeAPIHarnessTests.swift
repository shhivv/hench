import Foundation
import XCTest
@testable import HenchLink
import HostKit

/// Hench's agent loop on the Messages API, against a stand-in for the API that replays recorded-shape streams and
/// keeps every request, and a stand-in for Hench's tools.
final class ClaudeAPIHarnessTests: XCTestCase {
    private var directory: URL!
    private var tools: FakeTools!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hench-api-\(UUID().uuidString)")
        tools = FakeTools()
        StubAPI.reset()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func harness(compactAt: Int = 160_000, key: String? = "test-key") -> ClaudeAPIHarness {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubAPI.self]
        return ClaudeAPIHarness(endpoint: .anthropic(apiKey: { key }), tools: tools, directory: directory,
                                urlSession: URLSession(configuration: configuration), compactAt: compactAt, maxBackoff: 0.01)
    }

    /// Runs one turn and gathers its updates.
    private func turn(_ harness: ClaudeAPIHarness, _ text: String, session: String = "s1", resume: Bool = false,
                      onUpdate: ((PlannerUpdate, PlannerRun) -> Void)? = nil) async throws -> (updates: [PlannerUpdate], failure: String?, run: PlannerRun) {
        let run = try harness.start(text, instructions: "You are Hench.", session: session, resume: resume)
        var updates: [PlannerUpdate] = []
        for await update in run.updates {
            updates.append(update)
            onUpdate?(update, run)
        }
        return (updates, await run.ended(), run)
    }

    // MARK: Turns

    func testATurnStreamsWordsProgressAndToolsAndTheNextTurnContinues() async throws {
        StubAPI.queue(.stream(SSE.message("m1", [
            .thinking("Checking what's open.", signature: "sig1"),
            .tool("tu1", "apps", ["{\"", "include_hidden\":false}"]),
        ], stop: "tool_use")))
        StubAPI.queue(.stream(SSE.message("m2", [.text(["Nothing ", "is open."])], stop: "end_turn")))
        let harness = harness()

        let first = try await turn(harness, "What's open?")
        XCTAssertNil(first.failure)
        XCTAssertEqual(first.updates, [
            .started(henchConnected: true),
            .textStarted(id: "m1-0"), .textDelta(id: "m1-0", text: "Checking what's open."),
            .textEnded(id: "m1-0", text: "Checking what's open."),
            .toolStarted(id: "tu1", name: "apps", input: ["include_hidden": false]),
            .toolFinished(id: "tu1", output: "{\"apps\":[]}", isError: false),
            .textStarted(id: "m2-0"), .textDelta(id: "m2-0", text: "Nothing "), .textDelta(id: "m2-0", text: "is open."),
            .textEnded(id: "m2-0", text: "Nothing is open."),
            .finished(result: nil, error: nil),
        ])
        XCTAssertEqual(tools.calls.map(\.name), ["apps"])

        let requests = StubAPI.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].headers["x-api-key"], "test-key")
        XCTAssertEqual(requests[0].headers["anthropic-version"], ClaudeAPIHarness.apiVersion)
        XCTAssertEqual(requests[0].headers["anthropic-beta"], "thinking-display-updates-2026-08-18")
        let body = requests[0].body
        XCTAssertEqual(body["model"], "claude-opus-5-5")
        XCTAssertEqual(body["stream"], true)
        XCTAssertEqual(body["system"]?[0]?["text"], "You are Hench.")
        XCTAssertEqual(body["thinking"], ["type": "adaptive", "display": "updates"])
        XCTAssertEqual(body["cache_control"], ["type": "ephemeral"])
        XCTAssertEqual(body["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }, ["apps", "web_search", "web_fetch"])
        XCTAssertEqual(body["messages"], [["role": "user", "content": [["type": "text", "text": "What's open?"]]]])

        let second = requests[1].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(second.count, 3)
        XCTAssertEqual(second[1]["content"]?[0], ["type": "thinking", "thinking": "Checking what's open.", "signature": "sig1"],
                       "Claude's thinking goes back as it came")
        XCTAssertEqual(second[1]["content"]?[1], ["type": "tool_use", "id": "tu1", "name": "apps", "input": ["include_hidden": false]])
        XCTAssertEqual(second[2], ["role": "user", "content": [["type": "tool_result", "tool_use_id": "tu1",
                                                                 "content": [["type": "text", "text": "{\"apps\":[]}"]]]]])

        StubAPI.queue(.stream(SSE.message("m3", [.text(["Still nothing."])], stop: "end_turn")))
        let next = try await turn(harness, "And now?", resume: true)
        XCTAssertNil(next.failure)
        let continued = StubAPI.requests[2].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(continued.count, 5, "the whole conversation, appended to")
        XCTAssertEqual(Array(continued.prefix(3)), second)
        XCTAssertEqual(continued[3]["content"]?[0]?["text"], "Nothing is open.")
        XCTAssertEqual(continued[4], ["role": "user", "content": [["type": "text", "text": "And now?"]]])
    }

    func testWebSearchRunsOnClaudesSide() async throws {
        StubAPI.queue(.stream(SSE.message("m1", [
            .serverTool("srv1", "web_search", ["{\"query\":", "\"weather in Lisbon\"}"]),
            .whole(["type": "web_search_tool_result", "tool_use_id": "srv1",
                    "content": [["type": "web_search_result", "url": "https://example.com", "title": "Weather", "encrypted_content": "abc"]]]),
            .text(["Sunny, 22°."]),
        ], stop: "end_turn")))
        let result = try await turn(harness(), "Weather in Lisbon?")
        XCTAssertNil(result.failure)
        XCTAssertTrue(result.updates.contains(.toolStarted(id: "srv1", name: "web_search", input: ["query": "weather in Lisbon"])))
        XCTAssertTrue(result.updates.contains(.toolFinished(id: "srv1", output: "", isError: false)))
        XCTAssertTrue(tools.calls.isEmpty, "nothing runs on the Mac")
        XCTAssertEqual(StubAPI.requests.count, 1)
    }

    func testAnOverloadedAPIIsRetriedAndARefusedKeyIsExplained() async throws {
        StubAPI.queue(.status(529, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, retryAfter: "0"))
        StubAPI.queue(.stream(SSE.message("m1", [.text(["Hi."])], stop: "end_turn")))
        let retried = try await turn(harness(), "hello")
        XCTAssertNil(retried.failure)
        XCTAssertEqual(StubAPI.requests.count, 2)

        StubAPI.reset()
        StubAPI.queue(.status(401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#))
        let refused = try await turn(harness(), "hello", session: "s2")
        XCTAssertEqual(refused.failure, "Claude didn't accept Hench's key. Check it in Hench on your computer.")
        XCTAssertEqual(StubAPI.requests.count, 1, "a refused key isn't retried")

        let none = harness(key: nil)
        let status = await none.check()
        XCTAssertFalse(status.available)
        XCTAssertEqual(status.kind, "claude_api")
        XCTAssertThrowsError(try none.start("hello", instructions: "", session: "s3", resume: false))
    }

    func testStoppingDuringAToolEndsTheTurnAndKeepsTheConversationValid() async throws {
        tools.blocks = true
        StubAPI.queue(.stream(SSE.message("m1", [.tool("tu1", "observe", ["{}"])], stop: "tool_use")))
        let harness = harness()
        let stopped = try await turn(harness, "Look at Mail") { update, run in
            if case .toolStarted = update { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { run.stop() } }
        }
        XCTAssertNil(stopped.failure, "a stop is not a failure")
        XCTAssertTrue(stopped.run.wasStopped)
        XCTAssertEqual(StubAPI.requests.count, 1, "nothing more is asked once stopped")

        StubAPI.queue(.stream(SSE.message("m2", [.text(["OK."])], stop: "end_turn")))
        tools.blocks = false
        _ = try await turn(harness, "Never mind", resume: true)
        let messages = StubAPI.requests[1].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(messages.count, 3)
        let last = messages[2]["content"]?.arrayValue ?? []
        XCTAssertEqual(last.first?["type"], "tool_result", "the call that was stopped still has its result")
        XCTAssertEqual(last.first?["is_error"], true)
        XCTAssertEqual(last.last, ["type": "text", "text": "Never mind"], "and the next message joins it")
    }

    func testTextsSentDuringATurnReachClaudeBeforeItsNextStep() async throws {
        // With a tool call: the text goes with its result.
        StubAPI.queue(.stream(SSE.message("m1", [.tool("tu1", "apps", ["{}"])], stop: "tool_use")))
        StubAPI.queue(.stream(SSE.message("m2", [.text(["Just reminders, then."])], stop: "end_turn")))
        let harness = harness()
        let run = try harness.start("Check my apps", instructions: "You are Hench.", session: "s1", resume: false)
        XCTAssertTrue(run.steer("actually, just reminders"))
        for await _ in run.updates {}
        let failure = await run.ended()
        XCTAssertNil(failure)
        XCTAssertFalse(run.steer("too late"), "a turn that has ended takes no more: the message waits for the next")
        let joined = StubAPI.requests[1].body["messages"]?.arrayValue?.last?["content"]?.arrayValue ?? []
        XCTAssertEqual(joined.first?["type"], "tool_result")
        XCTAssertEqual(joined.last, ["type": "text", "text": "actually, just reminders"])

        // With none: one more round, rather than waiting for the next turn.
        StubAPI.queue(.stream(SSE.message("m3", [.text(["Sure."])], stop: "end_turn")))
        StubAPI.queue(.stream(SSE.message("m4", [.text(["You're welcome."])], stop: "end_turn")))
        let next = try harness.start("hello", instructions: "You are Hench.", session: "s1", resume: true)
        XCTAssertTrue(next.steer("and thanks"))
        for await _ in next.updates {}
        XCTAssertEqual(StubAPI.requests.count, 4)
        XCTAssertEqual(StubAPI.requests[3].body["messages"]?.arrayValue?.last?["content"]?.arrayValue?.last,
                       ["type": "text", "text": "and thanks"])
    }

    func testALongConversationIsSummarizedBeforeTheNextTurn() async throws {
        StubAPI.queue(.stream(SSE.message("m1", [.text(["First."])], stop: "end_turn", inputTokens: 500)))
        let harness = harness(compactAt: 100)
        _ = try await turn(harness, "one")

        StubAPI.queue(.stream(SSE.message("m2", [.text(["They asked one thing; I answered."])], stop: "end_turn")))
        StubAPI.queue(.stream(SSE.message("m3", [.text(["Second."])], stop: "end_turn")))
        let second = try await turn(harness, "two", resume: true)
        XCTAssertNil(second.failure)
        XCTAssertFalse(second.updates.contains(.textDelta(id: "m2-0", text: "They asked one thing; I answered.")), "the summary isn't shown")
        let summarizing = StubAPI.requests[1].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(summarizing.count, 3)
        XCTAssertEqual(summarizing[2]["content"]?[0]?["text"]?.stringValue, ClaudeAPIRun.compactionPrompt)
        XCTAssertEqual(StubAPI.requests[1].body["tools"], StubAPI.requests[0].body["tools"], "same tools, so the conversation is read from the cache")
        let after = StubAPI.requests[2].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(after.count, 1, "the conversation starts again from the summary")
        XCTAssertEqual(after[0]["content"]?[0]?["text"]?.stringValue?.contains("They asked one thing; I answered."), true)
        XCTAssertEqual(after[0]["content"]?[1], ["type": "text", "text": "two"])
    }

    func testARefusedTurnIsLeftOutOfTheConversation() async throws {
        StubAPI.queue(.stream(SSE.message("m1", [.text(["Hi."])], stop: "end_turn")))
        let harness = harness()
        _ = try await turn(harness, "hello")
        StubAPI.queue(.stream(SSE.message("m2", [], stop: "refusal")))
        let refused = try await turn(harness, "something it won't do", resume: true)
        XCTAssertEqual(refused.failure, "Claude declined to answer that.")
        StubAPI.queue(.stream(SSE.message("m3", [.text(["Sure."])], stop: "end_turn")))
        _ = try await turn(harness, "something else", resume: true)
        let messages = StubAPI.requests[2].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[2], ["role": "user", "content": [["type": "text", "text": "something else"]]])
    }

    func testThinkingThatNoLongerMatchesIsLeftOut() async throws {
        StubAPI.queue(.stream(SSE.message("m1", [.thinking("Looking.", signature: "sig1"), .text(["Done."])], stop: "end_turn")))
        let harness = harness()
        _ = try await turn(harness, "one")
        StubAPI.queue(.status(400, #"{"type":"error","error":{"type":"invalid_request_error","message":"thinking block signature does not match the conversation"}}"#))
        StubAPI.queue(.stream(SSE.message("m2", [.text(["Two."])], stop: "end_turn")))
        let second = try await turn(harness, "two", resume: true)
        XCTAssertNil(second.failure)
        let retried = StubAPI.requests[2].body["messages"]?.arrayValue ?? []
        XCTAssertEqual(retried[1], ["role": "assistant", "content": [["type": "text", "text": "Done."]]])
    }
}

// MARK: Stand-ins

/// Hench's tools: one, "apps". With `blocks`, a call waits until the toolbox is closed.
final class FakeTools: PlannerTools, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(name: String, input: JSONValue)] = []
    var blocks = false
    var calls: [(name: String, input: JSONValue)] { lock.withLock { recorded } }

    func open() async throws -> PlannerToolbox { Box(tools: self) }

    final class Box: PlannerToolbox, @unchecked Sendable {
        let tools: FakeTools
        let closed = DispatchSemaphore(value: 0)
        let definitions: [JSONValue] = [["name": "apps", "description": "Lists apps", "input_schema": ["type": "object"]]]

        init(tools: FakeTools) { self.tools = tools }

        func call(_ name: String, input: JSONValue) async -> PlannerToolResult {
            tools.lock.withLock { tools.recorded.append((name, input)) }
            if tools.blocks {
                let closed = self.closed
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().async { closed.wait(); continuation.resume() }
                }
                return .text("The connection closed.", isError: true)
            }
            return .text("{\"apps\":[]}")
        }

        func close() async { closed.signal() }
    }
}

/// The Messages API: answers each request with the next queued response, and keeps the requests.
final class StubAPI: URLProtocol {
    enum Response {
        case stream(String)
        case status(Int, String, retryAfter: String? = nil)
    }

    struct Request {
        var headers: [String: String]
        var body: JSONValue
    }

    private static let lock = NSLock()
    private static var responses: [Response] = []
    private static var received: [Request] = []

    static func reset() { lock.withLock { responses = []; received = [] } }
    static func queue(_ response: Response) { lock.withLock { responses.append(response) } }
    static var requests: [Request] { lock.withLock { received } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        let body = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        let headers = (request.allHTTPHeaderFields ?? [:]).reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        let next = Self.lock.withLock { () -> Response? in
            Self.received.append(Request(headers: headers, body: body))
            return Self.responses.isEmpty ? nil : Self.responses.removeFirst()
        }
        let status: Int
        let text: String
        var responseHeaders = ["content-type": "text/event-stream"]
        switch next {
        case .stream(let events):
            status = 200; text = events
        case .status(let code, let json, let retryAfter):
            status = code; text = json
            responseHeaders["content-type"] = "application/json"
            if let retryAfter { responseHeaders["retry-after"] = retryAfter }
        case nil:
            status = 500; text = #"{"type":"error","error":{"type":"api_error","message":"no response queued"}}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: responseHeaders)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Streams in the Messages API's server-sent-event form.
enum SSE {
    enum Block {
        case text([String])
        case thinking(String, signature: String)
        case tool(String, String, [String])
        case serverTool(String, String, [String])
        case whole(JSONValue)
    }

    static func message(_ id: String, _ blocks: [Block], stop: String, inputTokens: Int = 10) -> String {
        var events: [JSONValue] = [[
            "type": "message_start",
            "message": ["id": .string(id), "type": "message", "role": "assistant", "content": [],
                        "usage": ["input_tokens": .number(Double(inputTokens)), "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0]],
        ]]
        for (index, block) in blocks.enumerated() {
            let at = JSONValue.number(Double(index))
            switch block {
            case .text(let parts):
                events.append(["type": "content_block_start", "index": at, "content_block": ["type": "text", "text": ""]])
                for part in parts { events.append(["type": "content_block_delta", "index": at, "delta": ["type": "text_delta", "text": .string(part)]]) }
            case .thinking(let text, let signature):
                events.append(["type": "content_block_start", "index": at, "content_block": ["type": "thinking", "thinking": "", "signature": ""]])
                events.append(["type": "content_block_delta", "index": at, "delta": ["type": "thinking_delta", "thinking": .string(text)]])
                events.append(["type": "content_block_delta", "index": at, "delta": ["type": "signature_delta", "signature": .string(signature)]])
            case .tool(let id, let name, let parts), .serverTool(let id, let name, let parts):
                let type: JSONValue = { if case .tool = block { return "tool_use" }; return "server_tool_use" }()
                events.append(["type": "content_block_start", "index": at,
                               "content_block": ["type": type, "id": .string(id), "name": .string(name), "input": [:]]])
                for part in parts { events.append(["type": "content_block_delta", "index": at, "delta": ["type": "input_json_delta", "partial_json": .string(part)]]) }
            case .whole(let content):
                events.append(["type": "content_block_start", "index": at, "content_block": content])
            }
            events.append(["type": "content_block_stop", "index": at])
        }
        events.append(["type": "message_delta", "delta": ["stop_reason": .string(stop)], "usage": ["output_tokens": 5]])
        events.append(["type": "message_stop"])
        return events.map { event in
            let data = (try? JSONEncoder().encode(event)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "event: \(event["type"]?.stringValue ?? "")\ndata: \(data)\n\n"
        }.joined()
    }
}
