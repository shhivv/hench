import Foundation
import HostKit
import XCTest
@testable import MacData

final class SystemStateTests: XCTestCase {
    func testPowerAssertionIsHeldUntilReleasedOrDropped() throws {
        let name = "thirdhand-test-\(UUID().uuidString.prefix(8))"
        var assertion: PowerAssertion? = try PowerAssertion(reason: name)
        XCTAssertTrue(PowerAssertion.heldNames().contains(name), "listed while held")
        assertion?.release()
        assertion?.release()
        XCTAssertFalse(assertion?.isHeld ?? true)
        XCTAssertFalse(PowerAssertion.heldNames().contains(name), "gone after release")

        let dropped = name + "-deinit"
        assertion = try PowerAssertion(reason: dropped, preventDisplaySleep: true)
        XCTAssertTrue(PowerAssertion.heldNames().contains(dropped))
        assertion = nil
        XCTAssertFalse(PowerAssertion.heldNames().contains(dropped), "released when the object goes away")
    }

    func testSnapshotIsConsistentAndEncodesWithSnakeCaseKeys() throws {
        let snapshot = SystemState.snapshot()
        XCTAssertGreaterThanOrEqual(snapshot.idleSeconds, 0)
        XCTAssertFalse(snapshot.displays.isEmpty, "a logged-in session has at least one display")
        XCTAssertEqual(snapshot.displays.filter(\.main).count, 1)
        for display in snapshot.displays {
            XCTAssertGreaterThan(display.pixelWidth, 0)
            XCTAssertGreaterThanOrEqual(display.scale, 1)
        }
        XCTAssertTrue(["ac", "battery", "ups", "unknown"].contains(snapshot.power.source))
        for battery in snapshot.power.batteries {
            if let percent = battery.percent { XCTAssertTrue((0...100).contains(percent)) }
        }
        if snapshot.focus.authorization != "authorized" { XCTAssertNil(snapshot.focus.focused) }

        let json = try XCTUnwrap(String(data: JSONEncoder().encode(snapshot), encoding: .utf8))
        for key in ["idle_seconds", "screen_locked", "on_console", "low_power_mode", "thermal_state", "pixel_width"] {
            XCTAssertTrue(json.contains("\"\(key)\""), "missing \(key)")
        }
    }
}

/// Reports what this Mac says, for the record. Reads only: nothing is requested or changed.
final class LiveSystemReportTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(liveTestsEnabled, "set THIRDHAND_LIVE=1 to run live tests")
    }

    func testReportAuthorizationAndSystemState() throws {
        print("[live] authorization: calendars \(CalendarStore.authorization.rawValue), reminders \(RemindersStore.authorization.rawValue), contacts \(ContactsStore.authorization.rawValue)")
        let snapshot = SystemState.snapshot()
        let session = snapshot.session
        print("[live] idle \(String(format: "%.1f", snapshot.idleSeconds)) s; screen locked \(session.screenLocked); on console \(session.onConsole); login done \(session.loginDone)")
        for display in snapshot.displays {
            print("[live] display \(display.id): \(Int(display.bounds.width))x\(Int(display.bounds.height)) pt, \(display.pixelWidth)x\(display.pixelHeight) px, scale \(display.scale), main \(display.main), built-in \(display.builtIn), asleep \(display.asleep), mirrored \(display.mirrored), \(display.refreshHz.map { "\(Int($0)) Hz" } ?? "refresh unknown")")
        }
        let power = snapshot.power
        let batteries = power.batteries.map { "\($0.percent.map { "\($0)%" } ?? "?") charging \($0.charging.map(String.init) ?? "?")" }
        print("[live] power \(power.source); batteries \(batteries.isEmpty ? "none" : batteries.joined(separator: ", ")); low power \(power.lowPowerMode); thermal \(power.thermalState)")
        print("[live] focus \(snapshot.focus.focused.map(String.init) ?? "unreadable") (authorization \(snapshot.focus.authorization))")
        XCTAssertFalse(snapshot.displays.isEmpty)
    }
}
