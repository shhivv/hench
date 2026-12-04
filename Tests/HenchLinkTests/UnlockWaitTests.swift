import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// A screen the test locks and unlocks, telling whoever watches.
final class TestScreen: ScreenLockSource, @unchecked Sendable {
    private let lock = NSLock()
    private var locked: Bool
    private var watchers: [AsyncStream<Bool>.Continuation] = []

    init(locked: Bool) { self.locked = locked }

    var isLocked: Bool { lock.withLock { locked } }

    func set(locked: Bool) {
        let watchers = lock.withLock { () -> [AsyncStream<Bool>.Continuation] in
            self.locked = locked
            return self.watchers
        }
        for watcher in watchers { watcher.yield(locked) }
    }

    func changes() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        lock.withLock { watchers.append(continuation) }
        return stream
    }
}

/// While their computer is locked, work that needs a window waits for it: Hench texts once, the task waits without
/// running Claude, picks up by itself when the screen unlocks (and survives a restart), and Stop cancels it. Each turn
/// says whether the screen is locked, and steps refused because it is aren't shown.
final class UnlockWaitTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var harness: ScriptedHarness!
    private var screen: TestScreen!
    private var link: LinkCoordinator!
    private var changes: ChangeLog!

    private let phone = PairedDevice(id: "icloud:phone-1", name: "iPhone", model: "", os: "", appVersion: "", tokenHash: "", pairedAt: 0,
                                     lastSeenAt: 0)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-unlock-\(UUID().uuidString)")
        screen = TestScreen(locked: true)
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false), screen: screen)
        // A tool that reads windows, as the real observe does.
        host.operations.register(OperationSpec(name: "observe", title: "Read a window", description: "", inputSchema: Schema.object([:]),
                                               opClass: .observe, group: .driver, readOnly: true, needsScreen: true)) { _, _ in OperationResult() }
        harness = ScriptedHarness()
        link = makeLink()
        await link.start()
        changes = ChangeLog()
        await link.observe { [changes] in changes?.add($0) }
    }

    override func tearDown() async throws {
        await link?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func makeLink() -> LinkCoordinator {
        LinkCoordinator(host: host, identity: try! LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                        version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")), unlockSettle: 0)
    }

    // MARK: Helpers

    @discardableResult
    private func send(_ text: String) async throws -> JSONValue {
        try await link.handleCloud("message.send", ["type": "message.send", "text": .string(text)], device: phone)
    }

    private func eventually(_ what: String, within seconds: Double = 5, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func main() async -> LinkThread? { await link.allThreads().first { $0.isMain } }

    private func taskStatus(_ taskID: String) async -> String? {
        await main()?.event("\(taskID)-task")?.status
    }

    private func busy() async -> Bool { await link.activity().busy }

    /// Hench's own texts in the main thread (no task): what it said that wasn't Claude's.
    private func ownTexts() async -> [String] {
        (await main()?.events ?? []).filter { $0.kind == "assistant" && $0.taskID == nil }.compactMap(\.text)
    }

    /// A turn that tries a window, is refused because the screen is locked, and hands what's left to Hench.
    private func waitingTurn(_ task: String, calls: Int = 1) -> ScriptedHarness.Turn {
        var updates: [PlannerUpdate] = [
            .textEnded(id: "t1", text: "On it."),
            .toolStarted(id: "o1", name: "mcp__hench__observe", input: ["pid": 1]),
            .toolFinished(id: "o1", output: #"{"code":"screen_locked"}"#, isError: true),
        ]
        for call in 0..<calls {
            updates += [.toolStarted(id: "w\(call)", name: "mcp__hench__wait_for_unlock", input: ["task": .string(task)]),
                        .toolFinished(id: "w\(call)", output: #"{"waiting":true}"#, isError: false)]
        }
        return .init(updates: updates)
    }

    private func startWaiting(_ task: String = "Export the Q3 deck from Keynote as a PDF", calls: Int = 1) async throws -> String {
        harness.then(waitingTurn(task, calls: calls))
        let sent = try await send("Export my Q3 deck as a PDF")
        let taskID = try XCTUnwrap(sent["task_id"]?.stringValue)
        try await eventually("the task to wait") { await taskStatus(taskID) == "waiting" }
        return taskID
    }

    // MARK: Tests

    func testEachTurnSaysWhetherTheComputerIsLocked() async throws {
        _ = try await send("hello")
        try await eventually("the turn") {
            let busy = await busy()
            return !busy && harness.started.count == 1
        }
        XCTAssertTrue(harness.started[0].request.contains("[Their computer is locked right now: windows, screenshots, clicks and typing won't work"),
                      harness.started[0].request)
        screen.set(locked: false)
        _ = try await send("and now?")
        try await eventually("the next turn") { harness.started.count == 2 }
        XCTAssertTrue(harness.started[1].request.contains("[Their computer is unlocked.]"), harness.started[1].request)
        XCTAssertFalse(harness.started[1].request.contains("locked right now"))
    }

    func testWorkThatNeedsAWindowWaitsAndPicksUpWhenTheScreenUnlocks() async throws {
        let taskID = try await startWaiting()
        var texts = await ownTexts()
        XCTAssertEqual(texts, [LinkCoordinator.waitingText], "Hench texts once that it'll do it once it's unlocked")
        var thread = await main()
        XCTAssertFalse(thread?.events.contains { $0.kind == "step" } ?? true, "the window it couldn't read while locked, and the wait, aren't steps")
        XCTAssertEqual(thread?.unlockWaits.map(\.task), ["Export the Q3 deck from Keynote as a PDF"])
        XCTAssertEqual(thread?.status, "idle", "waiting isn't working: other messages are answered")
        let status = try await link.handleCloud("status", ["type": "status"], device: phone)
        XCTAssertEqual(status["busy"], false)

        // While it stays locked, nothing runs: no more Claude calls.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(harness.started.count, 1)

        // Something else in the meantime is answered as usual, and the work still waits.
        harness.then(.init(updates: [.textEnded(id: "t2", text: "Sunny.")]))
        _ = try await send("weather?")
        try await eventually("the other answer") {
            let busy = await busy()
            return harness.started.count == 2 && !busy
        }
        var task = await taskStatus(taskID)
        XCTAssertEqual(task, "waiting")
        XCTAssertEqual(harness.started.count, 2)

        harness.then(.init(updates: [
            .toolStarted(id: "o2", name: "mcp__hench__observe", input: ["pid": 1]),
            .toolFinished(id: "o2", output: "{}", isError: false),
            .textEnded(id: "t3", text: "Done, it's in your Downloads."),
        ], waits: true))
        screen.set(locked: false)
        try await eventually("the work to pick up") { harness.started.count == 3 }
        let resumed = harness.started[2]
        XCTAssertTrue(resumed.request.contains("their computer is unlocked now. Do what was waiting for it: Export the Q3 deck from Keynote as a PDF"),
                      resumed.request)
        XCTAssertTrue(resumed.resume, "the same conversation goes on")
        XCTAssertEqual(resumed.session, harness.started[0].session)
        task = await taskStatus(taskID)
        XCTAssertEqual(task, "running", "the same task, running again")
        thread = await main()
        XCTAssertEqual(thread?.unlockWaits.count, 0)
        harness.current?.release()
        try await eventually("the result") { await taskStatus(taskID) == "done" }
        thread = await main()
        XCTAssertEqual(thread?.event("\(taskID)-task")?.summary, "Done, it's in your Downloads.", "the result is texted as the task's last words")
        let step = thread?.events.last { $0.kind == "step" && $0.taskID == taskID }
        XCTAssertEqual(step?.status, "done", "once unlocked, the window work shows as steps")
        texts = await ownTexts()
        XCTAssertEqual(texts, [LinkCoordinator.waitingText], "told once")
        XCTAssertEqual(harness.started.count, 3)
    }

    func testHenchTextsOnceEvenWhenTheWorkWaitsAgain() async throws {
        let taskID = try await startWaiting(calls: 2)
        var texts = await ownTexts()
        XCTAssertEqual(texts, [LinkCoordinator.waitingText], "asked twice in a turn: one text")
        let thread = await main()
        XCTAssertEqual(thread?.unlockWaits.count, 1)

        // It unlocks, and locks again before the work is done: the picked-up turn has to wait again, quietly.
        harness.then(.init(updates: [], waits: true))
        screen.set(locked: false)
        try await eventually("the work to pick up") { harness.started.count == 2 }
        screen.set(locked: true)
        let run = try XCTUnwrap(harness.current)
        // The turn now running is handed a wait, as a planner would after a refused window.
        run.send([.toolStarted(id: "w9", name: "mcp__hench__wait_for_unlock", input: ["task": "Export the Q3 deck from Keynote as a PDF"]),
                  .toolFinished(id: "w9", output: "{}", isError: false)])
        run.release()
        try await eventually("the task to wait again") { await taskStatus(taskID) == "waiting" }
        texts = await ownTexts()
        XCTAssertEqual(texts, [LinkCoordinator.waitingText], "not told again")
        let sent = changes.events.filter { $0.event.kind == "assistant" && $0.event.taskID == nil }
        XCTAssertEqual(Set(sent.map(\.event.id)).count, 1, "phones got one text")
    }

    func testStopCancelsWorkWaitingForAnUnlock() async throws {
        let taskID = try await startWaiting()
        _ = try await link.handleCloud("task.stop", ["type": "task.stop", "task_id": .string(taskID)], device: phone)
        let thread = await main()
        XCTAssertEqual(thread?.event("\(taskID)-task")?.status, "stopped")
        XCTAssertEqual(thread?.event("\(taskID)-task")?.summary, "Stopped")
        XCTAssertEqual(thread?.unlockWaits.count, 0)
        screen.set(locked: false)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(harness.started.count, 1, "nothing picks up once stopped")
        do {
            try await link.stopTask(taskID)
            XCTFail("it no longer waits")
        } catch {}
    }

    func testWaitingWorkOutlivesARestartAndPicksUpWhenUnlocked() async throws {
        let taskID = try await startWaiting()
        await link.stop()
        link = makeLink()
        await link.start()
        let task = await taskStatus(taskID)
        XCTAssertEqual(task, "waiting", "kept with its conversation")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(harness.started.count, 1, "still locked: still waiting")
        screen.set(locked: false)
        try await eventually("the work to pick up after the restart") { harness.started.count == 2 }
        XCTAssertTrue(harness.started[1].request.contains("Do what was waiting for it"))
        try await eventually("the result") { await taskStatus(taskID) == "done" }
        let texts = await ownTexts()
        XCTAssertEqual(texts, [LinkCoordinator.waitingText])
    }

    func testWorkWaitingMoreThanADayIsLetGo() async throws {
        let taskID = try await startWaiting()
        await link.expireUnlockWaits(now: Date().addingTimeInterval(LinkCoordinator.longestUnlockWait + 60))
        let thread = await main()
        XCTAssertEqual(thread?.event("\(taskID)-task")?.status, "failed")
        XCTAssertEqual(thread?.unlockWaits.count, 0)
        screen.set(locked: false)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(harness.started.count, 1)
    }

    func testWaitForUnlockRefusesWhenTheScreenIsUnlocked() async throws {
        let registry = OperationRegistry()
        UnlockOperation.register(registry, screen: screen)
        let operation = try XCTUnwrap(registry.operation(named: UnlockOperation.name))
        let context = host.context(caller: Caller(.local, name: "test"), session: "s")
        let waiting = try await operation.handler(Arguments(["task": "Export the deck"]), context)
        XCTAssertEqual(waiting.structured["waiting"], true)
        screen.set(locked: false)
        do {
            _ = try await operation.handler(Arguments(["task": "Export the deck"]), context)
            XCTFail("unlocked: do it now")
        } catch let error as HostError {
            XCTAssertTrue(error.message.contains("isn't locked"), error.message)
        }
        XCTAssertTrue(PlannerConfiguration.allowedTools.contains(UnlockOperation.name), "Claude gets it")
    }
}
