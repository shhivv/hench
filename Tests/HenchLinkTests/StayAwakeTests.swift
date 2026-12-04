import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// Power the test plugs in and unplugs, and the assertions taken, without touching the computer's.
final class TestPower: @unchecked Sendable {
    final class Assertion: StayAwake.Hold, @unchecked Sendable {
        private let lock = NSLock()
        private var released = false
        var isReleased: Bool { lock.withLock { released } }
        func release() { lock.withLock { released = true } }
    }

    private let lock = NSLock()
    private var pluggedIn: Bool
    private var watchers: [AsyncStream<Void>.Continuation] = []
    private var taken: [Assertion] = []

    init(pluggedIn: Bool) { self.pluggedIn = pluggedIn }

    var power: StayAwake.Power {
        StayAwake.Power(pluggedIn: { [self] in lock.withLock { pluggedIn } }, changes: { [self] in
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            lock.withLock { watchers.append(continuation) }
            return stream
        })
    }

    func take(_ reason: String) -> StayAwake.Hold? {
        let assertion = Assertion()
        lock.withLock { taken.append(assertion) }
        return assertion
    }

    func set(pluggedIn: Bool) {
        let watchers = lock.withLock { () -> [AsyncStream<Void>.Continuation] in
            self.pluggedIn = pluggedIn
            return self.watchers
        }
        watchers.forEach { $0.yield() }
    }

    /// Assertions taken so far, and how many are still held.
    var takenCount: Int { lock.withLock { taken.count } }
    var heldCount: Int { lock.withLock { taken.filter { !$0.isReleased }.count } }
}

/// The computer stays awake for Hench: plugged in, always (unless the setting is off); on battery, only while Hench works.
final class StayAwakeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "hench-stay-awake-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func make(_ power: TestPower) -> StayAwake {
        StayAwake(power: power.power, defaults: defaults, take: { power.take($0) })
    }

    func testPluggedInItHoldsTheAssertionAndLetsGoOnBattery() async throws {
        let power = TestPower(pluggedIn: true)
        let awake = make(power)
        XCTAssertTrue(awake.whilePluggedIn, "on unless turned off")
        awake.start()
        XCTAssertTrue(awake.isHeld)
        XCTAssertEqual(power.heldCount, 1)

        power.set(pluggedIn: false)
        try await eventually("the assertion to go on battery") { !awake.isHeld }
        XCTAssertEqual(power.heldCount, 0)

        power.set(pluggedIn: true)
        try await eventually("the assertion again when plugged in") { awake.isHeld }
        XCTAssertEqual(power.heldCount, 1)
        XCTAssertEqual(power.takenCount, 2)

        awake.stop()
        XCTAssertFalse(awake.isHeld)
        XCTAssertEqual(power.heldCount, 0, "stopping lets the computer sleep")
    }

    func testOnBatteryItHoldsTheAssertionOnlyWhileHenchWorks() {
        let power = TestPower(pluggedIn: false)
        let awake = make(power)
        awake.start()
        XCTAssertFalse(awake.isHeld)
        awake.setWorking(true)
        XCTAssertTrue(awake.isHeld)
        awake.setWorking(true)
        XCTAssertEqual(power.takenCount, 1, "one assertion, however often it's told")
        awake.setWorking(false)
        XCTAssertFalse(awake.isHeld)
        XCTAssertEqual(power.heldCount, 0)
        awake.stop()
    }

    func testWithTheSettingOffItHoldsOnlyWhileHenchWorks() {
        let power = TestPower(pluggedIn: true)
        let awake = make(power)
        awake.start()
        XCTAssertTrue(awake.isHeld)
        awake.setWhilePluggedIn(false)
        XCTAssertFalse(awake.isHeld)
        XCTAssertEqual(defaults.object(forKey: StayAwake.whilePluggedInKey) as? Bool, false, "kept")
        XCTAssertFalse(make(power).whilePluggedIn, "and read back")
        awake.setWorking(true)
        XCTAssertTrue(awake.isHeld)
        awake.setWorking(false)
        XCTAssertFalse(awake.isHeld)
        awake.setWhilePluggedIn(true)
        XCTAssertTrue(awake.isHeld)
        awake.stop()
        XCTAssertEqual(power.heldCount, 0)
    }

    func testOnBatteryHenchStaysAwakeForATaskAndNotAfter() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hench-awake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let power = TestPower(pluggedIn: false)
        let awake = make(power)
        awake.start()
        let host = ActionHost(options: .init(supportDirectory: root.appendingPathComponent("support"), loadSettings: false,
                                             startKillSwitch: false, persistTasks: false), screen: TestScreen(locked: false))
        let harness = ScriptedHarness()
        harness.then(.init(updates: [.textEnded(id: "t", text: "Done.")], waits: true))
        let link = LinkCoordinator(host: host, identity: try LinkTestSupport.ephemeralIdentity(), directory: root.appendingPathComponent("link"),
                                   version: "test", harness: harness, home: HenchHome(root: root.appendingPathComponent("home")),
                                   stayAwake: awake)
        await link.start()
        let phone = PairedDevice(id: "icloud:phone-1", name: "iPhone", model: "", os: "", appVersion: "", tokenHash: "", pairedAt: 0, lastSeenAt: 0)
        XCTAssertFalse(awake.isHeld)
        _ = try await link.handleCloud("message.send", ["type": "message.send", "text": "hi"], device: phone)
        try await eventually("the task to start") { harness.current != nil }
        XCTAssertTrue(awake.isHeld, "awake while it works, on battery")
        harness.current?.release()
        try await eventually("the assertion to go once it's done") { !awake.isHeld }
        XCTAssertEqual(power.heldCount, 0)
        await link.stop()
        awake.stop()
    }
}
