import Foundation
import HostKit
import XCTest
@testable import HostEngine

/// Aero's email operations against a stand-in for Composio's REST API.
final class EmailOperationsTests: XCTestCase {
    private var registry: OperationRegistry!
    private var configured = true

    override func setUp() {
        StubComposio.reset()
        configured = true
        registry = OperationRegistry()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubComposio.self]
        let session = URLSession(configuration: configuration)
        EmailOperations.register(registry) { [unowned self] in
            configured ? ComposioClient(account: ComposioAccount(apiKey: "cp-key", userID: "aero-user-1"),
                                        base: URL(string: "https://composio.test/api/v3.1/")!, session: session) : nil
        }
    }

    private func context(_ approvals: ApprovalCenter? = nil) -> OperationContext {
        OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                         policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: approvals, approvalTimeout: 5,
                         asksForRisks: approvals != nil)
    }

    private func run(_ name: String, _ args: [String: JSONValue], _ context: OperationContext? = nil) async throws -> JSONValue {
        let operation = try XCTUnwrap(registry.operation(named: name))
        return try await operation.handler(Arguments(args), context ?? self.context()).structured
    }

    func testSearchAsksComposioAsThePersonAndKeepsTheAnswerSmall() async throws {
        StubComposio.queue(200, [
            "successful": true, "error": nil,
            "data": ["messages": [[
                "messageId": "18c1", "threadId": "t1", "sender": "Sam <sam@example.com>", "subject": "Lunch?",
                "messageText": .string(String(repeating: "a", count: 3000)), "payload": ["parts": ["huge"]],
            ]], "nextPageToken": "p2"],
        ])
        let result = try await run("email_search", ["query": "from:sam is:unread", "max_results": 5])
        let request = try XCTUnwrap(StubComposio.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.path, "/api/v3.1/tools/execute/GMAIL_FETCH_EMAILS")
        XCTAssertEqual(request.headers["x-api-key"], "cp-key")
        XCTAssertEqual(request.body, ["user_id": "aero-user-1", "arguments": ["query": "from:sam is:unread", "max_results": 5]])
        let message = try XCTUnwrap(result["messages"]?[0])
        XCTAssertEqual(message["subject"], "Lunch?")
        XCTAssertNil(message["payload"], "no raw message parts")
        XCTAssertLessThan(message["messageText"]?.stringValue?.count ?? 0, 1600, "long text is cut")
        XCTAssertEqual(result["nextPageToken"], "p2")
    }

    func testSendingWaitsForApprovalShowingWhoAndWhat() async throws {
        let approvals = ApprovalCenter()
        StubComposio.queue(200, ["successful": true, "error": nil, "data": ["id": "sent-1"]])
        let sending = Task {
            try await run("email_send", ["to": ["sam@example.com", "kim@example.com"], "subject": "Lunch Friday",
                                         "body": "Hi both,\nFriday at 1 works for me."], context(approvals))
        }
        var pending: ApprovalRequest?
        for _ in 0..<200 {
            pending = await approvals.pending().first
            if pending != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let request = try XCTUnwrap(pending, "sending asks first")
        XCTAssertEqual(request.risks, [.send])
        XCTAssertEqual(request.subject?.appName, "Gmail")
        XCTAssertEqual(request.subject?.action, "Email to sam@example.com, kim@example.com: “Lunch Friday”. Hi both,")
        XCTAssertTrue(StubComposio.requests.isEmpty, "nothing is sent before the approval")
        try await approvals.approve(id: request.id, actionHash: request.actionHash)
        let result = try await sending.value
        XCTAssertEqual(result["id"], "sent-1")
        XCTAssertEqual(StubComposio.requests.first?.url.path, "/api/v3.1/tools/execute/GMAIL_SEND_EMAIL")
        XCTAssertEqual(StubComposio.requests.first?.body["arguments"], [
            "recipient_email": "sam@example.com", "extra_recipients": ["kim@example.com"], "subject": "Lunch Friday",
            "body": "Hi both,\nFriday at 1 works for me.", "is_html": false,
        ])
    }

    func testARefusedSendSendsNothingAndWithoutAnyoneToAskItIsRefused() async throws {
        let approvals = ApprovalCenter()
        let replying = Task { try await run("email_reply", ["thread_id": "t1", "body": "Sounds good"], context(approvals)) }
        var pending: ApprovalRequest?
        for _ in 0..<200 {
            pending = await approvals.pending().first
            if pending != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await approvals.deny(id: try XCTUnwrap(pending).id)
        do {
            _ = try await replying.value
            XCTFail("a refused reply was sent")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .policyDenied)
        }
        do {
            _ = try await run("email_send", ["to": "sam@example.com", "subject": "x", "body": "y"])
            XCTFail("sent without anyone to approve")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .riskNotAllowed)
        }
        XCTAssertTrue(StubComposio.requests.isEmpty)
    }

    func testConnectingGmailAndItsStatus() async throws {
        StubComposio.queue(200, ["session_id": "sess-1"])
        StubComposio.queue(200, ["redirect_url": "https://connect.composio.dev/link/abc"])
        let link = try await run("email_connect", [:])
        XCTAssertEqual(link["link"], "https://connect.composio.dev/link/abc")
        XCTAssertEqual(StubComposio.requests.map(\.url.path), ["/api/v3.1/tool_router/session", "/api/v3.1/tool_router/session/sess-1/link"])
        XCTAssertEqual(StubComposio.requests[0].body, ["user_id": "aero-user-1"])
        XCTAssertEqual(StubComposio.requests[1].body, ["toolkit": "gmail"])

        StubComposio.reset()
        StubComposio.queue(200, ["items": [["id": "ca_1", "status": "EXPIRED"], ["id": "ca_2", "status": "ACTIVE"]]])
        StubComposio.queue(200, ["successful": true, "error": nil, "data": ["emailAddress": "me@example.com"]])
        let status = try await run("email_status", [:])
        XCTAssertEqual(status["connected"], true)
        XCTAssertEqual(status["address"], "me@example.com")
        let query = URLComponents(url: StubComposio.requests[0].url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(StubComposio.requests[0].method, "GET")
        XCTAssertEqual(Set(query.map { "\($0.name)=\($0.value ?? "")" }), ["user_ids=aero-user-1", "toolkit_slugs=gmail"])
    }

    func testNotSetUpOrNotConnectedSaysWhatToDo() async throws {
        configured = false
        do {
            _ = try await run("email_search", [:])
            XCTFail("searched without a key")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .consentRequired)
            XCTAssertTrue(HostError.from(error).message.contains("composio-key set"))
        }
        configured = true
        StubComposio.queue(200, ["successful": false, "data": [:], "error": "No connected account found for user aero-user-1 and toolkit gmail"])
        do {
            _ = try await run("email_search", [:])
            XCTFail("a failed search returned")
        } catch {
            XCTAssertTrue(HostError.from(error).message.contains("call email_connect"), HostError.from(error).message)
        }
        StubComposio.queue(401, ["error": ["message": "Invalid API key"]])
        do {
            _ = try await run("email_search", [:])
            XCTFail("a refused key returned")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .permissionDenied)
        }
    }
}

/// Composio: answers each request with the next queued reply, and keeps the requests.
final class StubComposio: URLProtocol {
    struct Request {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: JSONValue
    }

    private static let lock = NSLock()
    private static var replies: [(Int, JSONValue)] = []
    private static var received: [Request] = []

    static func reset() { lock.withLock { replies = []; received = [] } }
    static func queue(_ status: Int, _ body: JSONValue) { lock.withLock { replies.append((status, body)) } }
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
        let reply = Self.lock.withLock { () -> (Int, JSONValue) in
            Self.received.append(Request(method: request.httpMethod ?? "GET", url: request.url!, headers: headers, body: body))
            return Self.replies.isEmpty ? (500, ["error": ["message": "nothing queued"]]) : Self.replies.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: ["content-type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONEncoder().encode(reply.1)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
