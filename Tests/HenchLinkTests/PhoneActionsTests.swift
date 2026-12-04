import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// A clock moved by hand.
private final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_796_286_600)
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// Phones on the local network, as the link server shows them: who is connected, what was sent to whom, and an answer
/// each phone gives at once (or none).
private final class FakeLocalPhones: PhoneLocalLink, @unchecked Sendable {
    private let lock = NSLock()
    private var connected: Set<String>
    private(set) var sent: [(device: String, message: JSONValue)] = []
    /// The phone's `action.result` for an action (its `ok`, `data` and `error`); nil leaves it unanswered.
    var answer: (@Sendable (JSONValue) -> JSONValue?)?
    weak var actions: PhoneActions?

    init(_ connected: Set<String>) { self.connected = connected }

    func set(_ connected: Set<String>) { lock.withLock { self.connected = connected } }
    var messages: [(device: String, message: JSONValue)] { lock.withLock { sent } }

    var connectedDeviceIDs: Set<String> { lock.withLock { connected } }

    func send(_ message: [String: Any], toDevice deviceID: String) -> Bool {
        let action = JSONValue(any: message)
        guard lock.withLock({ connected.contains(deviceID) }) else { return false }
        lock.withLock { sent.append((deviceID, action)) }
        if var body = answer?(action)?.objectValue, let id = action["id"] {
            body["id"] = id
            let actions = actions
            Task { _ = await actions?.answer(.object(body), from: deviceID) }
        }
        return true
    }
}

/// iCloud's side for actions: what was posted and removed.
private final class FakeMailbox: PhoneActionMailbox, @unchecked Sendable {
    private let lock = NSLock()
    var allows = true
    private(set) var posted: [(id: String, phone: String, action: JSONValue)] = []
    private(set) var removed: [String] = []

    var posts: [(id: String, phone: String, action: JSONValue)] { lock.withLock { posted } }
    var removals: [String] { lock.withLock { removed } }

    func post(_ action: JSONValue, id: String, phone: String) async -> Bool {
        lock.withLock {
            guard allows else { return false }
            posted.append((id, phone, action))
            return true
        }
    }

    func remove(actionID: String) async { lock.withLock { removed.append(actionID) } }
}

private func code(_ error: Error) -> String { HostError.from(error).code.rawValue }

/// Which phone Hench asks, and how: the one texted from most recently that is reachable now.
final class PhoneChoiceTests: XCTestCase {
    private let clock = HandClock()

    private func actions(timeout: TimeInterval = 1) -> PhoneActions {
        let clock = clock
        return PhoneActions(timeout: timeout, now: { clock.now })
    }

    func testThePhoneTextedFromLastIsAskedOnTheLocalNetwork() async {
        let actions = actions()
        let local = FakeLocalPhones(["phone-a", "phone-b"])
        await actions.attach(local: local)
        let none = await actions.choice()
        XCTAssertNotNil(none, "a connected phone is reachable even before it texts")
        await actions.heard(from: "phone-a", texted: true)
        clock.advance(5)
        await actions.heard(from: "phone-b", texted: true)
        clock.advance(5)
        await actions.heard(from: "phone-a")
        var choice = await actions.choice()
        XCTAssertEqual(choice?.phone, "phone-b", "texting counts, not any request")
        XCTAssertEqual(choice?.route, .local)
        local.set(["phone-a"])
        choice = await actions.choice()
        XCTAssertEqual(choice?.phone, "phone-a", "the most recent of those reachable now")
    }

    func testAPhoneSeenThroughICloudIsReachableThereForTwoMinutes() async {
        let actions = actions()
        let local = FakeLocalPhones(["phone-a"])
        await actions.attach(local: local)
        await actions.heard(from: "phone-a", texted: true)
        clock.advance(10)
        await actions.heard(from: "icloud:phone-c", texted: true)
        var choice = await actions.choice()
        XCTAssertEqual(choice?.phone, "phone-a", "without Hench Cloud, iCloud reaches no one")
        let mailbox = FakeMailbox()
        await actions.attach(cloud: mailbox)
        choice = await actions.choice()
        XCTAssertEqual(choice?.phone, "phone-c")
        XCTAssertEqual(choice?.route, .cloud)
        clock.advance(121)
        choice = await actions.choice()
        XCTAssertEqual(choice?.phone, "phone-a", "two minutes on, phone-c is no longer reachable through iCloud")
        await actions.seen(throughCloud: "phone-c", at: clock.now.addingTimeInterval(-30))
        choice = await actions.choice()
        XCTAssertEqual(choice?.phone, "phone-c", "its Device record says it was there 30 seconds ago")
        local.set(["phone-c"])
        choice = await actions.choice()
        XCTAssertEqual(choice?.route, .local, "on the local network when it is connected there too")
        await actions.detach(cloud: mailbox)
        local.set([])
        let gone = await actions.choice()
        XCTAssertNil(gone)
    }

    func testWithNoPhoneReachableTheToolSaysWhatToDoInstead() async {
        let actions = actions()
        await actions.attach(local: FakeLocalPhones([]))
        do {
            _ = try await actions.perform("iphone_timer", args: ["action": "list"])
            XCTFail("asked a phone that isn't there")
        } catch {
            XCTAssertEqual(code(error), "unavailable")
            XCTAssertTrue(HostError.from(error).message.contains("reminders_create"), HostError.from(error).message)
        }
    }

    func testAnswersComeOnlyFromThePhoneAskedAndOnlyOnce() async throws {
        let actions = actions(timeout: 5)
        let local = FakeLocalPhones(["phone-a"])
        await actions.attach(local: local)
        let call = Task { try await actions.perform("iphone_location", args: [:]) }
        var id: String?
        for _ in 0..<200 {
            id = local.messages.first?.message["id"]?.stringValue
            if id != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let actionID = try XCTUnwrap(id)
        let stranger = await actions.answer(["id": .string(actionID), "ok": true, "data": ["latitude": 0]], from: "phone-b")
        XCTAssertFalse(stranger, "another phone can't answer for it")
        let answered = await actions.answer(["id": .string(actionID), "ok": true, "data": ["latitude": 13.04, "longitude": 80.23]],
                                            from: "phone-a")
        XCTAssertTrue(answered)
        let again = await actions.answer(["id": .string(actionID), "ok": true, "data": [:]], from: "phone-a")
        XCTAssertFalse(again, "answered once")
        let result = try await call.value
        XCTAssertEqual(result["latitude"], 13.04)
        let waiting = await actions.waitingCount
        XCTAssertEqual(waiting, 0)
    }

    func testThroughICloudAnAnsweredActionIsRemovedAndATimedOutOneLeftToExpire() async throws {
        let actions = actions(timeout: 0.3)
        let mailbox = FakeMailbox()
        await actions.attach(cloud: mailbox)
        await actions.heard(from: "icloud:phone-c", texted: true)
        let call = Task { try await actions.perform("iphone_timer", args: ["action": "list"]) }
        for _ in 0..<200 where mailbox.posts.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        let posted = try XCTUnwrap(mailbox.posts.first)
        XCTAssertEqual(posted.phone, "phone-c", "the phone's own id, without icloud:")
        XCTAssertEqual(posted.action["type"], "action")
        XCTAssertEqual(posted.action["name"], "iphone_timer")
        XCTAssertEqual(posted.action["id"]?.stringValue, posted.id)
        _ = await actions.answer(["id": .string(posted.id), "ok": true, "data": ["timers": []]], from: "icloud:phone-c")
        _ = try await call.value
        for _ in 0..<200 where mailbox.removals.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(mailbox.removals, [posted.id])

        do {
            _ = try await actions.perform("iphone_timer", args: ["action": "list"])
            XCTFail("no answer is a timeout")
        } catch {
            XCTAssertEqual(code(error), "timeout")
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(mailbox.removals.count, 1, "a timed-out action stays for its phone to find late, until it expires")

        mailbox.allows = false
        do {
            _ = try await actions.perform("iphone_timer", args: ["action": "list"])
            XCTFail("iPhones on the Apple ID aren't allowed")
        } catch {
            XCTAssertEqual(code(error), "unavailable")
        }
    }
}

/// The iPhone tools as the planner calls them: their schemas, what they check before asking, what they send, and the
/// shortcut that asks the person first.
final class PhoneOperationsTests: XCTestCase {
    private var phones: FakeLocalPhones!
    private var actions: PhoneActions!
    private var registry: OperationRegistry!
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    /// Thursday 3 December 2026, 14:00 in Chennai.
    private let now = Date(timeIntervalSince1970: 1_796_286_600)

    override func setUp() async throws {
        phones = FakeLocalPhones(["phone-1"])
        phones.answer = { _ in ["ok": true, "data": ["done": true]] }
        actions = PhoneActions(timeout: 2)
        phones.actions = actions
        await actions.attach(local: phones)
        registry = OperationRegistry()
        let now = self.now
        PhoneOperations.register(registry, actions: actions, now: { now }, timeZone: kolkata)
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

    private func refusal(_ name: String, _ args: [String: JSONValue]) async -> String? {
        do {
            _ = try await run(name, args)
            return nil
        } catch {
            return code(error)
        }
    }

    /// The args the phone was sent last.
    private var lastArgs: JSONValue? { phones.messages.last?.message["args"] }

    func testSchemasAreTheContracts() throws {
        func schema(_ name: String) throws -> JSONValue { try XCTUnwrap(registry.operation(named: name)?.spec.inputSchema, name) }
        XCTAssertEqual(registry.names, ["iphone_timer", "iphone_alarm", "iphone_location", "iphone_open"])
        XCTAssertEqual(try schema("iphone_timer")["properties"]?["action"]?["enum"], ["set", "list", "cancel"])
        XCTAssertEqual(try schema("iphone_timer")["required"], ["action"])
        XCTAssertEqual(Set(try schema("iphone_timer")["properties"]?.objectValue?.keys.map { $0 } ?? []), ["action", "seconds", "label", "id"])
        XCTAssertEqual(Set(try schema("iphone_alarm")["properties"]?.objectValue?.keys.map { $0 } ?? []), ["action", "at", "repeats", "label", "id"])
        XCTAssertEqual(try schema("iphone_alarm")["properties"]?["repeats"]?["items"]?["maximum"], 7)
        XCTAssertEqual(try schema("iphone_location")["properties"], [:])
        XCTAssertEqual(try schema("iphone_open")["required"], ["url"])
        XCTAssertEqual(registry.operation(named: "iphone_location")?.spec.readOnly, true)
        XCTAssertEqual(registry.operation(named: "iphone_open")?.spec.openWorld, true)
    }

    func testTimersAreCheckedThenSentAsTheContractSays() async throws {
        let result = try await run("iphone_timer", ["action": "set", "seconds": 600, "label": " Pasta ", "id": "ignored"])
        XCTAssertEqual(result, ["done": true], "the phone's data")
        XCTAssertEqual(phones.messages.last?.device, "phone-1")
        XCTAssertEqual(phones.messages.last?.message["type"], "action")
        XCTAssertEqual(phones.messages.last?.message["name"], "iphone_timer")
        XCTAssertEqual(lastArgs, ["action": "set", "seconds": 600, "label": "Pasta"])
        _ = try await run("iphone_timer", ["action": "cancel", "id": "t-1"])
        XCTAssertEqual(lastArgs, ["action": "cancel", "id": "t-1"])
        _ = try await run("iphone_timer", ["action": "list"])
        XCTAssertEqual(lastArgs, ["action": "list"])

        let sent = phones.messages.count
        let noSeconds = await refusal("iphone_timer", ["action": "set"])
        XCTAssertEqual(noSeconds, "invalid_arguments")
        let tooLong = await refusal("iphone_timer", ["action": "set", "seconds": 90_000])
        XCTAssertEqual(tooLong, "invalid_arguments")
        let noID = await refusal("iphone_timer", ["action": "cancel"])
        XCTAssertEqual(noID, "invalid_arguments")
        let what = await refusal("iphone_timer", ["action": "pause"])
        XCTAssertEqual(what, "invalid_arguments")
        XCTAssertEqual(phones.messages.count, sent, "nothing the Mac refused reached the phone")
    }

    func testAlarmsGoAsLocalTimeWithWeekdays() async throws {
        _ = try await run("iphone_alarm", ["action": "set", "at": "07:00", "label": "Gym"])
        XCTAssertEqual(lastArgs, ["action": "set", "at": "2026-12-04T07:00:00", "label": "Gym"], "07:00 is the next one: tomorrow")
        _ = try await run("iphone_alarm", ["action": "set", "at": "18:30"])
        XCTAssertEqual(lastArgs?["at"], "2026-12-03T18:30:00", "later today")
        _ = try await run("iphone_alarm", ["action": "set", "at": "2026-12-05T06:15", "repeats": [6, 2, 2, 4]])
        XCTAssertEqual(lastArgs, ["action": "set", "at": "2026-12-05T06:15:00", "repeats": [2, 4, 6]])
        _ = try await run("iphone_alarm", ["action": "set", "at": "2026-12-04T01:30:00Z"])
        XCTAssertEqual(lastArgs?["at"], "2026-12-04T07:00:00", "an offset is read as the local wall clock")
        _ = try await run("iphone_alarm", ["action": "set", "at": "2026-12-01T06:00", "repeats": [2, 3, 4, 5, 6]])
        XCTAssertEqual(lastArgs?["at"], "2026-12-01T06:00:00", "a repeating alarm only needs its time of day")

        let passed = await refusal("iphone_alarm", ["action": "set", "at": "2026-12-03T09:00"])
        XCTAssertEqual(passed, "invalid_arguments")
        let garbled = await refusal("iphone_alarm", ["action": "set", "at": "seven"])
        XCTAssertEqual(garbled, "invalid_arguments")
        let dayOnly = await refusal("iphone_alarm", ["action": "set", "at": "2026-12-05"])
        XCTAssertEqual(dayOnly, "invalid_arguments", "an alarm needs a time")
        let badDay = await refusal("iphone_alarm", ["action": "set", "at": "07:00", "repeats": [0, 8]])
        XCTAssertEqual(badDay, "invalid_arguments")
        let noTime = await refusal("iphone_alarm", ["action": "set"])
        XCTAssertEqual(noTime, "invalid_arguments")
    }

    func testThePhonesErrorsReachThePlannerWithTheirCodes() async throws {
        phones.answer = { _ in
            ["ok": false, "error": ["code": "permission_denied", "message": "Allow Hench to read your location: Settings › Hench › Location."]]
        }
        do {
            _ = try await run("iphone_location", [:])
            XCTFail("the phone said no")
        } catch {
            XCTAssertEqual(code(error), "permission_denied")
            XCTAssertEqual(HostError.from(error).message, "Allow Hench to read your location: Settings › Hench › Location.")
        }
        XCTAssertEqual(lastArgs, [:])
        phones.answer = { _ in ["ok": false, "error": ["code": "unsupported", "message": "Timers need iOS 26."]] }
        let unsupported = await refusal("iphone_timer", ["action": "list"])
        XCTAssertEqual(unsupported, "unsupported")
        phones.answer = { _ in ["ok": false, "error": ["code": "exploded"]] }
        let unknown = await refusal("iphone_timer", ["action": "list"])
        XCTAssertEqual(unknown, "failed", "an unknown code reads failed")
    }

    func testOpeningALinkGoesStraightThroughButAShortcutAsksFirst() async throws {
        let approvals = ApprovalCenter()
        _ = try await run("iphone_open", ["url": "https://maps.apple.com/?daddr=12.99,80.17&dirflg=d"], context(approvals))
        XCTAssertEqual(lastArgs, ["url": "https://maps.apple.com/?daddr=12.99,80.17&dirflg=d"])
        let pendingAfterLink = await approvals.pending()
        XCTAssertTrue(pendingAfterLink.isEmpty, "a link needs no approval")

        let sent = phones.messages.count
        let denied = Task { try await self.run("iphone_open", ["url": "shortcuts://run-shortcut?name=Morning%20Routine"], self.context(approvals)) }
        let request = try await pending(approvals)
        XCTAssertEqual(request.op, "iphone_open")
        XCTAssertEqual(request.risks, [], "it names no risk; it may do anything")
        XCTAssertEqual(request.subject?.action, "Runs the shortcut “Morning Routine” on your iPhone")
        XCTAssertEqual(ApprovalText.title(risks: [], app: request.subject?.appName, op: request.op), "Run a shortcut on your iPhone?")
        try await approvals.deny(id: request.id)
        do {
            _ = try await denied.value
            XCTFail("ran a shortcut nobody approved")
        } catch {
            XCTAssertEqual(code(error), "policy_denied")
        }
        XCTAssertEqual(phones.messages.count, sent, "nothing reached the phone")

        let approved = Task { try await self.run("iphone_open", ["url": "shortcuts://run-shortcut?name=Morning%20Routine"], self.context(approvals)) }
        let second = try await pending(approvals)
        try await approvals.approve(id: second.id, actionHash: second.actionHash)
        _ = try await approved.value
        XCTAssertEqual(lastArgs, ["url": "shortcuts://run-shortcut?name=Morning%20Routine"])

        let refusedWithoutAsking = await refusal("iphone_open", ["url": "shortcuts://run-shortcut?name=Morning"])
        XCTAssertEqual(refusedWithoutAsking, "needs_approval", "no one to ask: not run")
        let bare = await refusal("iphone_open", ["url": "example.com"])
        XCTAssertEqual(bare, "invalid_arguments")
        let script = await refusal("iphone_open", ["url": "javascript:alert(1)"])
        XCTAssertEqual(script, "invalid_arguments")
    }

    private func pending(_ approvals: ApprovalCenter) async throws -> ApprovalRequest {
        for _ in 0..<400 {
            if let request = await approvals.pending().first { return request }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw XCTSkip("nothing asked for approval")
    }
}

/// The real link: a paired phone on the local network gets the `action` push and answers with `action.result`.
final class PhoneActionsLinkTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var link: LinkCoordinator!
    private var phone: PinnedClient!
    private var registry: OperationRegistry!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-phone-actions-\(UUID().uuidString)")
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               version: "test", harness: ScriptedHarness(), home: HenchHome(root: root.appendingPathComponent("home")),
                               phone: PhoneActions(timeout: 1))
        await link.start()
        for _ in 0..<200 where link.server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let port = try XCTUnwrap(link.server.port, "the link could not listen")
        phone = PinnedClient(port: port, fingerprint: link.server.identity.fingerprint)
        try await phone.send(["type": "pair", "id": "pair", "protocol": 1, "code": link.pairing.newCode().code,
                              "device": ["id": "phone-1", "name": "Test iPhone"]])
        let paired = try await phone.result()
        XCTAssertEqual(paired["ok"] as? Bool, true, "\(paired)")
        registry = OperationRegistry()
        PhoneOperations.register(registry, actions: link.phone)
    }

    override func tearDown() async throws {
        phone?.close()
        await link?.stop()
        try? FileManager.default.removeItem(at: root)
    }

    private func run(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        let operation = try XCTUnwrap(registry.operation(named: name))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: nil, approvalTimeout: 5)
        return try await operation.handler(Arguments(args), context).structured
    }

    /// The next `action` push to the phone.
    private func nextAction() async throws -> [String: Any] {
        while true {
            let message = try await phone.receive()
            if message["type"] as? String == "action" { return message }
        }
    }

    func testThePhoneGetsTheActionAndItsAnswerIsTheResult() async throws {
        let call = Task { try await self.run("iphone_timer", ["action": "set", "seconds": 600, "label": "Pasta"]) }
        let action = try await nextAction()
        XCTAssertEqual(action["name"] as? String, "iphone_timer")
        let args = try XCTUnwrap(action["args"] as? [String: Any])
        XCTAssertEqual(args["action"] as? String, "set")
        XCTAssertEqual(args["seconds"] as? Int, 600)
        XCTAssertEqual(args["label"] as? String, "Pasta")
        let id = try XCTUnwrap(action["id"] as? String)
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(id, id.lowercased())
        try await phone.send(["type": "action.result", "id": id, "ok": true, "data": ["id": "t-1", "ends_at": 1_764_750_000_000]])
        let acknowledged = try await phone.result()
        XCTAssertEqual(acknowledged["id"] as? String, id)
        XCTAssertEqual(acknowledged["ok"] as? Bool, true)
        let result = try await call.value
        XCTAssertEqual(result, ["id": "t-1", "ends_at": 1_764_750_000_000])
    }

    func testPermissionDeniedOnThePhoneReachesThePlanner() async throws {
        let call = Task { try await self.run("iphone_location", [:]) }
        let action = try await nextAction()
        XCTAssertEqual(action["name"] as? String, "iphone_location")
        try await phone.send(["type": "action.result", "id": action["id"] as? String ?? "", "ok": false,
                              "error": ["code": "permission_denied", "message": "Allow Location for Hench on your iPhone."]])
        do {
            _ = try await call.value
            XCTFail("the phone said no")
        } catch {
            XCTAssertEqual(code(error), "permission_denied")
            XCTAssertEqual(HostError.from(error).message, "Allow Location for Hench on your iPhone.")
        }
    }

    func testAPhoneThatDoesNotAnswerTimesOutAndItsLateAnswerIsRefused() async throws {
        let started = Date()
        let call = Task { try await self.run("iphone_timer", ["action": "list"]) }
        let action = try await nextAction()
        do {
            _ = try await call.value
            XCTFail("no answer")
        } catch {
            XCTAssertEqual(code(error), "timeout")
            XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9)
        }
        try await phone.send(["type": "action.result", "id": action["id"] as? String ?? "", "ok": true, "data": [:]])
        let late = try await phone.result()
        XCTAssertEqual(late["ok"] as? Bool, false)
        XCTAssertEqual((late["error"] as? [String: Any])?["code"] as? String, "not_found")
    }

    func testWithThePhoneGoneTheToolIsUnavailable() async throws {
        phone.close()
        for _ in 0..<300 where !link.server.connectedDeviceIDs.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        do {
            _ = try await run("iphone_timer", ["action": "list"])
            XCTFail("asked a phone that left")
        } catch {
            XCTAssertEqual(code(error), "unavailable")
        }
    }
}

/// Through iCloud: an `Action` record for a phone seen there lately, answered by an `action.result` command.
final class PhoneActionsCloudTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var link: LinkCoordinator!
    private var store: MemoryCloudStore!
    private var defaults: UserDefaults!
    private var suite: String!
    private var sync: CloudSync!
    private var registry: OperationRegistry!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-phone-cloud-\(UUID().uuidString)")
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               version: "test", harness: ScriptedHarness(), home: HenchHome(root: root.appendingPathComponent("home")),
                               phone: PhoneActions(timeout: 1))
        await link.start()
        store = MemoryCloudStore()
        suite = "hench-phone-cloud-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        sync = CloudSync(coordinator: link, store: store, directory: root.appendingPathComponent("cloud"), defaults: defaults,
                         timing: .init(window: 0.3, fetchEvery: 3600, renewEvery: 3600, actionLifetime: 1.5))
        await sync.start()
        registry = OperationRegistry()
        PhoneOperations.register(registry, actions: link.phone)
    }

    override func tearDown() async throws {
        await sync?.stop()
        await link?.stop()
        defaults?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private var mac: String { link.server.macID }

    private func eventually(_ what: String, within seconds: Double = 5, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
        throw XCTSkip("gave up")
    }

    private func command(_ body: JSONValue, device: String = "phone-9") -> CloudRecord {
        CloudRecord(type: "Command", name: "command.\(mac).\(UUID().uuidString.lowercased())",
                    plain: ["mac": .string(mac), "device": .string(device), "at": .date(Date())], encrypted: ["json": body.jsonString()])
    }

    private func reply(_ command: CloudRecord) async -> JSONValue? {
        let name = "reply.\(mac).\(command.name.dropFirst("command.\(mac).".count))"
        return await store.records[name].flatMap { try? JSONValue.parse($0.encrypted["json"] ?? "") }
    }

    /// The phone asks something through iCloud, so the Mac has seen it there.
    private func phoneIsSeen() async throws {
        let ping = command(["type": "ping", "id": "p1"])
        await store.phoneSaves([ping])
        try await eventually("the ping's reply") { await reply(ping) != nil }
    }

    private func run(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        let operation = try XCTUnwrap(registry.operation(named: name))
        let context = OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                                       policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: nil, approvalTimeout: 5)
        return try await operation.handler(Arguments(args), context).structured
    }

    private func action() async throws -> CloudRecord {
        try await eventually("an Action record") { await !store.records(ofType: "Action").isEmpty }
        let records = await store.records(ofType: "Action")
        return try XCTUnwrap(records.first)
    }

    func testAnActionIsARecordForThePhoneAndItsAnswerACommand() async throws {
        try await phoneIsSeen()
        let call = Task { try await self.run("iphone_location", [:]) }
        let record = try await action()
        let json = try JSONValue.parse(record.encrypted["json"] ?? "")
        let id = try XCTUnwrap(json["id"]?.stringValue)
        XCTAssertEqual(record.name, "action.\(mac).\(id)")
        XCTAssertEqual(record.plain["mac"]?.string, mac)
        XCTAssertEqual(record.plain["device"]?.string, "phone-9")
        XCTAssertNotNil(record.plain["at"]?.date)
        XCTAssertEqual(json["type"], "action")
        XCTAssertEqual(json["name"], "iphone_location")
        XCTAssertEqual(json["args"], [:])
        XCTAssertEqual(Set(record.encrypted.keys), ["json"], "the push is encrypted; only routing is plain")

        let answer = command(["type": "action.result", "id": .string(id), "ok": true,
                              "data": ["latitude": 13.04, "longitude": 80.23, "accuracy_m": 35, "at": 1_796_286_600_000, "place": "T. Nagar"]])
        await store.phoneSaves([answer])
        let result = try await call.value
        XCTAssertEqual(result["place"], "T. Nagar")
        XCTAssertEqual(result["accuracy_m"], 35)
        try await eventually("the answered action deleted") { await store.records[record.name] == nil }
        try await eventually("the answer's reply") { await reply(answer) != nil }
        let replied = await reply(answer)
        XCTAssertEqual(replied?["ok"], true)
    }

    func testPermissionDeniedThroughICloud() async throws {
        try await phoneIsSeen()
        let call = Task { try await self.run("iphone_alarm", ["action": "list"]) }
        let record = try await action()
        let id = try XCTUnwrap(try JSONValue.parse(record.encrypted["json"] ?? "")["id"])
        await store.phoneSaves([command(["type": "action.result", "id": id, "ok": false,
                                         "error": ["code": "permission_denied", "message": "Open Hench on your iPhone to allow alarms."]])])
        do {
            _ = try await call.value
            XCTFail("the phone said no")
        } catch {
            XCTAssertEqual(code(error), "permission_denied")
            XCTAssertEqual(HostError.from(error).message, "Open Hench on your iPhone to allow alarms.")
        }
    }

    func testAnUnansweredActionTimesOutAndIsDeletedAfterItsLifetime() async throws {
        try await phoneIsSeen()
        do {
            _ = try await run("iphone_timer", ["action": "list"])
            XCTFail("no answer")
        } catch {
            XCTAssertEqual(code(error), "timeout")
        }
        let left = await store.records(ofType: "Action")
        XCTAssertEqual(left.count, 1, "left for the phone to find late")
        try await eventually("the action expired", within: 3) { await store.records(ofType: "Action").isEmpty }
    }

    func testWithIPhonesNotAllowedOrNotSeenTheToolIsUnavailable() async throws {
        do {
            _ = try await run("iphone_timer", ["action": "list"])
            XCTFail("no phone has been seen")
        } catch {
            XCTAssertEqual(code(error), "unavailable")
        }
        try await phoneIsSeen()
        await sync.setAllowsPhones(false)
        do {
            _ = try await run("iphone_timer", ["action": "list"])
            XCTFail("iPhones on the Apple ID aren't allowed")
        } catch {
            XCTAssertEqual(code(error), "unavailable")
        }
        let actions = await store.records(ofType: "Action")
        XCTAssertTrue(actions.isEmpty)
    }
}

/// How the iPhone tools, places and the weather read as steps, and that they are not work on the Mac.
final class PhoneStepTests: XCTestCase {
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    private let now = Date(timeIntervalSince1970: 1_796_286_600)

    private func title(_ tool: String, _ input: JSONValue) -> String {
        StepDescriber.describeAway(tool, input, now: now, timeZone: kolkata).title
    }

    func testStepsSayWhatHappened() {
        XCTAssertEqual(title("iphone_timer", ["action": "set", "seconds": 600, "label": "Pasta"]), "Timer set for 10 minutes")
        XCTAssertEqual(title("iphone_timer", ["action": "set", "seconds": 5400]), "Timer set for 1 hour 30 minutes")
        XCTAssertEqual(title("iphone_timer", ["action": "set", "seconds": 90]), "Timer set for 1 minute 30 seconds")
        XCTAssertEqual(title("iphone_timer", ["action": "cancel", "id": "t-1"]), "Timer cancelled")
        XCTAssertEqual(title("iphone_alarm", ["action": "set", "at": "07:00"]), "Alarm set for tomorrow 7:00")
        XCTAssertEqual(title("iphone_alarm", ["action": "set", "at": "2026-12-04T06:30", "repeats": [2, 3, 4, 5, 6]]), "Alarm set for 6:30 on weekdays")
        XCTAssertEqual(title("iphone_alarm", ["action": "set", "at": "07:00", "repeats": [2, 5]]), "Alarm set for 7:00 on Mon, Thu")
        XCTAssertEqual(title("iphone_alarm", ["action": "list"]), "Checking your alarms")
        XCTAssertEqual(title("iphone_location", [:]), "Checking where you are")
        XCTAssertEqual(title("iphone_open", ["url": "https://maps.apple.com/?saddr=1,2&daddr=3,4&dirflg=d"]), "Opening directions in Maps")
        XCTAssertEqual(title("iphone_open", ["url": "shortcuts://run-shortcut?name=Morning"]), "Running “Morning” on your iPhone")
        XCTAssertEqual(title("iphone_open", ["url": "https://www.example.com/menu"]), "Opening example.com on your iPhone")
        XCTAssertEqual(title("weather", ["place": "Chennai"]), "Checking the weather in Chennai")
        XCTAssertEqual(title("weather", ["latitude": 13, "longitude": 80]), "Checking the weather where you are")
        XCTAssertEqual(title("maps_search", ["query": "coffee", "latitude": 13, "longitude": 80]), "Finding coffee near you")
        XCTAssertEqual(title("maps_search", ["query": "coffee", "near": "Indiranagar"]), "Finding coffee near Indiranagar")
        XCTAssertEqual(title("maps_directions", ["to": "the airport", "from_latitude": 13, "from_longitude": 80]), "Directions to the airport")
        XCTAssertEqual(StepDescriber.describeAway("maps_directions", ["to": "home", "mode": "transit"], now: now, timeZone: kolkata).detail, "by transit")
        let step = StepDescriber().describe(tool: "mcp__hench__iphone_timer", input: ["action": "set", "seconds": 60])
        XCTAssertEqual(step.title, "Timer set for 1 minute")
        XCTAssertNil(step.app, "not an app on the Mac")
    }

    func testTheyAreNotWorkOnTheMac() {
        var thread = LinkThread.main()
        var message = LinkEvent.user("Set a timer for 10 minutes and tell me the weather")
        message.taskID = "t1"
        _ = thread.upsert(message)
        for (index, tool) in ["iphone_timer", "weather", "maps_search", "maps_directions", "iphone_location", "iphone_open", "reminders_create",
                              "follow_up"].enumerated() {
            var step = LinkEvent(id: "t1-step-\(index)", kind: "step", taskID: "t1")
            step.tool = tool
            step.title = tool
            step.status = "done"
            _ = thread.upsert(step)
        }
        XCTAssertTrue(thread.tasks.isEmpty, "nothing here is work on the Mac")
        var look = LinkEvent(id: "t1-step-9", kind: "step", taskID: "t1")
        look.tool = "observe"
        look.title = "Looking at Mail"
        look.status = "done"
        _ = thread.upsert(look)
        XCTAssertEqual(thread.tasks.first?.stepCount, 1)
    }

    func testThePlannerHasTheToolsAndKnowsWhenToUseThem() {
        for tool in PhoneOperations.names + ["maps_search", "maps_directions", "weather"] {
            XCTAssertTrue(PlannerConfiguration.allowedTools.contains(tool), tool)
        }
        let instructions = HenchInstructions.make(userName: "Sam", macName: "Studio", home: HenchHome(root: URL(fileURLWithPath: "/tmp/hench-home")))
        for phrase in ["iphone_timer", "iphone_alarm", "reminders_create", "iphone_location", "iphone_open", "maps_directions", "attribution"] {
            XCTAssertTrue(instructions.contains(phrase), phrase)
        }
    }
}
