import Foundation
import HostKit
import XCTest
@testable import MCP

/// A clock tests move by hand, so TTLs expire without waiting.
final class TestClock: @unchecked Sendable {
    private let date = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { date.current }
    func advance(_ seconds: TimeInterval) { date.withLock { $0 += seconds } }
}

/// 2025-11-25 core tasks: the client asks with `params.task`.
final class LegacyTaskTests: XCTestCase {
    private func startTask(_ peer: RawPeer, _ id: JSONValue, _ name: String, ttl: Int? = nil, arguments: JSONValue = [:]) async throws -> String {
        var task: [String: JSONValue] = [:]
        if let ttl { task["ttl"] = .number(Double(ttl)) }
        try await peer.request(id, "tools/call", ["name": .string(name), "arguments": arguments, "task": .object(task)])
        let created = try await peer.result(id)
        return try XCTUnwrap(created["task"]?["taskId"]?.stringValue)
    }

    func testAugmentedCallAnswersAtOnceAndResultWaits() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize("2025-11-25")
        try await fixture.peer.request(1, "tools/call", ["name": "slow", "arguments": ["tag": "t"], "task": ["ttl": 60_000]])
        let created = try await fixture.peer.result(1)
        let task = try XCTUnwrap(created["task"])
        XCTAssertEqual(task["status"], "working")
        XCTAssertEqual(task["ttl"], 60_000)
        XCTAssertEqual(task["pollInterval"], 1_000)
        XCTAssertNotNil(task["createdAt"]?.stringValue)
        XCTAssertNotNil(task["lastUpdatedAt"]?.stringValue)
        XCTAssertNil(created["content"], "a CreateTaskResult, not a CallToolResult")
        let taskID = try XCTUnwrap(task["taskId"]?.stringValue)
        try await fixture.recorder.wait(for: "t:start")

        try await fixture.peer.request(2, "tasks/get", ["taskId": .string(taskID)])
        let polled = try await fixture.peer.result(2)
        XCTAssertEqual(polled["status"], "working")

        try await fixture.peer.request(3, "tasks/list")
        let listed = try await fixture.peer.result(3)
        XCTAssertEqual(listed["tasks"]?.arrayValue?.compactMap { $0["taskId"]?.stringValue }, [taskID])

        // tasks/result blocks until the task ends, without holding up ping or the queue.
        try await fixture.peer.request(4, "tasks/result", ["taskId": .string(taskID)])
        try await fixture.peer.request(5, "ping")
        _ = try await fixture.peer.result(5)
        let early = await fixture.peer.hasReply(4)
        XCTAssertFalse(early)

        await fixture.gate.release()
        let result = try await fixture.peer.result(4)
        XCTAssertEqual(result["structuredContent"], ["tag": "t"])
        XCTAssertEqual(result["content"]?[0]?["text"], #"{"tag":"t"}"#)
        XCTAssertEqual(result["_meta"]?["io.modelcontextprotocol/related-task"], ["taskId": .string(taskID)])

        let status = try await fixture.peer.notification("notifications/tasks/status") { $0["params"]?["status"] == "completed" }
        XCTAssertEqual(status["params"]?["taskId"], .string(taskID))
        try await fixture.peer.request(6, "tasks/get", ["taskId": .string(taskID)])
        let done = try await fixture.peer.result(6)
        XCTAssertEqual(done["status"], "completed")
        XCTAssertNil(done["result"], "2025-11-25 tasks/get carries no result")
    }

    func testToolErrorFailsTheTaskAndResultIsTheToolError() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize("2025-11-25")
        let taskID = try await startTask(fixture.peer, 1, "badtask")
        try await fixture.peer.request(2, "tasks/result", ["taskId": .string(taskID)])
        let result = try await fixture.peer.result(2)
        XCTAssertEqual(result["isError"], true)
        XCTAssertEqual(result["structuredContent"]?["code"], "target_unavailable")
        try await fixture.peer.request(3, "tasks/get", ["taskId": .string(taskID)])
        let failed = try await fixture.peer.result(3)
        XCTAssertEqual(failed["status"], "failed")
    }

    func testTaskSupportIsEnforced() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize("2025-11-25")
        try await fixture.peer.request(1, "tools/call", ["name": "echo", "arguments": ["text": "x"], "task": [:]])
        let forbidden = try await fixture.peer.reply(1)
        XCTAssertEqual(forbidden["error"]?["code"], -32601)
        try await fixture.peer.request(2, "tools/call", ["name": "longjob", "arguments": [:]])
        let required = try await fixture.peer.reply(2)
        XCTAssertEqual(required["error"]?["code"], -32601)
        let taskID = try await startTask(fixture.peer, 3, "longjob")
        XCTAssertFalse(taskID.isEmpty)

        // A 2025-06-18 client knows nothing of tasks: task-only tools answer it inline, and `task` is ignored.
        let older = fixture.connect()
        _ = try await older.initialize("2025-06-18")
        try await older.request(1, "tools/call", ["name": "longjob", "arguments": [:]])
        let inline = try await older.result(1)
        XCTAssertEqual(inline["structuredContent"], ["long": true])
        try await older.request(2, "tasks/get", ["taskId": .string(taskID)])
        let value = try await older.result(2)
        XCTAssertEqual(value["taskId"], .string(taskID), "tasks/get still works; every connection shares the store")
    }

    func testCancellingARunningTaskStopsItsWork() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize("2025-11-25")
        let taskID = try await startTask(fixture.peer, 1, "slow", arguments: ["tag": "c"])
        try await fixture.recorder.wait(for: "c:start")
        try await fixture.peer.request(2, "tasks/cancel", ["taskId": .string(taskID)])
        let cancelled = try await fixture.peer.result(2)
        XCTAssertEqual(cancelled["status"], "cancelled")
        XCTAssertEqual(cancelled["taskId"], .string(taskID))
        try await fixture.recorder.wait(for: "c:cancelled:true")

        try await fixture.peer.request(3, "tasks/result", ["taskId": .string(taskID)])
        let result = try await fixture.peer.result(3)
        XCTAssertEqual(result["structuredContent"]?["code"], "cancelled")
        XCTAssertEqual(result["isError"], true)

        try await fixture.peer.request(4, "tasks/cancel", ["taskId": .string(taskID)])
        let again = try await fixture.peer.reply(4)
        XCTAssertEqual(again["error"]?["code"], -32602)
        XCTAssertEqual(again["error"]?["message"], "Cannot cancel task: already in terminal status 'cancelled'")

        // The serial turn was given back.
        try await fixture.peer.request(5, "tools/call", ["name": "pushy"])
        _ = try await fixture.peer.result(5)
    }

    func testListShowsOnlyThisConnectionsTasks() async throws {
        let fixture = Fixture()
        _ = try await fixture.peer.initialize("2025-11-25")
        _ = try await startTask(fixture.peer, 1, "longjob")
        let other = fixture.connect()
        _ = try await other.initialize("2025-11-25")
        try await other.request(1, "tasks/list")
        let listed = try await other.result(1)
        XCTAssertEqual(listed["tasks"], [])
    }

    func testTTLIsCappedAndExpiredTasksAreGoneAndStopped() async throws {
        let clock = TestClock()
        let store = TaskStore(options: .init(defaultTTLMs: 60_000, maxTTLMs: 120_000), now: { clock.now })
        let fixture = Fixture(tasks: store)
        _ = try await fixture.peer.initialize("2025-11-25")
        try await fixture.peer.request(1, "tools/call", ["name": "slow", "arguments": ["tag": "e"], "task": ["ttl": 10_000_000]])
        let created = try await fixture.peer.result(1)
        XCTAssertEqual(created["task"]?["ttl"], 120_000, "capped at maxTTLMs")
        let taskID = try XCTUnwrap(created["task"]?["taskId"]?.stringValue)
        try await fixture.recorder.wait(for: "e:start")

        // A waiter on tasks/result learns of the expiry too.
        try await fixture.peer.request(2, "tasks/result", ["taskId": .string(taskID)])
        try await Task.sleep(nanoseconds: 20_000_000)
        clock.advance(121)
        try await fixture.peer.request(3, "tasks/get", ["taskId": .string(taskID)])
        let expired = try await fixture.peer.reply(3)
        XCTAssertEqual(expired["error"], ["code": -32602, "message": "Failed to retrieve task: Task has expired"])
        try await fixture.recorder.wait(for: "e:cancelled:true")
        let waiter = try await fixture.peer.reply(2)
        XCTAssertEqual(waiter["error"]?["message"], "Failed to retrieve task: Task has expired")

        try await fixture.peer.request(4, "tasks/get", ["taskId": "no-such-task"])
        let unknown = try await fixture.peer.reply(4)
        XCTAssertEqual(unknown["error"]?["message"], "Failed to retrieve task: Task not found")

        let defaulted = try await startTask(fixture.peer, 5, "longjob")
        let task = try await store.task(defaulted)
        XCTAssertEqual(task.ttlMs, 60_000, "defaultTTLMs when the client names none")
    }

    func testRequestInputOutsideATaskIsAToolError() async throws {
        let fixture = Fixture()
        try await fixture.peer.request(1, "tools/call", ["name": "ask"])
        let result = try await fixture.peer.result(1)
        XCTAssertEqual(result["structuredContent"]?["code"], "invalid_arguments")
    }
}

/// The 2026-07-28 tasks extension: the server decides, and `tasks/get` carries the result.
final class ModernTaskTests: XCTestCase {
    private func call(_ peer: RawPeer, _ id: JSONValue, _ name: String, tasks: Bool = true, arguments: JSONValue = [:]) async throws {
        try await peer.request(id, "tools/call", ["name": .string(name), "arguments": arguments, "_meta": modernMeta(tasks: tasks)])
    }

    private func createdID(_ peer: RawPeer, _ id: JSONValue) async throws -> String {
        let created = try await peer.result(id)
        return try XCTUnwrap(created["taskId"]?.stringValue)
    }

    private func get(_ peer: RawPeer, _ id: JSONValue, _ taskID: String) async throws -> JSONValue {
        try await peer.request(id, "tasks/get", ["taskId": .string(taskID), "_meta": modernMeta(tasks: true)])
        return try await peer.result(id)
    }

    func testTaskLifecycleWithSubscription() async throws {
        let fixture = Fixture()
        try await call(fixture.peer, 1, "slow", arguments: ["tag": "m"])
        let created = try await fixture.peer.result(1)
        XCTAssertEqual(created["resultType"], "task")
        XCTAssertEqual(created["status"], "working")
        XCTAssertEqual(created["ttlMs"], 3_600_000)
        XCTAssertEqual(created["pollIntervalMs"], 1_000)
        XCTAssertNil(created["task"], "fields are inline in 2026-07-28")
        let taskID = try XCTUnwrap(created["taskId"]?.stringValue)
        try await fixture.recorder.wait(for: "m:start")

        try await fixture.peer.request("sub", "subscriptions/listen", [
            "notifications": ["taskIds": [.string(taskID)], "toolsListChanged": true], "_meta": modernMeta(tasks: true),
        ])
        let ack = try await fixture.peer.notification("notifications/subscriptions/acknowledged")
        XCTAssertEqual(ack["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"], "sub")
        XCTAssertEqual(ack["params"]?["notifications"]?["taskIds"], [.string(taskID)])

        let working = try await get(fixture.peer, 2, taskID)
        XCTAssertEqual(working["status"], "working")
        XCTAssertNil(working["result"])

        await fixture.gate.release()
        let pushed = try await fixture.peer.notification("notifications/tasks") { $0["params"]?["status"] == "completed" }
        XCTAssertEqual(pushed["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"], "sub")
        XCTAssertEqual(pushed["params"]?["result"]?["structuredContent"], ["tag": "m"])

        let done = try await get(fixture.peer, 3, taskID)
        XCTAssertEqual(done["status"], "completed")
        XCTAssertEqual(done["result"]?["structuredContent"], ["tag": "m"])
        XCTAssertEqual(done["resultType"], "complete")

        // A tool registered now reaches the subscription.
        fixture.server.registry.register(MCPTool(name: "late")) { _, _ in ToolOutput() }
        let changed = try await fixture.peer.notification("notifications/tools/list_changed")
        XCTAssertEqual(changed["params"]?["_meta"]?["io.modelcontextprotocol/subscriptionId"], "sub")

        // Cancelling the subscription ends it with no reply.
        try await fixture.peer.cancel("sub")
        try await Task.sleep(nanoseconds: 30_000_000)
        let answered = await fixture.peer.hasReply("sub")
        XCTAssertFalse(answered)
    }

    func testToolErrorsCompleteTheTask() async throws {
        let fixture = Fixture()
        try await call(fixture.peer, 1, "badtask")
        let taskID = try await createdID(fixture.peer, 1)
        var task: JSONValue = .null
        for attempt in 0..<100 {
            task = try await get(fixture.peer, .number(Double(10 + attempt)), taskID)
            if task["status"] != "working" { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(task["status"], "completed", "the extension completes a task whose tool result has isError")
        XCTAssertEqual(task["result"]?["isError"], true)
    }

    func testRemovedMethodsAndCancelAcknowledgement() async throws {
        let fixture = Fixture()
        try await call(fixture.peer, 1, "longjob")
        let taskID = try await createdID(fixture.peer, 1)
        for (index, method) in ["tasks/result", "tasks/list"].enumerated() {
            try await fixture.peer.request(.number(Double(2 + index)), method, ["taskId": .string(taskID), "_meta": modernMeta(tasks: true)])
            let reply = try await fixture.peer.reply(.number(Double(2 + index)))
            XCTAssertEqual(reply["error"]?["code"], -32601, method)
        }
        try await fixture.peer.request(4, "tasks/cancel", ["taskId": .string(taskID), "_meta": modernMeta(tasks: true)])
        let ack = try await fixture.peer.result(4)
        XCTAssertEqual(ack, ["resultType": "complete", "_meta": ["io.modelcontextprotocol/serverInfo": ["name": "test-host", "version": "1.0"]]])
    }

    func testWithoutTheExtensionCallsRunInlineAndTaskOnlyToolsAreRefused() async throws {
        let fixture = Fixture()
        await fixture.gate.release()
        try await call(fixture.peer, 1, "slow", tasks: false)
        let inline = try await fixture.peer.result(1)
        XCTAssertEqual(inline["resultType"], "complete")
        XCTAssertEqual(inline["structuredContent"], ["tag": "slow"])

        try await call(fixture.peer, 2, "longjob", tasks: false)
        let refused = try await fixture.peer.reply(2)
        XCTAssertEqual(refused["error"]?["code"], -32021)
        XCTAssertEqual(refused["error"]?["data"]?["requiredCapabilities"], ["extensions": ["io.modelcontextprotocol/tasks": [:]]])

        try await fixture.peer.request(3, "tasks/get", ["taskId": "x", "_meta": modernMeta(tasks: false)])
        let get = try await fixture.peer.reply(3)
        XCTAssertEqual(get["error"]?["code"], -32021)
    }

    func testInputRequestsAreAnsweredWithUpdate() async throws {
        let fixture = Fixture()
        try await call(fixture.peer, 1, "ask")
        let taskID = try await createdID(fixture.peer, 1)
        var task: JSONValue = .null
        for attempt in 0..<100 {
            task = try await get(fixture.peer, .number(Double(10 + attempt)), taskID)
            if task["status"] == "input_required" { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(task["status"], "input_required")
        XCTAssertEqual(task["inputRequests"]?["name"]?["method"], "elicitation/create")

        try await fixture.peer.request(2, "tasks/update", [
            "taskId": .string(taskID), "_meta": modernMeta(tasks: true),
            "inputResponses": ["name": ["action": "accept", "content": ["name": "Ada"]]],
        ])
        _ = try await fixture.peer.result(2)
        for attempt in 0..<100 {
            task = try await get(fixture.peer, .number(Double(200 + attempt)), taskID)
            if task["status"] == "completed" { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(task["result"]?["structuredContent"], ["hello": "Ada"])
    }
}

/// The store's own API, which the host's run_task and get_task tools use.
final class TaskStoreTests: XCTestCase {
    func testHostCreatedTasksAreVisibleOverMCP() async throws {
        let fixture = Fixture()
        let task = await fixture.server.tasks.create(statusMessage: "Exporting")
        _ = try await fixture.peer.initialize("2025-11-25")
        try await fixture.peer.request(1, "tasks/get", ["taskId": .string(task.id)])
        let polled = try await fixture.peer.result(1)
        XCTAssertEqual(polled["statusMessage"], "Exporting")

        try await fixture.peer.request(2, "tasks/result", ["taskId": .string(task.id)])
        await fixture.server.tasks.complete(task.id, result: ToolResult.success(ToolOutput(structured: ["file": "a.pdf"])))
        let result = try await fixture.peer.result(2)
        XCTAssertEqual(result["structuredContent"], ["file": "a.pdf"])
    }

    func testInputKeysAreSingleUseAndAnswersMayComeEarlyOrInParts() async throws {
        let store = TaskStore()
        let started = await store.start { handle in
            do {
                let first = try await handle.requestInput(["a": "?", "b": "?"])
                _ = try? await handle.requestInput(["a": "again?"])
                return .result(.object(first))
            } catch {
                return .error(.internalError("\(error)"))
            }
        }
        // Wait for input_required, then answer in two parts.
        var task = try await store.task(started.id)
        for _ in 0..<200 where task.status != .inputRequired {
            try await Task.sleep(nanoseconds: 2_000_000)
            task = try await store.task(started.id)
        }
        try await store.provideInput(started.id, ["a": 1, "zzz": "ignored"])
        let partial = try await store.task(started.id)
        XCTAssertEqual(partial.status, .inputRequired)
        XCTAssertEqual(Array(partial.inputRequests.keys), ["b"])
        try await store.provideInput(started.id, ["b": 2])
        let done = try await store.waitUntilTerminal(started.id)
        XCTAssertEqual(done.status, .completed)
        XCTAssertEqual(done.outcome, .result(["a": 1, "b": 2]))
    }
}
