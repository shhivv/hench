import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// A planner that plays a script: each turn yields its updates and ends, as told. A turn can wait until released.
final class ScriptedHarness: PlannerHarness, @unchecked Sendable {
    struct Turn {
        var updates: [PlannerUpdate]
        var failure: String? = nil
        var waits = false
    }

    /// What a turn was started with.
    struct Start {
        var request: String
        var session: String
        var resume: Bool
        var tools: [String]?
        var photos: [URL] = []
    }

    private let lock = NSLock()
    private var turns: [Turn] = []
    private var runs: [ScriptedRun] = []
    private var starts: [Start] = []

    func then(_ turn: Turn) { lock.withLock { turns.append(turn) } }

    /// The turn now running, once it has started.
    var current: ScriptedRun? { lock.withLock { runs.last } }

    /// Every turn started, in order.
    var started: [Start] { lock.withLock { starts } }

    func check() async -> LinkPlannerStatus {
        LinkPlannerStatus(available: true, signedIn: true, model: "test")
    }

    func start(_ request: String, instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        try start(request, photos: [], instructions: instructions, session: session, resume: resume, tools: tools)
    }

    func start(_ request: String, photos: [URL], instructions: String, session: String, resume: Bool, tools: [String]?) throws -> PlannerRun {
        lock.withLock {
            let turn = turns.isEmpty ? Turn(updates: [.textEnded(id: "t1", text: "Done.")]) : turns.removeFirst()
            let run = ScriptedRun(turn)
            runs.append(run)
            starts.append(Start(request: request, session: session, resume: resume, tools: tools, photos: photos))
            return run
        }
    }
}

final class ScriptedRun: PlannerRun, @unchecked Sendable {
    let updates: AsyncStream<PlannerUpdate>
    private let continuation: AsyncStream<PlannerUpdate>.Continuation
    private let failure: String?
    private let lock = NSLock()
    private var stopped = false

    init(_ turn: ScriptedHarness.Turn) {
        (updates, continuation) = AsyncStream.makeStream(of: PlannerUpdate.self)
        failure = turn.failure
        continuation.yield(.started(henchConnected: true))
        turn.updates.forEach { continuation.yield($0) }
        if !turn.waits { continuation.finish() }
    }

    /// Ends a turn that waits.
    func release() { continuation.finish() }

    /// More updates for a turn that waits, as if the planner went on.
    func send(_ updates: [PlannerUpdate]) { updates.forEach { continuation.yield($0) } }

    var wasStopped: Bool { lock.withLock { stopped } }

    func stop() {
        lock.withLock { stopped = true }
        continuation.finish()
    }

    func ended() async -> String? { failure }
}

/// Hench Cloud on the Mac against iCloud in memory: what it mirrors, how it answers commands, the alerts it writes, and
/// the setting that turns it off.
final class CloudSyncTests: XCTestCase {
    private var root: URL!
    private var host: ActionHost!
    private var harness: ScriptedHarness!
    private var link: LinkCoordinator!
    private var store: MemoryCloudStore!
    private var defaults: UserDefaults!
    private var suite: String!
    private var sync: CloudSync!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-cloud-\(UUID().uuidString)")
        host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false, startKillSwitch: false,
                                         persistTasks: false))
        harness = ScriptedHarness()
        link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                               version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")))
        await link.start()
        for _ in 0..<200 where link.server.port == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(link.server.port, "the link could not listen")
        store = MemoryCloudStore()
        suite = "hench-cloud-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        sync = makeSync()
        await sync.start()
    }

    override func tearDown() async throws {
        await sync?.stop()
        await link?.stop()
        defaults?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSync() -> CloudSync {
        CloudSync(coordinator: link, store: store, directory: root.appendingPathComponent("cloud"), defaults: defaults,
                  timing: .init(window: 0.3, fetchEvery: 3600, renewEvery: 3600))
    }

    private var mac: String { link.server.macID }

    // MARK: Helpers

    /// Waits until `condition` holds, failing after `seconds`.
    private func eventually(_ what: String, within seconds: Double = 5, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
        throw XCTSkip("gave up")
    }

    private func command(_ body: JSONValue, at: Date = Date(), device: String = "phone-1") -> CloudRecord {
        CloudRecord(type: "Command", name: "command.\(mac).\(UUID().uuidString.lowercased())",
                    plain: ["mac": .string(mac), "device": .string(device), "at": .date(at)], encrypted: ["json": body.jsonString()])
    }

    private func replyName(_ command: CloudRecord) -> String {
        "reply.\(mac).\(command.name.dropFirst("command.\(mac).".count))"
    }

    private func reply(_ command: CloudRecord) async -> JSONValue? {
        await store.records[replyName(command)].flatMap { try? JSONValue.parse($0.encrypted["json"] ?? "") }
    }

    /// Sends a command as the phone and waits for its reply.
    private func ask(_ body: JSONValue) async throws -> JSONValue {
        let sent = command(body)
        await store.phoneSaves([sent])
        try await eventually("a reply to \(body)") { await reply(sent) != nil }
        return await reply(sent) ?? .null
    }

    private func json(_ record: CloudRecord?, _ field: String = "json") -> JSONValue {
        record.flatMap { try? JSONValue.parse($0.encrypted[field] ?? "") } ?? .null
    }

    private func events() async -> [JSONValue] {
        await store.records(ofType: "Event").map { json($0) }
    }

    private func taskEnded(_ status: String = "done") async -> Bool {
        await events().contains { $0["kind"]?.stringValue == "task" && $0["status"]?.stringValue == status }
    }

    // MARK: Tests

    func testTheEntitlementCheckKeepsCloudKitAwayFromAProcessWithoutIt() {
        XCTAssertNotNil(CloudEntitlement.missing, "a test process has no iCloud entitlement, so CloudKit must never be touched")
    }

    func testEventsAreMirroredCoalescedAndTheMacRecordSaysHowToReachIt() async throws {
        let words = (1...10).map { PlannerUpdate.textDelta(id: "t1", text: "word\($0) ") }
        harness.then(.init(updates: words + [.textEnded(id: "t1", text: "All ten words.")]))
        let answer = try await ask(["type": "message.send", "id": "m1", "text": "hello"])
        let taskID = try XCTUnwrap(answer["data"]?["task_id"]?.stringValue, "\(answer)")
        try await eventually("the task's end in iCloud") { await taskEnded() }

        let textName = "event.\(mac).main.\(taskID)-text-t1"
        let text = await store.records[textName]
        XCTAssertEqual(json(text)["text"]?.stringValue, "All ten words.")
        XCTAssertEqual(json(text)["streaming"]?.boolValue, false)
        XCTAssertEqual(text?.plain["thread"]?.string, "main")
        XCTAssertEqual(text?.plain["mac"]?.string, mac)
        XCTAssertEqual(text?.plain["seq"]?.int, json(text)["seq"]?.intValue.map(Int64.init), "seq is plain, for ordering")
        let saves = await store.saveCount(textName)
        XCTAssertLessThan(saves, 5, "eleven changes to the streaming text coalesce into a few saves")

        let thread = await store.records["thread.\(mac).main"]
        XCTAssertEqual(json(thread)["kind"]?.stringValue, "main")
        XCTAssertEqual(json(thread)["status"]?.stringValue, "idle", "the summary follows the task's end")
        XCTAssertEqual(json(thread)["preview"]?.stringValue, "All ten words.")
        XCTAssertNil(json(thread)["events"], "a thread record is its summary, as threads.list gives it")

        let info = json(await store.records["mac.\(mac)"], "info")
        XCTAssertEqual(info["id"]?.stringValue, mac)
        XCTAssertEqual(info["version"]?.stringValue, "test")
        XCTAssertEqual(info["allowsPhones"]?.boolValue, true)
        XCTAssertEqual(info["lan"]?["port"]?.intValue, link.server.port.map(Int.init))
        XCTAssertEqual(info["lan"]?["fingerprint"]?.stringValue, link.server.identity.fingerprint)
        XCTAssertNotNil(info["lan"]?["hosts"]?.arrayValue)
        XCTAssertEqual(info["status"]?["mac"]?["id"]?.stringValue, mac, "status is the status push's object")
        let seen = await store.records["mac.\(mac)"]?.plain["seenAt"]?.date
        XCTAssertNotNil(seen)
    }

    func testCommandsAreHandledOnceEachInOrderWithReplies() async throws {
        let start = Date()
        let status = command(["type": "status", "id": "a"], at: start.addingTimeInterval(2))
        let list = command(["type": "threads.list", "id": "b"], at: start.addingTimeInterval(1))
        let unknown = command(["type": "nope", "id": "c"], at: start.addingTimeInterval(3))
        let pair = command(["type": "pair", "id": "d", "code": "x"], at: start.addingTimeInterval(4))
        await store.phoneSaves([status, list, unknown, pair])
        try await eventually("all four replies") {
            for sent in [status, list, unknown, pair] where await reply(sent) == nil { return false }
            return true
        }

        let log = await store.log
        let order = [list, status, unknown, pair].map { sent in
            log.firstIndex { if case .save(let record) = $0 { return record.name == replyName(sent) }; return false } ?? -1
        }
        XCTAssertEqual(order, order.sorted(), "handled in `at` order, not as fetched")

        let listed = await reply(list)
        XCTAssertEqual(listed?["type"]?.stringValue, "result")
        XCTAssertEqual(listed?["id"]?.stringValue, "b", "the reply carries the request's id")
        XCTAssertEqual(listed?["ok"]?.boolValue, true)
        XCTAssertEqual(listed?["data"]?["threads"]?[0]?["id"]?.stringValue, "main")
        let statusReply = await reply(status), unknownReply = await reply(unknown), pairReply = await reply(pair)
        XCTAssertEqual(statusReply?["data"]?["mac"]?["id"]?.stringValue, mac)
        XCTAssertEqual(unknownReply?["error"]?["code"]?.stringValue, "invalid_request")
        XCTAssertEqual(pairReply?["error"]?["code"]?.stringValue, "invalid_request", "pairing never comes through iCloud")
        let replyRecord = await store.records[replyName(list)]
        XCTAssertEqual(replyRecord?.plain["device"]?.string, "phone-1")
        XCTAssertEqual(replyRecord?.plain["mac"]?.string, mac)
        for sent in [status, list, unknown, pair] {
            let left = await store.records[sent.name]
            XCTAssertNil(left, "a handled command is deleted")
        }

        // Fetched again (its deletion had not reached iCloud yet): deleted again, never answered twice.
        await store.phoneSaves([status])
        try await eventually("the copy deleted") { await store.records[status.name] == nil }
        let answers = await store.saveCount(replyName(status))
        XCTAssertEqual(answers, 1)

        // And not after a restart either: what was handled is kept.
        await sync.stop()
        sync = makeSync()
        await sync.start()
        await store.phoneSaves([list])
        try await eventually("the copy deleted after a restart") { await store.records[list.name] == nil }
        let again = await store.saveCount(replyName(list))
        XCTAssertEqual(again, 1)
    }

    func testAMessageSentThroughACommandIsAnsweredWithEventsAndAnAlert() async throws {
        harness.then(.init(updates: [.textEnded(id: "t1", text: "Hey there!")]))
        let answer = try await ask(["type": "message.send", "id": "m1", "text": "hello"])
        XCTAssertEqual(answer["ok"]?.boolValue, true, "\(answer)")
        XCTAssertEqual(answer["data"]?["thread_id"]?.stringValue, "main")
        let eventID = try XCTUnwrap(answer["data"]?["event_id"]?.stringValue)
        let taskID = try XCTUnwrap(answer["data"]?["task_id"]?.stringValue)
        try await eventually("the task's end in iCloud") { await taskEnded() }

        let user = json(await store.records["event.\(mac).main.\(eventID)"])
        XCTAssertEqual(user["kind"]?.stringValue, "user")
        XCTAssertEqual(user["text"]?.stringValue, "hello")
        XCTAssertEqual(user["task_id"]?.stringValue, taskID)

        try await eventually("an alert") { await !store.records(ofType: "Alert").isEmpty }
        let alerts = await store.records(ofType: "Alert")
        XCTAssertEqual(alerts.count, 1, "one alert: Hench's reply as the task ended")
        let alert = try XCTUnwrap(alerts.first)
        XCTAssertEqual(alert.encrypted["title"], "Hench")
        XCTAssertEqual(alert.encrypted["body"], "Hey there!")
        XCTAssertEqual(alert.plain["thread"]?.string, "main")
        XCTAssertEqual(alert.plain["event"]?.string, "\(taskID)-text-t1", "it leads to the message")
        XCTAssertEqual(alert.plain["mac"]?.string, mac)
        XCTAssertNil(alert.plain["title"], "content is never plain")
    }

    func testAnApprovalAProactiveMessageAndAFailureAlert() async throws {
        let posted = try await link.post("Your flight leaves at 9.")
        try await eventually("the proactive message's alert") {
            await store.records(ofType: "Alert").contains { $0.plain["event"]?.string == posted.id }
        }
        let said = await store.records(ofType: "Alert").first { $0.plain["event"]?.string == posted.id }
        XCTAssertEqual(said?.encrypted["body"], "Your flight leaves at 9.")
        let message = await store.records["event.\(mac).main.\(posted.id)"]
        XCTAssertNotNil(message, "and the message itself")

        harness.then(.init(updates: [.textEnded(id: "t1", text: "Sending it now.")], waits: true))
        _ = try await ask(["type": "message.send", "id": "m1", "text": "Send the draft to Sam"])
        _ = await host.approvals.request(taskID: nil, actionHash: "hash-1", summary: "Actions that send need approval: act in Mail",
                                         op: "act", target: "com.apple.mail", risks: [.send],
                                         subject: ApprovalSubject(appName: "Mail", control: "Send"))
        try await eventually("the approval's alert") {
            await store.records(ofType: "Alert").contains { $0.encrypted["title"] == "Send in Mail?" }
        }
        let asked = await store.records(ofType: "Alert").first { $0.encrypted["title"] == "Send in Mail?" }
        XCTAssertEqual(asked?.encrypted["body"], "Clicks “Send”")
        XCTAssertTrue(asked?.plain["event"]?.string?.contains("-approval-") == true)
        harness.current?.release()
        try await eventually("the task's end") { await taskEnded() }

        harness.then(.init(updates: [], failure: "Claude Code stopped unexpectedly."))
        _ = try await ask(["type": "message.send", "id": "m2", "text": "Try again"])
        try await eventually("the failure's alert") {
            await store.records(ofType: "Alert").contains { $0.encrypted["body"]?.contains("stopped unexpectedly") == true }
        }
    }

    func testDeviceLinkGivesTheLocalNetworkCredentialWithoutACode() async throws {
        let info: JSONValue = ["id": "phone-1", "name": "Shiv's iPhone", "model": "iPhone17,1", "os": "iOS 27.2", "app": "1.0.0"]
        await store.phoneSaves([CloudRecord(type: "Device", name: "device.phone-1", plain: ["seenAt": .date(Date())],
                                            encrypted: ["info": info.jsonString()])])
        let phones = await sync.phones()
        XCTAssertEqual(phones.map(\.name), ["Shiv's iPhone"])

        let answer = try await ask(["type": "device.link", "id": "l1"])
        let data = try XCTUnwrap(answer["data"], "\(answer)")
        XCTAssertEqual(data["device_id"]?.stringValue, "phone-1", "the phone's own device id, as on the local network")
        XCTAssertEqual(data["fingerprint"]?.stringValue, link.server.identity.fingerprint)
        XCTAssertEqual(data["port"]?.intValue, link.server.port.map(Int.init))
        XCTAssertNotNil(data["hosts"]?.arrayValue)
        let token = try XCTUnwrap(data["token"]?.stringValue)
        let paired = try link.pairing.authenticate(deviceID: "phone-1", token: token, address: "test")
        XCTAssertEqual(paired.name, "Shiv's iPhone", "named by its Device record")

        let forgot = try await ask(["type": "device.unpair", "id": "u1"])
        XCTAssertEqual(forgot["ok"]?.boolValue, true)
        XCTAssertFalse(link.pairing.isPaired("phone-1"), "unpairing through iCloud forgets the local-network credential")
    }

    func testAWatchThroughICloudLasts45SecondsUnlessRenewedOrEnded() async throws {
        let watching = await link.cloudWatching()
        XCTAssertFalse(watching)
        _ = try await ask(["type": "live.watch", "id": "w1"])
        let now = await link.cloudWatching()
        let soon = await link.cloudWatching(at: Date().addingTimeInterval(40))
        let later = await link.cloudWatching(at: Date().addingTimeInterval(46))
        XCTAssertTrue(now)
        XCTAssertTrue(soon)
        XCTAssertFalse(later, "a watch expires unless the phone renews it")
        _ = try await ask(["type": "live.unwatch", "id": "w2"])
        let after = await link.cloudWatching()
        XCTAssertFalse(after)
    }

    func testTheLivePictureIsAFrameRecordDeletedWhenTheTaskEnds() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        await sync.apply(.frame(LinkFrame(taskID: "task-1", app: "Mail", window: "New Message", width: 900, height: 640, seq: 3,
                                          at: 1_764_671_234_000, jpeg: jpeg)))
        let name = "frame.\(mac).task-1"
        try await eventually("the frame") { await store.records[name] != nil }
        let saved = await store.records[name]
        let frame = try XCTUnwrap(saved)
        let meta = json(frame, "meta")
        XCTAssertEqual(meta["type"]?.stringValue, "frame")
        XCTAssertEqual(meta["task_id"]?.stringValue, "task-1")
        XCTAssertEqual(meta["app"]?.stringValue, "Mail")
        XCTAssertEqual(meta["width"]?.intValue, 900)
        XCTAssertNil(meta["data"], "the JPEG is the asset, not in the JSON")
        XCTAssertEqual(frame.plain["seq"]?.int, 3)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(frame.assets["image"])), jpeg)

        var ended = LinkEvent(id: "task-1-task", kind: "task", taskID: "task-1")
        ended.status = "stopped"
        let summary = LinkThread.main().summary
        await sync.apply(.event(threadID: "main", event: ended, thread: summary))
        try await eventually("the frame deleted") { await store.records[name] == nil }
    }

    func testWithIPhonesNotAllowedCommandsAreIgnoredAndNothingIsWritten() async throws {
        try await eventually("the Mac record") { await store.records["mac.\(mac)"] != nil }
        await sync.setAllowsPhones(false)
        XCTAssertEqual(defaults.object(forKey: CloudSync.allowsPhonesKey) as? Bool, false)
        let info = json(await store.records["mac.\(mac)"], "info")
        XCTAssertEqual(info["allowsPhones"]?.boolValue, false, "the Mac record says so")
        let written = await store.log.count

        let posted = try await link.post("Something to tell you.")
        let ignored = command(["type": "message.send", "id": "m1", "text": "hello"])
        await store.phoneSaves([ignored])
        try await Task.sleep(nanoseconds: 800_000_000)
        let after = await store.log.count
        XCTAssertEqual(after, written, "nothing is written")
        let answered = await reply(ignored)
        XCTAssertNil(answered, "the command is not answered")
        let threads = await link.allThreads()
        XCTAssertFalse(threads.flatMap(\.events).contains { $0.kind == "user" }, "nor handled")

        await sync.setAllowsPhones(true)
        try await eventually("the ignored command deleted") { await store.records[ignored.name] == nil }
        let late = await reply(ignored)
        XCTAssertNil(late, "a command left while iPhones were not allowed is never answered")
        try await eventually("what changed meanwhile, written") { await store.records["event.\(mac).main.\(posted.id)"] != nil }
        let on = json(await store.records["mac.\(mac)"], "info")
        XCTAssertEqual(on["allowsPhones"]?.boolValue, true)
        let alerts = await store.records(ofType: "Alert")
        XCTAssertTrue(alerts.isEmpty, "no alert for what was said while iPhones were not allowed")
    }

    func testOldRepliesAndAlertsAreDeleted() async throws {
        let sent = command(["type": "status", "id": "s"])
        await store.phoneSaves([sent])
        try await eventually("the reply") { await reply(sent) != nil }
        await sync.postAlert(body: "Hello from the Mac")
        let alerts = await store.records(ofType: "Alert")
        let alert = try XCTUnwrap(alerts.first)

        await sync.cleanUp(now: Date().addingTimeInterval(30 * 60))
        let young = await reply(sent)
        XCTAssertNotNil(young, "a reply younger than an hour stays")
        await sync.cleanUp(now: Date().addingTimeInterval(61 * 60))
        let old = await reply(sent)
        XCTAssertNil(old, "a reply older than an hour goes")
        let kept = await store.records[alert.name]
        XCTAssertNotNil(kept, "an alert stays a day")
        await sync.cleanUp(now: Date().addingTimeInterval(25 * 60 * 60))
        let gone = await store.records[alert.name]
        XCTAssertNil(gone)
    }

    func testADeletedThreadLeavesICloud() async throws {
        harness.then(.init(updates: [.textEnded(id: "t1", text: "Lisbon it is.")]))
        let sent = try await ask(["type": "message.send", "id": "m1", "text": "plan a trip"])
        let taskID = try XCTUnwrap(sent["data"]?["task_id"]?.stringValue)
        try await eventually("the task's end") { await taskEnded() }
        let branched = try await ask(["type": "thread.branch", "id": "b1", "thread_id": "main", "event_id": .string("\(taskID)-text-t1")])
        let side = try XCTUnwrap(branched["data"]?["thread"]?["id"]?.stringValue, "\(branched)")
        try await eventually("the side thread in iCloud") {
            let thread = await store.records["thread.\(mac).\(side)"], start = await store.records["event.\(mac).\(side).branch"]
            return thread != nil && start != nil
        }

        _ = try await ask(["type": "thread.delete", "id": "d1", "thread_id": .string(side)])
        try await eventually("the side thread gone") {
            let thread = await store.records["thread.\(mac).\(side)"], start = await store.records["event.\(mac).\(side).branch"]
            return thread == nil && start == nil
        }
        let main = await store.records["thread.\(mac).main"]
        XCTAssertNotNil(main)
    }

    func testARestartWritesOnlyWhatChangedAndAResetWritesEverything() async throws {
        _ = try await link.post("First.")
        try await eventually("the message mirrored") { await store.records(ofType: "Event").count == 1 }
        await sync.stop()
        let before = await store.log.count

        sync = makeSync()
        await sync.start()
        let saved = await store.log.dropFirst(before).compactMap { operation -> String? in
            if case .save(let record) = operation { return record.type }
            return nil
        }
        XCTAssertEqual(saved, ["Mac"], "a restart writes the Mac record, and nothing iCloud already has")

        // iCloud forgets everything (another account, or the zone deleted): it is all written again.
        await store.reset()
        try await eventually("everything written again") {
            let thread = await store.records["thread.\(mac).main"], events = await store.records(ofType: "Event")
            return thread != nil && events.count == 1
        }
    }
}
