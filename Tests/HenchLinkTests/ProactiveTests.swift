import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// A clock tests move by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ date: Date) { current = date }

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    func set(_ date: Date) { lock.withLock { current = date } }
}

/// New mail as the test hands it over, while the engine watches.
final class FakeMailSource: ProactiveMailSource, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable ([ProactiveMail]) async -> Void)?

    var watching: Bool { lock.withLock { handler != nil } }

    func start(onNew: @escaping @Sendable ([ProactiveMail]) async -> Void) async { lock.withLock { handler = onNew } }
    func stop() async { lock.withLock { handler = nil } }

    func deliver(_ mail: [ProactiveMail]) async {
        if let handler = lock.withLock({ handler }) { await handler(mail) }
    }
}

/// Every change phones would see, in order.
final class ChangeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [LinkChange] = []

    func add(_ change: LinkChange) { lock.withLock { changes.append(change) } }

    var events: [(thread: String, event: LinkEvent)] {
        lock.withLock {
            changes.compactMap { if case .event(let thread, let event, _) = $0 { return (thread, event) } else { return nil } }
        }
    }
}

/// Hench texting first: new mail and follow-ups, through a scripted planner, a fake mail source and a clock moved by
/// hand. The coordinator is real, so what phones and iCloud see is too.
final class ProactiveTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var harness: ScriptedHarness!
    private var link: LinkCoordinator!
    private var changes: ChangeLog!
    private var clock: TestClock!
    private var source: FakeMailSource!
    private var store: FollowUpStore!
    private var engine: ProactiveEngine!
    private var suite: String!
    private var defaults: UserDefaults!

    private static let utc = TimeZone(identifier: "UTC")!
    private let phone = PairedDevice(id: "icloud:phone-1", name: "iPhone", model: "", os: "", appVersion: "", tokenHash: "", pairedAt: 0,
                                     lastSeenAt: 0)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-proactive-\(UUID().uuidString)")
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        harness = ScriptedHarness()
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")))
        await link.start()
        changes = ChangeLog()
        await link.observe { [changes] in changes?.add($0) }
        clock = TestClock(Self.time("2026-12-03T10:00:00Z"))
        source = FakeMailSource()
        store = FollowUpStore(file: root.appendingPathComponent("follow-ups.json"))
        suite = "hench-proactive-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        // The morning brief would come due at 10:00; the tests about it turn it on.
        defaults.set(false, forKey: ProactiveEngine.morningBriefKey)
        engine = makeEngine()
        await engine.start()
    }

    override func tearDown() async throws {
        await engine?.stop()
        await link?.stop()
        defaults?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEngine(_ rules: ProactiveEngine.Rules = ProactiveEngine.Rules(lookEvery: 3600, timeZone: ProactiveTests.utc)) -> ProactiveEngine {
        let clock = clock!
        return ProactiveEngine(coordinator: link, followUps: store, mail: source, file: root.appendingPathComponent("proactive.json"),
                               defaults: defaults, rules: rules, now: { clock.now })
    }

    // MARK: Helpers

    private static func time(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func mail(_ subject: String, from: String = "Sam Lee <sam@example.com>", snippet: String = "Hi, quick one.") -> ProactiveMail {
        ProactiveMail(id: "m1.\(subject.replacingOccurrences(of: " ", with: "-"))", account: "Google", from: from, to: ["me@gmail.com"],
                      subject: subject, date: clock.now, snippet: snippet)
    }

    /// The next turn's answer.
    private func answer(_ text: String) {
        harness.then(.init(updates: [.textEnded(id: "t1", text: text)]))
    }

    /// What Hench sent on its own in the main thread.
    private func texts() async -> [String] {
        let main = await link.allThreads().first { $0.isMain }
        return (main?.events ?? []).filter { $0.kind == "assistant" && $0.taskID == nil }.compactMap(\.text)
    }

    private func assertTexts(_ expected: [String], _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async {
        let sent = await texts()
        XCTAssertEqual(sent, expected, message, file: file, line: line)
    }

    private func assertNoFollowUps(_ message: String, file: StaticString = #filePath, line: UInt = #line) async {
        let waiting = await store.all()
        XCTAssertTrue(waiting.isEmpty, message, file: file, line: line)
    }

    private func eventually(_ what: String, within seconds: Double = 5, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
        throw XCTSkip("gave up")
    }

    private func send(_ text: String) async throws -> JSONValue {
        try await link.handleCloud("message.send", ["type": "message.send", "text": .string(text)], device: phone)
    }

    /// Waits until Hench is done with the person.
    private func free() async throws {
        try await eventually("Hench to be free") { await !link.activity().busy }
    }

    // MARK: New mail

    func testNewMailIsLookedAtWithinSecondsAndBulkMailNeverReachesThePlanner() async throws {
        answer("Sam wants to move dinner to 8. Say yes?")
        await source.deliver([
            mail("Dinner Friday?"),
            mail("Your receipt", from: "Apple <no_reply@email.apple.com>"),
            mail("This week in AI", from: "The Batch <news@substack.com>"),
            mail("Big sale", from: "Shop <hello@shop.example>", snippet: "View this email in your browser. 40% off"),
        ])
        await engine.look()
        XCTAssertTrue(harness.started.isEmpty, "what comes in together gets a few seconds to arrive")
        clock.advance(2)
        await source.deliver([mail("Lease renewal", from: "Kim <kim@example.com>")])
        await engine.look()
        XCTAssertTrue(harness.started.isEmpty)

        clock.advance(4)
        await engine.look()
        let starts = harness.started
        XCTAssertEqual(starts.count, 1, "one turn for everything gathered")
        let request = try XCTUnwrap(starts.first?.request)
        XCTAssertTrue(request.contains("Dinner Friday?") && request.contains("Lease renewal"), request)
        XCTAssertTrue(request.contains("(id for email_read: m1.Dinner-Friday?)"))
        for bulk in ["Your receipt", "This week in AI", "Big sale"] {
            XCTAssertFalse(request.contains(bulk), "\(bulk) is bulk mail: the planner never sees it")
        }
        XCTAssertTrue(request.hasPrefix("[Now: "), "with the time, as every turn")
        XCTAssertTrue(request.contains("answer exactly [quiet]"))
        XCTAssertEqual(starts.first?.tools, ProactiveEngine.tools, "a turn of its own only reads")
        XCTAssertFalse(changes.events.contains { $0.thread == LinkThread.proactiveID }, "phones never see the turn")
        await assertTexts(["Sam wants to move dinner to 8. Say yes?"])
    }

    func testAtMostOneTurnAboutMailEveryTenMinutesAndACapOnTextsADay() async throws {
        await engine.stop()
        engine = makeEngine(.init(mailBatch: 0, mailGap: 600, mailTextsPerDay: 2, lookEvery: 3600, timeZone: Self.utc))
        await engine.start()

        answer("One.")
        await source.deliver([mail("A")])
        await engine.look()
        XCTAssertEqual(harness.started.count, 1)

        clock.advance(300)
        await source.deliver([mail("B")])
        await engine.look()
        XCTAssertEqual(harness.started.count, 1, "ten minutes between turns about mail")

        clock.advance(301)
        answer("[quiet]")
        await engine.look()
        XCTAssertEqual(harness.started.count, 2)
        await assertTexts(["One."], "[quiet] sends nothing")

        clock.advance(601)
        answer("Two.")
        await source.deliver([mail("C")])
        await engine.look()
        XCTAssertEqual(harness.started.count, 3)
        await assertTexts(["One.", "Two."])

        clock.advance(601)
        await source.deliver([mail("D")])
        await engine.look()
        XCTAssertEqual(harness.started.count, 3, "two texts about mail today is the cap ([quiet] doesn't count)")

        clock.set(Self.time("2026-12-04T10:00:00Z"))
        answer("Three.")
        await source.deliver([mail("E")])
        await engine.look()
        XCTAssertEqual(harness.started.count, 4, "a new day")
        let request = harness.started[3].request
        XCTAssertTrue(request.contains("Subject: E"))
        XCTAssertFalse(request.contains("Subject: D"), "mail past the cap was left for them")
        await assertTexts(["One.", "Two.", "Three."])
    }

    func testQuietHoursHoldMailAndChecksUntilMorningButAReminderKeepsItsTime() async throws {
        clock.set(Self.time("2026-12-03T23:00:00Z"))
        await source.deliver([mail("Contract")])
        _ = try await store.schedule(at: Self.time("2026-12-03T23:30:00Z"), about: "take the bins out", kind: .reminder, now: clock.now)
        _ = try await store.schedule(at: Self.time("2026-12-03T23:30:00Z"), about: "whether Kim signed", kind: .check, now: clock.now)

        clock.set(Self.time("2026-12-03T23:31:00Z"))
        answer("Bins go out tonight.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 1)
        let reminder = harness.started[0].request
        XCTAssertTrue(reminder.contains("A reminder they asked for (set 23:00, for 23:30): take the bins out"), reminder)
        XCTAssertFalse(reminder.contains("whether Kim signed") || reminder.contains("Contract"), "quiet hours hold the rest")
        XCTAssertFalse(reminder.contains("[quiet]"), "a reminder they asked for is always sent")
        await assertTexts(["Bins go out tonight."])
        let waiting = await store.all().map(\.about)
        XCTAssertEqual(waiting, ["whether Kim signed"])

        clock.set(Self.time("2026-12-04T03:00:00Z"))
        await engine.look()
        XCTAssertEqual(harness.started.count, 1, "still the night")

        clock.set(Self.time("2026-12-04T07:31:00Z"))
        answer("Kim signed the contract.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 2)
        XCTAssertTrue(harness.started[1].request.contains("Something you said you'd check back on (set yesterday 23:00, for yesterday 23:30): whether Kim signed"),
                      harness.started[1].request)
        answer("[quiet]")
        await engine.look()
        XCTAssertEqual(harness.started.count, 3, "and the mail that waited for the morning")
        XCTAssertTrue(harness.started[2].request.contains("Subject: Contract"))
        await assertTexts(["Bins go out tonight.", "Kim signed the contract."])
    }

    // MARK: What the person and the phone see

    func testATextReachesThePhoneOnceAndTheNextMainTurnOnceButTheTurnItselfNeverShows() async throws {
        let cloud = MemoryCloudStore()
        let sync = CloudSync(coordinator: link, store: cloud, directory: root.appendingPathComponent("cloud"), defaults: defaults,
                             timing: .init(window: 0.05, fetchEvery: 3600, renewEvery: 3600))
        await sync.start()
        let mac = link.server.macID

        answer("Kim sent the lease. Want me to look it over?")
        await source.deliver([mail("The lease", from: "Kim <kim@example.com>")])
        clock.advance(121)
        await engine.look()
        await assertTexts(["Kim sent the lease. Want me to look it over?"])
        try await eventually("the text's notification") {
            await cloud.records(ofType: "Alert").contains { $0.encrypted["body"] == "Kim sent the lease. Want me to look it over?" }
        }
        let alerts = await cloud.records(ofType: "Alert")
        XCTAssertEqual(alerts.count, 1, "one notification: the text, not the turn behind it")
        let names = await cloud.records.keys
        XCTAssertFalse(names.contains { $0.contains(".\(LinkThread.proactiveID)") }, "the turn of its own is never mirrored: \(names)")
        XCTAssertNotNil(names.first { $0.hasPrefix("event.\(mac).main.hench-") }, "the text is")

        let listed = try await link.handleCloud("threads.list", ["type": "threads.list"], device: phone)
        XCTAssertEqual(listed["threads"]?.arrayValue?.compactMap { $0["id"]?.stringValue }, ["main"])
        let tasks = try await link.handleCloud("tasks.list", ["type": "tasks.list"], device: phone)
        XCTAssertEqual(tasks["tasks"]?.arrayValue?.count, 0)
        do {
            _ = try await link.handleCloud("thread.get", ["type": "thread.get", "thread_id": "proactive"], device: phone)
            XCTFail("the hidden thread can't be read")
        } catch let error as LinkError {
            XCTAssertEqual(error.code, "not_found")
        }

        _ = try await send("yes please")
        try await eventually("their turn") { harness.started.count == 2 }
        try await free()
        let next = harness.started[1]
        XCTAssertNil(next.tools)
        XCTAssertNotEqual(next.session, harness.started[0].session, "Hench's own turns keep a conversation of their own")
        XCTAssertTrue(next.request.contains("[You texted them on your own, at "), next.request)
        XCTAssertTrue(next.request.contains("Kim sent the lease. Want me to look it over?]"))
        XCTAssertTrue(next.request.hasSuffix("\n\nyes please"))

        _ = try await send("thanks")
        try await eventually("their next turn") { harness.started.count == 3 }
        XCTAssertFalse(harness.started[2].request.contains("You texted them on your own"), "the main conversation hears of it once")
        try await free()
        await sync.stop()
    }

    func testAMessageFromThePersonStopsHenchOwnTurnAndTheNewsIsTriedAgainLater() async throws {
        harness.then(.init(updates: [], waits: true))
        await source.deliver([mail("Flight moved", from: "Qantas <qantas@example.com>")])
        clock.advance(121)
        let looking = Task { await engine.look() }
        try await eventually("Hench's own turn") { harness.started.count == 1 }

        let status = try await link.handleCloud("status", ["type": "status"], device: phone)
        XCTAssertEqual(status["busy"], false, "phones see Hench free: their message comes first")
        let sent = try await send("what's for dinner?")
        XCTAssertNil(sent["task_id"], "it starts once Hench's own turn has stopped")
        await looking.value
        try await eventually("their turn") { harness.started.count == 2 }
        XCTAssertTrue(harness.started[1].request.hasSuffix("what's for dinner?"))
        XCTAssertNil(harness.started[1].tools)
        try await free()
        await assertTexts([], "the stopped turn sends nothing")

        await engine.look()
        XCTAssertEqual(harness.started.count, 2, "not right after their turn: Hench waits until it has been free a minute")
        clock.advance(61)
        answer("Your flight moved to 7am.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 3)
        let again = harness.started[2].request
        XCTAssertTrue(again.contains("Subject: Flight moved"), "the same mail, again")
        XCTAssertTrue(again.contains("Them: what's for dinner?"), "with what they talked about since: \(again)")
        XCTAssertEqual(harness.started[2].session, harness.started[0].session)
        XCTAssertTrue(harness.started[2].resume, "Hench's own conversation goes on")
        await assertTexts(["Your flight moved to 7am."])
    }

    func testAnApprovalRaisedInHenchOwnTurnIsDeniedAndNeverShown() async throws {
        harness.then(.init(updates: [], waits: true))
        _ = try await store.schedule(at: clock.now, about: "call Mum", kind: .reminder, now: clock.now)
        let looking = Task { await engine.look() }
        try await eventually("Hench's own turn") { harness.started.count == 1 }
        let approval = await host.approvals.request(taskID: nil, actionHash: "hash-1", summary: "Actions that send need approval",
                                                    op: "email_send", target: "Mail", risks: [.send])
        try await eventually("the approval to be denied") { await host.approvals.decision(for: approval.id) == .denied }
        harness.current?.release()
        await looking.value
        XCTAssertFalse(changes.events.contains { $0.event.kind == "approval" }, "no phone was asked")
        await assertTexts(["Reminder: call Mum"], "an empty answer still reminds them")
    }

    func testATurnOfItsOwnThatTakesTooLongIsStoppedAndAReminderStillGoesOut() async throws {
        harness.then(.init(updates: [], waits: true))
        let end = await link.proactiveTurn("[From Hench, not from them: test]", tools: [], limit: 0.2)
        XCTAssertEqual(end, .failed("It took too long."))
        let activity = await link.activity()
        XCTAssertFalse(activity.busy)
        XCTAssertEqual(activity.turns, 0, "Hench's own turns aren't the person's")

        harness.then(.init(updates: [], failure: "Claude Code isn't signed in."))
        _ = try await store.schedule(at: clock.now, about: "pick up the dry cleaning", kind: .reminder, now: clock.now)
        await engine.look()
        await assertTexts(["Reminder: pick up the dry cleaning"], "a reminder they asked for goes out even when the planner can't write it")
        await assertNoFollowUps("and only once")
    }

    // MARK: Follow-ups

    func testFollowUpsAreScheduledListedCancelledAndSentWhenDue() async throws {
        let registry = OperationRegistry()
        let clock = clock!
        FollowUpOperation.register(registry, store: store, now: { clock.now }, timeZone: Self.utc)
        let operation = try XCTUnwrap(registry.operation(named: "follow_up"))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil })
        func call(_ args: [String: JSONValue]) async throws -> JSONValue {
            try await operation.handler(Arguments(args), context).structured
        }

        let check = try await call(["action": "schedule", "at": "in 2 hours", "about": "Ask Sam about Friday", "kind": "check"])
        XCTAssertEqual(check["scheduled"]?["when"], "12:00")
        XCTAssertEqual(check["scheduled"]?["kind"], "check")
        let reminder = try await call(["action": "schedule", "at": "2026-12-04T09:00", "about": "Call the bank"])
        XCTAssertEqual(reminder["scheduled"]?["kind"], "reminder", "a reminder unless said otherwise")
        XCTAssertEqual(reminder["scheduled"]?["at"], "2026-12-04T09:00:00Z")
        XCTAssertEqual(reminder["scheduled"]?["when"], "tomorrow 9:00")

        let listed = try await call(["action": "list"])
        XCTAssertEqual(listed["follow_ups"]?.arrayValue?.compactMap { $0["about"]?.stringValue }, ["Ask Sam about Friday", "Call the bank"],
                       "soonest first")
        let checkID = try XCTUnwrap(check["scheduled"]?["id"]?.stringValue)
        let cancelled = try await call(["action": "cancel", "id": .string(checkID)])
        XCTAssertEqual(cancelled["cancelled"]?["about"], "Ask Sam about Friday")
        let left = try await call(["action": "list"])
        XCTAssertEqual(left["follow_ups"]?.arrayValue?.count, 1)

        for wrong: [String: JSONValue] in [
            ["action": "cancel", "id": "f-nothing"],
            ["action": "schedule", "at": "2026-12-01T09:00", "about": "too late"],
            ["action": "schedule", "at": "someday", "about": "when?"],
            ["action": "schedule", "at": "in 1 hour", "about": " "],
        ] {
            do {
                _ = try await call(wrong)
                XCTFail("\(wrong) should fail")
            } catch let error as HostError {
                XCTAssertFalse(error.message.isEmpty)
            }
        }
        let reopened = await FollowUpStore(file: store.file).all()
        XCTAssertEqual(reopened.map(\.about), ["Call the bank"], "kept on disk")

        clock.set(Self.time("2026-12-04T08:59:00Z"))
        await engine.look()
        XCTAssertTrue(harness.started.isEmpty)
        clock.set(Self.time("2026-12-04T09:00:10Z"))
        answer("Time to call the bank: they close at 4.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 1)
        XCTAssertTrue(harness.started[0].request.contains("A reminder they asked for (set yesterday 10:00, for 9:00): Call the bank"),
                      harness.started[0].request)
        await assertTexts(["Time to call the bank: they close at 4."])
        await assertNoFollowUps("sent once")
    }

    func testWithTextMeFirstOffOnlyRemindersTheyAskedForGoOut() async throws {
        XCTAssertTrue(source.watching)
        await engine.setTextsFirst(false)
        XCTAssertFalse(source.watching, "the inboxes aren't watched")
        XCTAssertEqual(defaults.object(forKey: ProactiveEngine.textsFirstKey) as? Bool, false)
        await engine.mailArrived([mail("Dinner Friday?")])
        _ = try await store.schedule(at: clock.now, about: "whether Sam answered", kind: .check, now: clock.now)
        _ = try await store.schedule(at: clock.now, about: "dentist at 3", kind: .reminder, now: clock.now)
        clock.advance(200)
        answer("Dentist at 3.")
        await engine.look()
        await engine.look()
        XCTAssertEqual(harness.started.count, 1, "only the reminder")
        let request = harness.started[0].request
        XCTAssertTrue(request.contains("dentist at 3"))
        XCTAssertFalse(request.contains("whether Sam answered") || request.contains("Dinner Friday?"))
        await assertNoFollowUps("Hench's own check was dropped")
        await assertTexts(["Dentist at 3."])

        let reopened = makeEngine()
        let on = await reopened.textsFirst
        XCTAssertFalse(on, "the setting is kept")
        await engine.setTextsFirst(true)
        XCTAssertTrue(source.watching)
    }


    // MARK: Following through

    private func followUpOperation() throws -> (JSONValue) async throws -> JSONValue {
        let registry = OperationRegistry()
        let clock = clock!
        FollowUpOperation.register(registry, store: store, now: { clock.now }, timeZone: Self.utc)
        let operation = try XCTUnwrap(registry.operation(named: "follow_up"))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil })
        return { args in try await operation.handler(Arguments(args.objectValue ?? [:]), context).structured }
    }

    func testAWatchIsCheckedUntilItHappensAndItsLastCheckSaysHowItStands() async throws {
        let call = try followUpOperation()
        let watch = try await call(["action": "schedule", "kind": "watch", "every": "2 hours", "until": "in 5 hours",
                                    "about": "Sony WH-1000XM6 under $300 at https://example.com/headphones"])
        XCTAssertEqual(watch["scheduled"]?["every"], "2 hours")
        XCTAssertEqual(watch["scheduled"]?["when"], "12:00", "the first check is `every` from now")
        XCTAssertEqual(watch["scheduled"]?["until_when"], "15:00")
        let id = try XCTUnwrap(watch["scheduled"]?["id"]?.stringValue)

        clock.set(Self.time("2026-12-03T12:00:10Z"))
        answer("[quiet]")
        await engine.look()
        XCTAssertEqual(harness.started.count, 1)
        let first = harness.started[0].request
        XCTAssertTrue(first.contains("Something they asked you to watch for (since 10:00, checked every 2 hours, until 15:00; id \(id))"), first)
        XCTAssertTrue(first.contains("web_open and web_read"), "it may look at the page itself")
        XCTAssertTrue(first.contains("answer exactly [quiet]"), "nothing yet: nothing to send")
        XCTAssertFalse(first.contains("last check"))
        await assertTexts([])
        var waiting = await store.all()
        XCTAssertEqual(waiting.map(\.id), [id], "still watching")
        XCTAssertEqual(waiting.first?.at, Self.time("2026-12-03T14:00:10Z"), "checked again in two hours")

        clock.set(Self.time("2026-12-03T14:00:20Z"))
        answer("[quiet]")
        await engine.look()
        waiting = await store.all()
        XCTAssertEqual(waiting.first?.at, Self.time("2026-12-03T15:00:00Z"), "the last check is at its end")

        clock.set(Self.time("2026-12-03T15:00:05Z"))
        answer("Still $329 at example.com, so I've stopped watching. Want me to keep an eye on it for another week?")
        await engine.look()
        XCTAssertEqual(harness.started.count, 3)
        let last = harness.started[2].request
        XCTAssertTrue(last.contains("This is its last check."), last)
        XCTAssertFalse(last.contains("answer exactly [quiet]"), "the last check always tells them how it stands")
        await assertTexts(["Still $329 at example.com, so I've stopped watching. Want me to keep an eye on it for another week?"])
        await assertNoFollowUps("the watch is over")
    }

    func testAWatchThatSaysDoStartsTheWorkTheyAskedForInTheMainConversation() async throws {
        let call = try followUpOperation()
        _ = try await call(["action": "schedule", "kind": "watch", "every": "1 day", "until": "2026-12-05T09:00",
                            "about": "Has Sam replied to the invoice email? Due Friday 9:00", "then": "email Sam a short, friendly nudge about the invoice"])
        clock.set(Self.time("2026-12-04T10:00:00Z"))
        answer("[do] Sam hasn't replied, so I'm nudging him now.")
        await engine.look()
        let check = try XCTUnwrap(harness.started.first?.request)
        XCTAssertTrue(check.contains("When it's time, they asked you to: email Sam a short, friendly nudge about the invoice"), check)
        XCTAssertTrue(check.contains("answer [do]"), check)
        XCTAssertEqual(harness.started.first?.tools, ProactiveEngine.tools, "the check itself only reads")

        answer("Nudged Sam about the invoice.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 2, "the work starts at the next look")
        let work = harness.started[1]
        XCTAssertNil(work.tools, "work they asked for gets everything a conversation with them does")
        XCTAssertTrue(work.request.contains("do this now: email Sam a short, friendly nudge about the invoice"), work.request)
        try await free()
        let main = await link.allThreads().first { $0.isMain }
        let said = (main?.events ?? []).filter { $0.kind == "assistant" }.compactMap(\.text)
        XCTAssertEqual(said, ["Sam hasn't replied, so I'm nudging him now.", "Nudged Sam about the invoice."],
                       "they see why Hench started, then what it did")
        XCTAssertTrue((main?.events ?? []).contains { $0.kind == "task" && $0.status == "done" }, "as work in the main thread")
        await assertNoFollowUps("the watch and its work are done")
    }

    func testWorkTheyAskedForAtATimeRunsThenAndWaitsWhileHenchIsBusy() async throws {
        let call = try followUpOperation()
        let task = try await call(["action": "schedule", "kind": "task", "at": "2026-12-03T23:00", "about": "send Kim the Q3 report"])
        XCTAssertEqual(task["scheduled"]?["kind"], "task")
        XCTAssertEqual(StepDescriber.followUpTitle(["action": "schedule", "kind": "task", "at": "2026-12-03T23:00"], now: clock.now,
                                                   timeZone: Self.utc), "Set for 23:00")

        harness.then(.init(updates: [.textEnded(id: "t1", text: "On it.")], waits: true))
        _ = try await send("What's on today?")
        clock.set(Self.time("2026-12-03T23:00:30Z"))
        await engine.look()
        XCTAssertEqual(harness.started.count, 1, "Hench is busy with them: the work waits")
        harness.current?.release()
        try await free()

        answer("Sent Kim the Q3 report.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 2, "in quiet hours too: they chose the time")
        XCTAssertTrue(harness.started[1].request.contains("do this now: send Kim the Q3 report"), harness.started[1].request)
        try await free()
        await assertTexts(["Doing what you asked: send Kim the Q3 report"])
        await assertNoFollowUps("done once")
    }

    func testTheMorningBriefGoesOnceADayAtItsTimeAndAMissedOneIsSkipped() async throws {
        defaults.set(true, forKey: ProactiveEngine.morningBriefKey)
        defaults.set(7 * 60 + 45, forKey: ProactiveEngine.morningBriefAtKey)
        clock.set(Self.time("2026-12-04T07:44:00Z"))
        await engine.look()
        XCTAssertTrue(harness.started.isEmpty)

        clock.set(Self.time("2026-12-04T07:45:00Z"))
        answer("Morning! Dentist at 3, and Kim needs the report signed today.")
        await engine.look()
        XCTAssertEqual(harness.started.count, 1)
        let request = harness.started[0].request
        XCTAssertTrue(request.contains("time for their morning brief (each day at 7:45)"), request)
        XCTAssertTrue(request.contains("calendar_events") && request.contains("follow_up list"), request)
        await assertTexts(["Morning! Dentist at 3, and Kim needs the report signed today."])
        clock.advance(3600)
        await engine.look()
        XCTAssertEqual(harness.started.count, 1, "once a day")

        clock.set(Self.time("2026-12-05T12:00:00Z"))
        await engine.look()
        XCTAssertEqual(harness.started.count, 1, "more than four hours late: skipped, not sent at noon")
        clock.set(Self.time("2026-12-06T07:46:00Z"))
        answer("[quiet]")
        await engine.look()
        XCTAssertEqual(harness.started.count, 2, "and the next day's comes on time")

        await engine.setTextsFirst(false)
        clock.set(Self.time("2026-12-07T07:46:00Z"))
        await engine.look()
        XCTAssertEqual(harness.started.count, 2, "no brief with Text me first off")
    }

    func testTheMorningBriefIsMovedAndTurnedOffWhenTheyAsk() async throws {
        let registry = OperationRegistry()
        MorningBriefOperation.register(registry, suiteName: suite)
        let operation = try XCTUnwrap(registry.operation(named: "morning_brief"))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil })
        func call(_ args: [String: JSONValue]) async throws -> JSONValue { try await operation.handler(Arguments(args), context).structured }

        let moved = try await call(["action": "set", "at": "7am"])
        XCTAssertEqual(moved["at"], "7:00")
        XCTAssertEqual(moved["on"], true)
        XCTAssertEqual(defaults.integer(forKey: ProactiveEngine.morningBriefAtKey), 7 * 60)
        let off = try await call(["action": "off"])
        XCTAssertEqual(off["on"], false)
        defaults.set(false, forKey: ProactiveEngine.textsFirstKey)
        let on = try await call(["action": "on"])
        XCTAssertNotNil(on["note"], "it says the brief needs Text me first")
        do {
            _ = try await call(["action": "set", "at": "25:00"])
            XCTFail("not a time of day")
        } catch let error as HostError {
            XCTAssertFalse(error.message.isEmpty)
        }

        for (text, minute) in [("7:30", 450), ("07:30", 450), ("19:05", 1145), ("7", 420), ("7am", 420), ("7:30 pm", 1170),
                               ("12am", 0), ("12pm", 720), ("noon", 720)] {
            XCTAssertEqual(MorningBriefOperation.minuteOfDay(text), minute, text)
        }
        for text in ["24:00", "7:5", "13pm", "soon", ""] { XCTAssertNil(MorningBriefOperation.minuteOfDay(text), text) }
    }

    func testWatchIntervalsAreReadAndSaidAsAPersonWould() async throws {
        XCTAssertEqual(FollowUpTime.interval("2 hours"), 7200)
        XCTAssertEqual(FollowUpTime.interval("every 30 minutes"), 1800)
        XCTAssertEqual(FollowUpTime.interval("daily"), 86_400)
        XCTAssertEqual(FollowUpTime.interval("90m"), 5400)
        XCTAssertNil(FollowUpTime.interval("often"))
        XCTAssertEqual(FollowUpTime.span(1800), "30 minutes")
        XCTAssertEqual(FollowUpTime.span(3600), "1 hour")
        XCTAssertEqual(FollowUpTime.span(5400), "1.5 hours")
        XCTAssertEqual(FollowUpTime.span(2 * 86_400), "2 days")

        let call = try followUpOperation()
        for wrong: JSONValue in [
            ["action": "schedule", "kind": "watch", "about": "price", "every": "5 minutes"],
            ["action": "schedule", "kind": "watch", "about": "price"],
            ["action": "schedule", "kind": "watch", "about": "price", "every": "1 day", "until": "in 200 days"],
            ["action": "schedule", "kind": "watch", "about": "price", "every": "1 day", "until": "2026-12-01T09:00"],
        ] {
            do {
                _ = try await call(wrong)
                XCTFail("\(wrong) should fail")
            } catch let error as HostError {
                XCTAssertFalse(error.message.isEmpty)
            }
        }
        let reopened = await FollowUpStore(file: store.file).all()
        XCTAssertTrue(reopened.isEmpty)
    }

    // MARK: Pieces

    func testTimesAreReadAsGivenAndSaidAsAPersonWould() {
        let now = Self.time("2026-12-03T10:00:00Z")
        XCTAssertEqual(FollowUpTime.parse("in 2 hours", now: now, timeZone: Self.utc), Self.time("2026-12-03T12:00:00Z"))
        XCTAssertEqual(FollowUpTime.parse("90m", now: now, timeZone: Self.utc), Self.time("2026-12-03T11:30:00Z"))
        XCTAssertEqual(FollowUpTime.parse("a day", now: now, timeZone: Self.utc), Self.time("2026-12-04T10:00:00Z"))
        XCTAssertEqual(FollowUpTime.parse("2026-12-05T09:00:00+11:00", now: now, timeZone: Self.utc), Self.time("2026-12-04T22:00:00Z"))
        XCTAssertEqual(FollowUpTime.parse("2026-12-05", now: now, timeZone: Self.utc), Self.time("2026-12-05T09:00:00Z"), "a day alone is 9:00")
        XCTAssertNil(FollowUpTime.parse("soon", now: now, timeZone: Self.utc))
        XCTAssertEqual(FollowUpTime.phrase(Self.time("2026-12-03T15:30:00Z"), now: now, timeZone: Self.utc), "15:30")
        XCTAssertEqual(FollowUpTime.phrase(Self.time("2026-12-05T09:00:00Z"), now: now, timeZone: Self.utc), "Saturday 9:00")
        XCTAssertEqual(FollowUpTime.phrase(Self.time("2026-12-02T14:00:00Z"), now: now, timeZone: Self.utc), "yesterday 14:00")
        XCTAssertEqual(FollowUpTime.phrase(Self.time("2026-12-24T18:00:00Z"), now: now, timeZone: Self.utc), "24 Dec 18:00")

        XCTAssertEqual(StepDescriber.followUpTitle(["action": "schedule", "at": "2026-12-04T09:00"], now: now, timeZone: Self.utc),
                       "Reminder set for tomorrow 9:00")
        XCTAssertEqual(StepDescriber.followUpTitle(["action": "schedule", "at": "2026-12-05T09:00", "kind": "check"], now: now, timeZone: Self.utc),
                       "Follow-up set for Saturday 9:00")
        XCTAssertEqual(StepDescriber.followUpTitle(["action": "list"], now: now), "Checking follow-ups")
        XCTAssertEqual(StepDescriber.followUpTitle(["action": "cancel", "id": "f-1"], now: now), "Reminder cancelled")
        XCTAssertNil(StepDescriber().describe(tool: "mcp__hench__follow_up", input: ["action": "list"]).app, "not an app on the Mac")
    }

    func testBulkMailIsToldFromWhatTheSummaryShows() {
        func looksBulk(_ from: String, subject: String = "Hello", snippet: String = "", mailbox: String = "INBOX") -> Bool {
            ProactiveMail(id: "m1.x", account: "Google", mailbox: mailbox, from: from, subject: subject, date: nil, snippet: snippet).looksBulk
        }
        XCTAssertFalse(looksBulk("Sam Lee <sam@example.com>"))
        XCTAssertFalse(looksBulk("Kim <kim@example.com>", subject: "Big news: we're engaged!", snippet: "Newsletter-worthy, I know"), "news from a person is not a newsletter")
        XCTAssertTrue(looksBulk("GitHub <notifications@github.com>"))
        XCTAssertTrue(looksBulk("Bank <do-not-reply@bank.example>"))
        XCTAssertTrue(looksBulk("Uber <noreply@uber.com>"))
        XCTAssertTrue(looksBulk("Store <hello@email.store.example>"))
        XCTAssertTrue(looksBulk("Writer <writer@substack.com>"))
        XCTAssertTrue(looksBulk("Sam <sam@example.com>", mailbox: "Junk"))
        XCTAssertTrue(looksBulk("Shop <hi@shop.example>", snippet: "Having trouble? View this email in your browser"))
        // Plans of theirs come from no-reply senders too, and always get a look.
        XCTAssertFalse(looksBulk("Qantas <noreply@qantas.com.au>", subject: "Your booking confirmation: Sydney to New York"))
        XCTAssertFalse(looksBulk("Airline <no-reply@fly.example>", subject: "Check-in is open for your flight to Tokyo"))
        XCTAssertFalse(looksBulk("Hotels <reservations@email.hotels.example>", subject: "Your reservation is confirmed",
                                 snippet: "Unsubscribe"), "a booking, even from a mailing service")
        XCTAssertTrue(looksBulk("Qantas <noreply@qantas.com.au>", subject: "Your booking confirmation", mailbox: "Junk"), "junk stays junk")
        XCTAssertTrue(looksBulk("Airline <deals@fly.example>", subject: "Fares from $99 to Bali!", snippet: "Unsubscribe"), "an airline's sale isn't a plan")
        XCTAssertEqual(ProactiveEngine.textToSend("  [quiet] "), nil)
        XCTAssertEqual(ProactiveEngine.textToSend("Nothing worth it. [QUIET]"), nil)
        XCTAssertEqual(ProactiveEngine.textToSend(" Sam wrote. "), "Sam wrote.")
    }

    func testHenchOwnTurnsGetOnlyTheToolsThatRead() {
        var configuration = PlannerConfiguration(claudePath: "/bin/claude", henchExecutable: "/Apps/Hench.app/Hench", workingDirectory: URL(fileURLWithPath: "/tmp"))
        XCTAssertTrue(configuration.arguments(session: "s", resume: false).contains("mcp__hench__follow_up"), "every turn may set follow-ups")
        configuration.tools = ProactiveEngine.tools
        let arguments = configuration.arguments(session: "s", resume: false)
        let allowed = arguments.drop(while: { $0 != "--allowedTools" }).dropFirst().prefix(while: { $0 != "--disallowedTools" })
        XCTAssertEqual(Set(allowed), Set(["WebSearch"] + ProactiveEngine.tools.map { "mcp__hench__\($0)" }
                                         + Connectors.gmailReading.map(Connectors.gmailTool)), "and Gmail's reading tools")
        let denied = arguments.drop(while: { $0 != "--disallowedTools" }).dropFirst().prefix(while: { !$0.hasPrefix("--") })
        for tool in ["email_send", "email_reply", "act", "click_at", "type_text", "file_write", "shell_run", "web_click", "web_type"] {
            XCTAssertTrue(denied.contains("mcp__hench__\(tool)"), "\(tool) is denied")
        }
        XCTAssertTrue(allowed.contains("mcp__hench__email_draft"), "a draft for them to look over is allowed: it sends nothing")
        XCTAssertTrue(Set(ProactiveEngine.tools).isSubset(of: PlannerConfiguration.allowedTools))
    }
}
