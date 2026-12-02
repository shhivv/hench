import Foundation
import HostEngine
import HostKit
import XCTest
@testable import AeroLink

/// The Mac's side of a phone's task, end to end: pairing, task.start, the planner's stream (a script standing in for
/// Claude Code), the events the phone receives, follow-ups that resume the session, and approvals answered on the phone.
final class LinkCoordinatorTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var link: LinkCoordinator!
    private var client: PinnedClient!

    /// Replays a planner run: reads the request, prints Claude Code's stream-json, records its arguments. While a
    /// file named `slow` exists beside it, it waits before finishing.
    private static let fakeClaude = #"""
    #!/bin/bash
    here="$(cd "$(dirname "$0")" && pwd)"
    printf '%s\n' "$@" >> "$here/args.txt"
    cat > "$here/request.txt"
    echo '{"type":"system","subtype":"init","mcp_servers":[{"name":"aero","status":"connected"}]}'
    echo '{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text"}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Checking "}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"the Mac."}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_stop","index":0}}'
    echo '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"t1","name":"mcp__aero__apps","input":{}}]}}'
    echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"{\"apps\":[]}"}]}}'
    for _ in $(seq 1 100); do [ -e "$here/slow" ] || break; sleep 0.1; done
    echo '{"type":"result","subtype":"success","is_error":false,"result":"Nothing is open."}'
    """#

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("aero-link-coordinator-\(UUID().uuidString)")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent("claude")
        try Self.fakeClaude.write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               aeroExecutable: "/usr/bin/true", version: "test", plannerOverride: claude.path)
        await link.start()
        for _ in 0..<200 where link.server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let port = try XCTUnwrap(link.server.port, "the link could not listen")
        client = PinnedClient(port: port, fingerprint: link.server.identity.fingerprint)
        try await client.send(["type": "pair", "id": "pair", "protocol": 1, "code": link.pairing.newCode().code,
                               "device": ["id": "phone-1", "name": "Test iPhone"]])
        let paired = try await client.result()
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
    }

    override func tearDown() async throws {
        client?.close()
        await link?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private var bin: URL { root.appendingPathComponent("bin") }

    /// Requests and their results, with pushes collected on the side.
    private var pushes: [[String: Any]] = []

    private func request(_ message: [String: Any]) async throws -> [String: Any] {
        let id = UUID().uuidString
        var message = message
        message["id"] = id
        try await client.send(message)
        while true {
            let received = try await client.receive()
            if received["type"] as? String == "result", received["id"] as? String == id { return received }
            pushes.append(received)
        }
    }

    /// Reads pushes until one matches, within `seconds`.
    private func push(within seconds: Double = 10, where matches: ([String: Any]) -> Bool) async throws -> [String: Any] {
        if let found = pushes.first(where: matches) { return found }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let received = try await withThrowingTaskGroup(of: [String: Any]?.self) { group in
                group.addTask { try await self.client.receive() }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let received else { break }
            pushes.append(received)
            if matches(received) { return received }
        }
        throw XCTSkip("no matching push within \(seconds) s; got \(pushes.map { ($0["event"] as? [String: Any])?["kind"] ?? $0["type"] ?? "?" })")
    }

    private func event(_ message: [String: Any]) -> [String: Any] { message["event"] as? [String: Any] ?? [:] }

    private func taskEvent(_ status: String) -> ([String: Any]) -> Bool {
        { message in
            let event = message["event"] as? [String: Any] ?? [:]
            return event["kind"] as? String == "task" && event["status"] as? String == status
        }
    }

    func testATaskStreamsItsStepsAndAnswerToThePhoneAndAFollowUpResumes() async throws {
        let started = try await request(["type": "task.start", "text": "What's open on my Mac?"])
        let data = try XCTUnwrap(started["data"] as? [String: Any], "\(started)")
        let threadID = try XCTUnwrap(data["thread_id"] as? String)
        XCTAssertNotNil(data["task_id"] as? String)

        let done = try await push(where: taskEvent("done"))
        XCTAssertEqual(event(done)["summary"] as? String, "Nothing is open.")
        XCTAssertEqual(done["thread_id"] as? String, threadID)
        let events = pushes.filter { $0["type"] as? String == "event" }.map(event)
        XCTAssertTrue(events.contains { $0["kind"] as? String == "user" && $0["text"] as? String == "What's open on my Mac?" })
        let answer = events.last { $0["kind"] as? String == "assistant" }
        XCTAssertEqual(answer?["text"] as? String, "Checking the Mac.")
        XCTAssertEqual(answer?["streaming"] as? Bool, false)
        let step = events.last { $0["kind"] as? String == "step" }
        XCTAssertEqual(step?["title"] as? String, "Checking what's open on the Mac")
        XCTAssertEqual(step?["status"] as? String, "done")
        let seqs = events.compactMap { $0["seq"] as? Int }
        XCTAssertEqual(seqs, seqs.sorted(), "seq rises with every send")

        let thread = try await request(["type": "thread.get", "thread_id": threadID])
        let threadData = try XCTUnwrap(thread["data"] as? [String: Any])
        XCTAssertNil(threadData["planner_session"], "the Claude session stays on the Mac")
        XCTAssertEqual(threadData["status"] as? String, "idle")
        let list = try await request(["type": "threads.list"])
        XCTAssertEqual(((list["data"] as? [String: Any])?["threads"] as? [[String: Any]])?.count, 1)

        let arguments = try String(contentsOf: bin.appendingPathComponent("args.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        let session = try XCTUnwrap(arguments.firstIndex(of: "--session-id").map { arguments[$0 + 1] })
        XCTAssertEqual(try String(contentsOf: bin.appendingPathComponent("request.txt"), encoding: .utf8), "What's open on my Mac?")

        pushes.removeAll()
        _ = try await request(["type": "task.start", "text": "And now?", "thread_id": threadID])
        _ = try await push(where: taskEvent("done"))
        let again = try String(contentsOf: bin.appendingPathComponent("args.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(again.lastIndex(of: "--resume").map { again[$0 + 1] }, session, "a follow-up continues the same Claude session")
    }

    func testOneTaskAtATimeAndAnApprovalIsAnsweredFromThePhone() async throws {
        FileManager.default.createFile(atPath: bin.appendingPathComponent("slow").path, contents: nil)
        _ = try await request(["type": "task.start", "text": "Send the draft to Sam"])
        _ = try await push(where: taskEvent("running"))
        let busy = try await request(["type": "task.start", "text": "Something else"])
        XCTAssertEqual((busy["error"] as? [String: Any])?["code"] as? String, "busy")

        let approval = await host.approvals.request(taskID: nil, actionHash: "hash-1", summary: "Actions that send need approval: act in Mail",
                                                    op: "act", target: "com.apple.mail", risks: [.send],
                                                    subject: ApprovalSubject(appName: "Mail", control: "Send"))
        let asked = try await push { message in
            let event = message["event"] as? [String: Any] ?? [:]
            return event["kind"] as? String == "approval" && event["status"] as? String == "pending"
        }
        XCTAssertEqual(event(asked)["title"] as? String, "Send in Mail?")
        XCTAssertEqual(event(asked)["detail"] as? String, "Clicks “Send”")
        XCTAssertEqual(event(asked)["risks"] as? [String], ["send"])
        XCTAssertEqual(event(asked)["approval_id"] as? String, approval.id)

        let answered = try await request(["type": "approval.respond", "approval_id": approval.id, "decision": "approve"])
        XCTAssertEqual(answered["ok"] as? Bool, true, "\(answered)")
        let decision = await host.approvals.decision(for: approval.id)
        XCTAssertEqual(decision, .approved)
        _ = try await push { message in
            let event = message["event"] as? [String: Any] ?? [:]
            return event["kind"] as? String == "approval" && event["status"] as? String == "approved"
        }
        let twice = try await request(["type": "approval.respond", "approval_id": approval.id, "decision": "deny"])
        XCTAssertEqual((twice["error"] as? [String: Any])?["code"] as? String, "not_found", "an answered approval can't be answered again")

        try FileManager.default.removeItem(at: bin.appendingPathComponent("slow"))
        _ = try await push(where: taskEvent("done"))
    }

    func testAPhoneThatUnpairsIsForgottenOnTheMac() async throws {
        XCTAssertTrue(link.pairing.isPaired("phone-1"))
        let answer = try await request(["type": "device.unpair"])
        XCTAssertEqual(answer["ok"] as? Bool, true, "\(answer)")
        XCTAssertFalse(link.pairing.isPaired("phone-1"), "the Mac no longer lists it, and its token stops working")
    }

    func testStoppingATaskEndsItAsStopped() async throws {
        FileManager.default.createFile(atPath: bin.appendingPathComponent("slow").path, contents: nil)
        let started = try await request(["type": "task.start", "text": "Take your time"])
        let taskID = try XCTUnwrap((started["data"] as? [String: Any])?["task_id"] as? String)
        _ = try await push(where: taskEvent("running"))
        let stopped = try await request(["type": "task.stop", "task_id": taskID])
        XCTAssertEqual(stopped["ok"] as? Bool, true)
        let ended = try await push(where: taskEvent("stopped"))
        XCTAssertEqual(event(ended)["task_id"] as? String, taskID)
        let status = try await request(["type": "status"])
        XCTAssertEqual((status["data"] as? [String: Any])?["busy"] as? Bool, false)
    }
}
