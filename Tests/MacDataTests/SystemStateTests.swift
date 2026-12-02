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

    /// Holds whether the user is at the Mac or it is locked with its displays asleep.
    func testSnapshotIsConsistentAndEncodesWithSnakeCaseKeys() throws {
        let snapshot = SystemState.snapshot()
        XCTAssertGreaterThanOrEqual(snapshot.idleSeconds, 0)
        XCTAssertLessThanOrEqual(snapshot.displays.filter(\.main).count, 1)
        if snapshot.displays.first?.main == false { XCTAssertFalse(snapshot.displays.contains(where: \.main), "main comes first") }
        for display in snapshot.displays where !display.asleep {
            XCTAssertGreaterThan(display.pixelWidth, 0)
            XCTAssertGreaterThanOrEqual(display.scale, 1)
        }
        let awake = snapshot.displays.filter { !$0.asleep }
        if !awake.isEmpty { XCTAssertEqual(snapshot.displays.filter(\.main).count, 1, "an awake screen has a main display") }
        XCTAssertTrue(["ac", "battery", "ups", "unknown"].contains(snapshot.power.source))
        for battery in snapshot.power.batteries {
            if let percent = battery.percent { XCTAssertTrue((0...100).contains(percent)) }
        }
        if snapshot.focus.authorization != "authorized" { XCTAssertNil(snapshot.focus.focused) }

        let json = try XCTUnwrap(String(data: JSONEncoder().encode(snapshot), encoding: .utf8))
        for key in ["idle_seconds", "screen_locked", "on_console", "low_power_mode", "thermal_state"] {
            XCTAssertTrue(json.contains("\"\(key)\""), "missing \(key)")
        }
        let display = DisplayInfo(id: 1, bounds: Rect(x: 0, y: 0, width: 1512, height: 982), main: true, builtIn: true, asleep: false,
                                  mirrored: false, pixelWidth: 3024, pixelHeight: 1964, scale: 2, refreshHz: nil)
        let displayJSON = try XCTUnwrap(String(data: JSONEncoder().encode(display), encoding: .utf8))
        for key in ["built_in", "pixel_width", "pixel_height"] { XCTAssertTrue(displayJSON.contains("\"\(key)\""), "missing \(key)") }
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
        if snapshot.displays.isEmpty { print("[live] no displays online") }
        XCTAssertGreaterThanOrEqual(snapshot.idleSeconds, 0)
    }
}
