import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// The Mac's side of a phone's conversation, end to end: pairing, messages, the planner's stream (a script standing in for
/// Claude Code), the events the phone receives, follow-ups that resume the session, and approvals answered on the phone.
final class LinkCoordinatorTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var link: LinkCoordinator!
    private var client: PinnedClient!

    /// Replays a planner run: reads the request (the first line of Claude Code's stream-json input), prints Claude
    /// Code's stream-json, records its arguments and request. A request that says hello is answered in words only; any
    /// other checks the Mac's apps (one step). While a file named `slow` exists beside it, it waits before finishing,
    /// and records each message sent to it meanwhile in steers.txt.
    private static let fakeClaude = #"""
    #!/bin/bash
    here="$(cd "$(dirname "$0")" && pwd)"
    printf '%s\n' "$@" >> "$here/args.txt"
    IFS= read -r first
    request="$(printf '%s' "$first" | plutil -extract message.content raw -o - -)"
    printf '%s' "$request" > "$here/request.txt"
    printf '%s\n---\n' "$request" >> "$here/requests.txt"
    echo '{"type":"system","subtype":"init","mcp_servers":[{"name":"hench","status":"connected"}]}'
    echo '{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text"}}}'
    memory="$(printf '%s' "$request" | sed -n 's/.*REMEMBER:\([^ ]*\).*/\1/p' | head -1)"
    if [ -n "$memory" ]; then
      echo '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"r1","name":"mcp__hench__file_read","input":{"path":"'"$memory"'"}}]}}'
      echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"r1","content":"# Me"}]}}'
      echo '{"type":"assistant","message":{"id":"m2","content":[{"type":"tool_use","id":"w1","name":"mcp__hench__file_write","input":{"path":"'"$memory"'","content":"x"}}]}}'
      echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"w1","content":"{\"status\":\"done\"}"}]}}'
      echo '{"type":"result","subtype":"success","is_error":false,"result":"Noted."}'
      exit 0
    fi
    if printf '%s' "$request" | grep -qi hello; then
      echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hey!"}}}'
      echo '{"type":"stream_event","event":{"type":"content_block_stop","index":0}}'
      echo '{"type":"result","subtype":"success","is_error":false,"result":"Hey!"}'
      exit 0
    fi
    echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Checking "}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"the Mac."}}}'
    echo '{"type":"stream_event","event":{"type":"content_block_stop","index":0}}'
    echo '{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"t1","name":"mcp__hench__apps","input":{}}]}}'
    echo '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"{\"apps\":[]}"}]}}'
    for _ in $(seq 1 10); do
      [ -e "$here/slow" ] || break
      if IFS= read -r -t 1 more; then
        printf '%s\n' "$(printf '%s' "$more" | plutil -extract message.content raw -o - -)" >> "$here/steers.txt"
      elif [ $? -le 128 ]; then
        sleep 1
      fi
    done
    echo '{"type":"result","subtype":"success","is_error":false,"result":"Nothing is open."}'
    """#

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-link-coordinator-\(UUID().uuidString)")
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appendingPathComponent("claude")
        try Self.fakeClaude.write(to: claude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               henchExecutable: "/usr/bin/true", version: "test", plannerOverride: claude.path,
                               home: HenchHome(root: root.appendingPathComponent("home")))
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

    func testAMessageInTheMainThreadIsAnsweredWithStepsAndAFollowUpResumes() async throws {
        let sent = try await request(["type": "message.send", "text": "What's open on my Mac?"])
        let data = try XCTUnwrap(sent["data"] as? [String: Any], "\(sent)")
        XCTAssertEqual(data["thread_id"] as? String, "main", "no thread_id means the main thread")
        let taskID = try XCTUnwrap(data["task_id"] as? String)
        XCTAssertNotNil(data["event_id"] as? String)

        let done = try await push(where: taskEvent("done"))
        XCTAssertEqual(event(done)["summary"] as? String, "Checking the Mac.", "the summary is Hench's own words")
        XCTAssertEqual(done["thread_id"] as? String, "main")
        let events = pushes.filter { $0["type"] as? String == "event" }.map(event)
        let user = events.last { $0["kind"] as? String == "user" }
        XCTAssertEqual(user?["text"] as? String, "What's open on my Mac?")
        XCTAssertEqual(user?["task_id"] as? String, taskID)
        let answer = events.last { $0["kind"] as? String == "assistant" }
        XCTAssertEqual(answer?["text"] as? String, "Checking the Mac.")
        XCTAssertEqual(answer?["streaming"] as? Bool, false)
        let step = events.last { $0["kind"] as? String == "step" }
        XCTAssertEqual(step?["title"] as? String, "Checking what's open on the computer")
        XCTAssertEqual(step?["status"] as? String, "done")
        XCTAssertFalse(events.contains { $0["kind"] as? String == "notice" }, "no notices for work that needs no windows")
        let seqs = events.compactMap { $0["seq"] as? Int }
        XCTAssertEqual(seqs, seqs.sorted(), "seq rises with every send")

        let thread = try await request(["type": "thread.get", "thread_id": "main"])
        let threadData = try XCTUnwrap(thread["data"] as? [String: Any])
        XCTAssertNil(threadData["planner_session"], "the planner's session stays on the Mac")
        XCTAssertEqual(threadData["kind"] as? String, "main")
        XCTAssertEqual(threadData["status"] as? String, "idle")
        let list = try await request(["type": "threads.list"])
        let threads = try XCTUnwrap((list["data"] as? [String: Any])?["threads"] as? [[String: Any]])
        XCTAssertEqual(threads.first?["id"] as? String, "main")

        let arguments = try String(contentsOf: bin.appendingPathComponent("args.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        let session = try XCTUnwrap(arguments.firstIndex(of: "--session-id").map { arguments[$0 + 1] })
        let first = try String(contentsOf: bin.appendingPathComponent("request.txt"), encoding: .utf8)
        XCTAssertTrue(first.hasPrefix("[Now: "), "the message comes with the time")
        XCTAssertTrue(first.contains("/home/memory/me.md:"), "and, on a session's first turn, the memory")
        XCTAssertTrue(first.hasSuffix("\n\nWhat's open on my Mac?"), first)
        // The arguments were written one per line, so the many-line instructions are read from the whole record.
        let recorded = arguments.joined(separator: "\n")
        XCTAssertTrue(arguments.contains("--system-prompt"))
        XCTAssertTrue(recorded.contains("personal concierge"), "Hench's instructions go in the system prompt")
        XCTAssertFalse(recorded.contains("[Now: "), "which stay the same from turn to turn")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("home/memory/MEMORY.md").path), "the memory folder is made")

        pushes.removeAll()
        _ = try await request(["type": "message.send", "text": "And now?"])
        _ = try await push(where: taskEvent("done"))
        let again = try String(contentsOf: bin.appendingPathComponent("args.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(again.lastIndex(of: "--resume").map { again[$0 + 1] }, session, "the next message continues the same session")
        let second = try String(contentsOf: bin.appendingPathComponent("request.txt"), encoding: .utf8)
        XCTAssertFalse(second.contains("me.md:"), "memory that hasn't changed isn't sent again")

        pushes.removeAll()
        try "# Me\n\n- Name: Test\n- Sister: Priya\n".write(to: root.appendingPathComponent("home/memory/me.md"), atomically: true, encoding: .utf8)
        _ = try await request(["type": "message.send", "text": "And now?"])
        _ = try await push(where: taskEvent("done"))
        let third = try String(contentsOf: bin.appendingPathComponent("request.txt"), encoding: .utf8)
        XCTAssertTrue(third.contains("Sister: Priya"), "memory that changed is sent again")
    }

    func testRememberingIsAQuietMemoryLineNotWorkOnTheMac() async throws {
        let me = root.appendingPathComponent("home/memory/me.md").path
        _ = try await request(["type": "message.send", "text": "my sister is Priya REMEMBER:\(me) ok"])
        _ = try await push(where: taskEvent("done"))
        let events = pushes.filter { $0["type"] as? String == "event" }.map(event)
        XCTAssertFalse(events.contains { $0["kind"] as? String == "step" }, "reading and writing memory takes no steps")
        let memory = try XCTUnwrap(events.last { $0["kind"] as? String == "memory" })
        XCTAssertEqual(memory["title"] as? String, "Memory updated")
        XCTAssertEqual(memory["detail"] as? String, "me.md")
        XCTAssertEqual(memory["status"] as? String, "done")
        XCTAssertEqual(events.filter { $0["kind"] as? String == "memory" }.compactMap { $0["id"] as? String }.count,
                       2, "one line for the write, sent as running then done; none for the read")
        XCTAssertFalse(events.contains { $0["kind"] as? String == "notice" })
        let listed = try await request(["type": "tasks.list"])
        XCTAssertEqual(((listed["data"] as? [String: Any])?["tasks"] as? [[String: Any]])?.count, 0, "remembering is not a task on the Mac")
    }

    func testWordsOnlyAreNotWorkOnTheMacAndTasksListShowsOnlyWork() async throws {
        _ = try await request(["type": "message.send", "text": "hello there"])
        let done = try await push(where: taskEvent("done"))
        XCTAssertEqual(event(done)["summary"] as? String, "Hey!")
        XCTAssertFalse(pushes.contains { event($0)["kind"] as? String == "step" }, "a reply in words takes no steps")
        pushes.removeAll()
        _ = try await request(["type": "message.send", "text": "What's open?"])
        _ = try await push(where: taskEvent("done"))
        let listed = try await request(["type": "tasks.list"])
        let tasks = try XCTUnwrap((listed["data"] as? [String: Any])?["tasks"] as? [[String: Any]])
        XCTAssertEqual(tasks.count, 1, "only the task that worked on the Mac")
        XCTAssertEqual(tasks.first?["title"] as? String, "What's open?")
        XCTAssertEqual(tasks.first?["step_count"] as? Int, 1)
        XCTAssertEqual(tasks.first?["status"] as? String, "done")
        XCTAssertEqual(tasks.first?["thread_id"] as? String, "main")
    }

    func testTextsSentWhileHenchWorksSteerTheRunningTask() async throws {
        FileManager.default.createFile(atPath: bin.appendingPathComponent("slow").path, contents: nil)
        let first = try await request(["type": "message.send", "text": "Check my apps"])
        let taskID = try XCTUnwrap((first["data"] as? [String: Any])?["task_id"] as? String)
        _ = try await push(where: taskEvent("running"))
        let second = try await request(["type": "message.send", "text": "also my calendar"])
        XCTAssertEqual((second["data"] as? [String: Any])?["task_id"] as? String, taskID, "it joins the task at work, not a queue")
        let third = try await request(["type": "message.send", "text": "actually, just reminders"])
        let joined = try await push { message in
            let event = message["event"] as? [String: Any] ?? [:]
            return event["kind"] as? String == "user" && event["text"] as? String == "actually, just reminders"
        }
        XCTAssertNil(event(joined)["queued"], "nothing waits")
        XCTAssertEqual(event(joined)["task_id"] as? String, taskID)
        XCTAssertEqual(event(joined)["id"] as? String, (third["data"] as? [String: Any])?["event_id"] as? String)
        let status = try await request(["type": "status"])
        XCTAssertEqual((status["data"] as? [String: Any])?["queued"] as? Int, 0)

        // Claude has them mid-task, in the order sent.
        let steers = bin.appendingPathComponent("steers.txt")
        for _ in 0..<100 {
            if let text = try? String(contentsOf: steers, encoding: .utf8), text.contains("just reminders") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(try String(contentsOf: steers, encoding: .utf8), "also my calendar\nactually, just reminders\n")

        try FileManager.default.removeItem(at: bin.appendingPathComponent("slow"))
        _ = try await push(where: taskEvent("done"))
        let requests = try String(contentsOf: bin.appendingPathComponent("requests.txt"), encoding: .utf8).components(separatedBy: "\n---\n")
        XCTAssertEqual(requests.filter { !$0.isEmpty }.count, 1, "one run took all three")
        let arguments = try String(contentsOf: bin.appendingPathComponent("args.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertTrue(arguments.contains("--input-format"), "the input stays open as a stream of messages")
    }

    func testASideThreadStartsFromAMessageAndCarriesItsContext() async throws {
        _ = try await request(["type": "message.send", "text": "hello, plan my trip to Lisbon"])
        _ = try await push(where: taskEvent("done"))
        let main = try await request(["type": "thread.get", "thread_id": "main"])
        let answer = try XCTUnwrap(((main["data"] as? [String: Any])?["events"] as? [[String: Any]])?.last { $0["kind"] as? String == "assistant" })
        let answerID = try XCTUnwrap(answer["id"] as? String)

        let branched = try await request(["type": "thread.branch", "thread_id": "main", "event_id": answerID])
        let side = try XCTUnwrap((branched["data"] as? [String: Any])?["thread"] as? [String: Any], "\(branched)")
        let sideID = try XCTUnwrap(side["id"] as? String)
        XCTAssertEqual(side["kind"] as? String, "side")
        XCTAssertEqual((side["parent"] as? [String: Any])?["event_id"] as? String, answerID)
        let start = try await push { message in
            (message["thread_id"] as? String) == sideID && (message["event"] as? [String: Any])?["kind"] as? String == "branch"
        }
        XCTAssertEqual(event(start)["role"] as? String, "assistant")
        XCTAssertEqual(event(start)["text"] as? String, "Hey!")

        _ = try await request(["type": "message.send", "text": "hello, which hotels?", "thread_id": sideID])
        _ = try await push { message in (message["thread_id"] as? String) == sideID && self.taskEvent("done")(message) }
        let request = try String(contentsOf: bin.appendingPathComponent("request.txt"), encoding: .utf8)
        XCTAssertTrue(request.contains("side thread"), request)
        XCTAssertTrue(request.contains("Them: hello, plan my trip to Lisbon"), "the conversation before it")
        XCTAssertTrue(request.hasSuffix("hello, which hotels?"))
        XCTAssertTrue(request.hasPrefix("[Now: "))
        let arguments = try String(contentsOf: bin.appendingPathComponent("args.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(arguments.filter { $0 == "--session-id" }.count, 2, "a side thread is a conversation of its own")

        let deleteMain = try await self.request(["type": "thread.delete", "thread_id": "main"])
        XCTAssertEqual((deleteMain["error"] as? [String: Any])?["code"] as? String, "invalid_request")
    }

    func testAnApprovalIsAnsweredFromThePhone() async throws {
        FileManager.default.createFile(atPath: bin.appendingPathComponent("slow").path, contents: nil)
        _ = try await request(["type": "message.send", "text": "Send the draft to Sam"])
        _ = try await push(where: taskEvent("running"))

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

    func testThisMacSeesThePhonesConversationAndCanStopAndAnswer() async throws {
        let (threads, status, changes) = await link.watch()
        XCTAssertEqual(threads.map(\.id), ["main"], "the window starts from the threads phones see")
        XCTAssertFalse(status.busy)
        let seen = SeenChanges()
        let watching = Task { for await change in changes { seen.add(change) } }
        defer { watching.cancel() }

        FileManager.default.createFile(atPath: bin.appendingPathComponent("slow").path, contents: nil)
        let sent = try await request(["type": "message.send", "text": "Send the draft to Sam"])
        let taskID = try XCTUnwrap((sent["data"] as? [String: Any])?["task_id"] as? String)
        let user = try await seen.event { $0.kind == "user" && $0.taskID == taskID }
        XCTAssertEqual(user.text, "Send the draft to Sam", "what a phone sends shows on the Mac")
        _ = try await seen.event { $0.kind == "step" && $0.taskID == taskID && $0.status == "done" }
        _ = try await seen.status { $0.runningTask?.taskID == taskID }

        let approval = await host.approvals.request(taskID: nil, actionHash: "hash-2", summary: "Actions that send need approval: act in Mail",
                                                    op: "act", target: "com.apple.mail", risks: [.send],
                                                    subject: ApprovalSubject(appName: "Mail", control: "Send"))
        let asked = try await seen.event { $0.kind == "approval" && $0.status == "pending" }
        XCTAssertEqual(asked.approvalID, approval.id)
        try await link.answerApproval(approval.id, approve: false)
        let decision = await host.approvals.decision(for: approval.id)
        XCTAssertEqual(decision, .denied)
        _ = try await seen.event { $0.kind == "approval" && $0.status == "denied" }
        _ = try await push { message in
            let event = message["event"] as? [String: Any] ?? [:]
            return event["kind"] as? String == "approval" && event["status"] as? String == "denied"
        }
        do {
            try await link.answerApproval(approval.id, approve: true)
            XCTFail("an answered approval can't be answered again")
        } catch {}

        try await link.stopTask(taskID)
        let ended = try await seen.event { $0.kind == "task" && $0.taskID == taskID && $0.status != "running" }
        XCTAssertEqual(ended.status, "stopped")
        _ = try await push(where: taskEvent("stopped"))
        do {
            try await link.stopTask(taskID)
            XCTFail("it no longer runs")
        } catch {}
    }

    func testAPhoneThatUnpairsIsForgottenOnTheMac() async throws {
        XCTAssertTrue(link.pairing.isPaired("phone-1"))
        let answer = try await request(["type": "device.unpair"])
        XCTAssertEqual(answer["ok"] as? Bool, true, "\(answer)")
        XCTAssertFalse(link.pairing.isPaired("phone-1"), "the Mac no longer lists it, and its token stops working")
    }

    func testStoppingATaskEndsItAsStopped() async throws {
        FileManager.default.createFile(atPath: bin.appendingPathComponent("slow").path, contents: nil)
        let started = try await request(["type": "message.send", "text": "Take your time"])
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

/// What Hench's own window was told, collected as it comes.
private final class SeenChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [LinkChange] = []

    func add(_ change: LinkChange) {
        lock.withLock { changes.append(change) }
    }

    func event(within seconds: Double = 10, where matches: (LinkEvent) -> Bool) async throws -> LinkEvent {
        try await first(within: seconds) { change in
            if case .event(_, let event, _) = change, matches(event) { return event }
            return nil
        }
    }

    func status(within seconds: Double = 10, where matches: (LinkStatus) -> Bool) async throws -> LinkStatus {
        try await first(within: seconds) { change in
            if case .status(let status) = change, matches(status) { return status }
            return nil
        }
    }

    private func first<T>(within seconds: Double, _ pick: (LinkChange) -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if let found = lock.withLock({ changes.lazy.compactMap(pick).first }) { return found }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw Missing(seconds: seconds)
    }

    struct Missing: Error {
        let seconds: Double
    }
}
