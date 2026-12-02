import CoreFoundation
import HostKit
import XCTest
@testable import MacAX

/// arc-cua's value coercion: the caller's value made into the control's current type.
final class ValueCoercionTests: XCTestCase {
    func testBooleansAcceptArcsWords() throws {
        XCTAssertEqual(try ValueCoercion.coerce("yes", toMatch: kCFBooleanFalse) as? Bool, true)
        XCTAssertEqual(try ValueCoercion.coerce("Disabled", toMatch: kCFBooleanTrue) as? Bool, false)
        XCTAssertEqual(try ValueCoercion.coerce(0, toMatch: kCFBooleanTrue) as? Bool, false)
        XCTAssertThrowsError(try ValueCoercion.coerce("maybe", toMatch: kCFBooleanTrue))
    }

    func testIntegersAndNumbersFollowTheControl() throws {
        let checkbox = 0 as CFNumber
        XCTAssertEqual(try ValueCoercion.coerce("1", toMatch: checkbox) as? Int, 1)
        XCTAssertEqual(try ValueCoercion.coerce(true, toMatch: checkbox) as? Int, 1)
        XCTAssertEqual(try ValueCoercion.coerce("on", toMatch: checkbox) as? Int, 1, "a checkbox's integer takes a boolean word")
        XCTAssertEqual(try ValueCoercion.coerce(3.7, toMatch: checkbox) as? Int, 3, "truncated, as Python's int()")
        let slider = 0.5 as CFNumber
        XCTAssertEqual(try ValueCoercion.coerce("0.25", toMatch: slider) as? Double, 0.25)
        XCTAssertThrowsError(try ValueCoercion.coerce("loud", toMatch: slider))
    }

    func testTextTakesAnyValueAsPythonPrintsIt() throws {
        XCTAssertEqual(try ValueCoercion.coerce(42, toMatch: "" as CFString) as? String, "42")
        XCTAssertEqual(try ValueCoercion.coerce(true, toMatch: "" as CFString) as? String, "True")
        XCTAssertEqual(try ValueCoercion.coerce("hi", toMatch: "" as CFString) as? String, "hi")
    }

    func testDatesTakeATimeOfDayOrAnISODate() throws {
        let utc = TimeZone(identifier: "UTC")!
        let current = Date(timeIntervalSince1970: 1_700_000_000)  // 2023-11-14 22:13:20 UTC
        let evening = try ValueCoercion.date("3:30 pm", current: current, timeZone: utc)
        XCTAssertEqual(evening.timeIntervalSince1970, 1_699_975_800, "same day, 15:30")
        let morning = try ValueCoercion.date("9", current: current, timeZone: utc)
        XCTAssertEqual(morning.timeIntervalSince1970, 1_699_952_400)
        let day = try ValueCoercion.date("2024-01-15", current: current, timeZone: utc)
        XCTAssertEqual(day.timeIntervalSince1970, 1_705_276_800)
        let zoned = try ValueCoercion.date("2024-01-15T10:00:00+02:00", current: current, timeZone: utc)
        XCTAssertEqual(zoned.timeIntervalSince1970, 1_705_305_600)
        XCTAssertThrowsError(try ValueCoercion.date("next tuesday", current: current))
        XCTAssertThrowsError(try ValueCoercion.date(5, current: current))
    }

    func testTimeLiteralsAsArcReadsThem() {
        XCTAssertEqual(ValueCoercion.timeOfDay("12 am").map { [$0.0, $0.1] }, [0, 0])
        XCTAssertEqual(ValueCoercion.timeOfDay("12:05 p.m.").map { [$0.0, $0.1] }, [12, 5])
        XCTAssertEqual(ValueCoercion.timeOfDay("23:59").map { [$0.0, $0.1] }, [23, 59])
        XCTAssertNil(ValueCoercion.timeOfDay("13 pm"))
        XCTAssertNil(ValueCoercion.timeOfDay("24:00"))
        XCTAssertNil(ValueCoercion.timeOfDay("9:75"))
    }
}
