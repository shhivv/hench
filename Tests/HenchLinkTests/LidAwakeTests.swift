import Foundation
import XCTest
@testable import HenchLink

final class LidAwakeTests: XCTestCase {
    private let plugged = LidAwake.Conditions(pluggedIn: true, batteryPercent: 64, critical: false)

    func testItKeepsAwakeOnlyWhenOnAllowedAndSafe() {
        XCTAssertEqual(LidAwake.decide(enabled: false, setup: .ready, plugged), .off)
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .off, plugged), .needsApproval, "turned on, helper not allowed yet")
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .needsApproval, plugged), .needsApproval)
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .ready, plugged), .on)
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .ready, .init(pluggedIn: false, batteryPercent: 21, critical: false)), .on)
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .ready, .init(pluggedIn: false, batteryPercent: 20, critical: false)),
                       .paused("The battery is at 20%"))
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .ready, .init(pluggedIn: false, batteryPercent: nil, critical: false)),
                       .paused("Can't read the battery"))
        XCTAssertEqual(LidAwake.decide(enabled: true, setup: .ready, .init(pluggedIn: true, batteryPercent: 90, critical: true)),
                       .paused("Your Mac is too hot"), "even plugged in")
    }

    func testItHoldsChecksInAndLetsGo() async {
        let keeper = FakeKeeper()
        let defaults = UserDefaults(suiteName: "LidAwakeTests-\(UUID().uuidString)")!
        let power = Box(LidAwake.Conditions(pluggedIn: true, batteryPercent: 80, critical: false))
        let lid = LidAwake(keeper: keeper, defaults: defaults, conditions: { power.value })

        await lid.update()
        XCTAssertEqual(keeper.calls, [], "off: nothing asked of the helper")

        defaults.set(true, forKey: LidAwake.enabledKey)
        await lid.update()
        await lid.update()
        XCTAssertEqual(keeper.calls, ["hold", "checkIn"])
        XCTAssertEqual(lid.state, .on)

        keeper.lost = true  // the helper restarted and let go
        await lid.update()
        XCTAssertEqual(keeper.calls.suffix(2), ["checkIn", "hold"], "holds again")

        power.value = .init(pluggedIn: false, batteryPercent: 15, critical: false)
        await lid.update()
        XCTAssertEqual(keeper.calls.last, "release")
        XCTAssertEqual(lid.state, .paused("The battery is at 15%"))

        await lid.update()
        XCTAssertEqual(keeper.calls.last, "release", "let go once")
        XCTAssertEqual(keeper.calls.filter { $0 == "release" }.count, 1)
    }

    func testAHelperThatCantHoldIsSaid() async {
        let keeper = FakeKeeper()
        keeper.refusal = "pmset didn't turn sleep off"
        let defaults = UserDefaults(suiteName: "LidAwakeTests-\(UUID().uuidString)")!
        defaults.set(true, forKey: LidAwake.enabledKey)
        let lid = LidAwake(keeper: keeper, defaults: defaults, conditions: { .init(pluggedIn: true, batteryPercent: 80, critical: false) })
        await lid.update()
        XCTAssertEqual(lid.state, .failed("pmset didn't turn sleep off"))
    }
}

private final class FakeKeeper: LidKeeper, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var calls: [String] { lock.withLock { _calls } }
    var lost = false
    var refusal: String?
    var setup: LidSetup { .ready }

    func hold() async -> String? {
        lock.withLock { _calls.append("hold"); lost = false }
        return refusal
    }

    func checkIn() async -> Bool {
        lock.withLock { _calls.append("checkIn") }
        return !lost
    }

    func release() async { lock.withLock { _calls.append("release") } }
}

private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
