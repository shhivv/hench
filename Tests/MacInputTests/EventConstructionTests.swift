import CoreGraphics
import HostKit
import XCTest
@testable import MacInput

final class EventConstructionTests: XCTestCase {
    func testMouseEventsCarryTheMarkerAndExplicitFlags() throws {
        let step = MouseStep(type: .leftMouseDown, point: CGPoint(x: 10, y: 20), phase: 3, clicks: 2, delayMs: 1, flags: .maskCommand)
        let event = try InputEvents.mouse(step, button: .left, source: InputEvents.source())
        XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), InputMarker.userData)
        XCTAssertEqual(event.flags, .maskCommand)
        XCTAssertEqual(event.location, CGPoint(x: 10, y: 20))
        XCTAssertEqual(event.type, .leftMouseDown)
    }

    func testEventsWithoutASourceAreMarkedToo() throws {
        let step = MouseStep(type: .mouseMoved, point: .zero, phase: 2, clicks: 0, delayMs: 0)
        XCTAssertEqual(try InputEvents.mouse(step, button: .left, source: nil).getIntegerValueField(.eventSourceUserData), InputMarker.userData)
        let scroll = try InputEvents.scroll(dx: -3.4, dy: 120.6, at: CGPoint(x: 5, y: 6))
        XCTAssertEqual(scroll.getIntegerValueField(.eventSourceUserData), InputMarker.userData)
        XCTAssertEqual(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 121)
        XCTAssertEqual(scroll.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -3)
        XCTAssertEqual(scroll.location, CGPoint(x: 5, y: 6))
    }

    func testKeyEventsCarryTextFlagsAndMarker() throws {
        let stroke = KeyStroke(code: 0, text: Array("é".utf16))
        let event = try InputEvents.key(stroke, down: true, source: InputEvents.source())
        XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), InputMarker.userData)
        XCTAssertEqual(event.flags, [])  // A source would otherwise add its own state bits.
        XCTAssertEqual(text(of: event), "é")

        let chord = try KeyChord(parsing: "MOD+SHIFT+S")
        let save = try InputEvents.key(KeyStroke(code: chord.cgKeyCode, flags: chord.eventFlags), down: false, source: nil)
        XCTAssertEqual(save.getIntegerValueField(.keyboardEventKeycode), 1)
        XCTAssertEqual(save.flags, [.maskCommand, .maskShift])
        XCTAssertEqual(save.type, .keyUp)
    }

    func testTextBecomesOneStrokePerCharacterInBurstsOfSixteen() {
        let bursts = KeyPlan.bursts(for: String(repeating: "ab", count: 17))
        XCTAssertEqual(bursts.map(\.count), [16, 16, 2])
        XCTAssertTrue(bursts.joined().allSatisfy { $0.code == 0 && $0.flags == [] })
        XCTAssertEqual(KeyPlan.bursts(for: ""), [])
    }

    func testCharactersStayWholeAndLineBreaksUseTheirKeys() {
        let strokes = KeyPlan.strokes(for: "e\u{301}👍🏽\r\n\tx")
        XCTAssertEqual(strokes.map(\.code), [0, 0, 36, 48, 0])
        XCTAssertEqual(strokes[0].text.map { String(utf16CodeUnits: $0, count: $0.count) }, "e\u{301}")
        XCTAssertEqual(strokes[1].text?.count, 4)
        XCTAssertEqual(strokes[2].text, [13])
        XCTAssertEqual(strokes[3].text, [9])
    }

    func testOverlongCharactersAreSplitOnScalarBoundaries() {
        // A base letter with 24 combining marks: 25 UTF-16 units in one character.
        let character = "a" + String(repeating: "\u{301}", count: 24)
        let strokes = KeyPlan.strokes(for: character)
        XCTAssertEqual(strokes.map { $0.text?.count ?? 0 }, [20, 5])
        XCTAssertEqual(String(utf16CodeUnits: strokes.flatMap { $0.text ?? [] }, count: 25), character)
    }

    private func text(of event: CGEvent) -> String {
        var buffer = [UniChar](repeating: 0, count: 32)
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
        return String(utf16CodeUnits: buffer, count: length)
    }
}

final class ModifierTests: XCTestCase {
    func testModifiersAreEventFlags() throws {
        XCTAssertEqual(KeyModifiers.command.eventFlags, .maskCommand)
        XCTAssertEqual(KeyModifiers.shift.eventFlags, .maskShift)
        XCTAssertEqual(KeyModifiers.option.eventFlags, .maskAlternate)
        XCTAssertEqual(KeyModifiers.control.eventFlags, .maskControl)
        XCTAssertEqual(try KeyChord.eventFlags(names: ["MOD", "ALT"]), [.maskCommand, .maskAlternate])
        XCTAssertThrowsError(try KeyChord.eventFlags(names: ["HYPER"]))
    }

    func testFlagsMapBackIgnoringOtherBits() {
        let flags: CGEventFlags = [.maskCommand, .maskShift, .maskNonCoalesced, .maskNumericPad]
        XCTAssertEqual(KeyModifiers(eventFlags: flags), [.command, .shift])
    }

    func testMenuModifierMaskImpliesCommand() throws {
        XCTAssertEqual(try KeyChord(parsing: "MOD+Z").modifiers.menuModifierMask, 0)
        XCTAssertEqual(try KeyChord(parsing: "MOD+SHIFT+Z").modifiers.menuModifierMask, 1)
        XCTAssertEqual(try KeyChord(parsing: "MOD+ALT+CTRL+Z").modifiers.menuModifierMask, 6)
    }

    func testModifierKeyCodesInPressOrder() {
        XCTAssertEqual(KeyModifiers([.control, .command, .shift]).keyCodes, [55, 56, 59])
    }

    func testChordKeyCodes() throws {
        XCTAssertEqual(try KeyChord(parsing: "ENTER").cgKeyCode, 36)
        XCTAssertEqual(try KeyChord(parsing: "MOD+V").cgKeyCode, 9)
        XCTAssertEqual(try KeyChord(parsing: "F5").cgKeyCode, 96)
    }
}

final class MousePlanTests: XCTestCase {
    let point = CGPoint(x: 100, y: 200)

    func testLeftClickPrimesOffScreenThenClicksWithModifiers() {
        let steps = MousePlan.click(at: point, button: .left, count: 1, flags: .maskShift)
        XCTAssertEqual(steps.map(\.type), [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        XCTAssertEqual(steps.map(\.point), [point, MousePlan.offscreen, MousePlan.offscreen, point, point])
        XCTAssertEqual(steps.map(\.phase), [2, 1, 2, 3, 3])
        // Only the target click carries the modifiers; the move and the primer are plain.
        XCTAssertEqual(steps.map(\.flags), [[], [], [], .maskShift, .maskShift])
        XCTAssertEqual(steps.map(\.delayMs), [15, 1, 100, 1, 30])
    }

    func testRightAndMiddleClicksHaveNoPrimer() {
        XCTAssertEqual(MousePlan.click(at: point, button: .right, count: 1, flags: []).map(\.type), [.mouseMoved, .rightMouseDown, .rightMouseUp])
        XCTAssertEqual(MousePlan.click(at: point, button: .middle, count: 1, flags: []).map(\.type), [.mouseMoved, .otherMouseDown, .otherMouseUp])
        XCTAssertEqual(MousePlan.number(.middle), 2)
    }

    func testMultipleClicksCountUpAndAreClamped() {
        let double = MousePlan.click(at: point, button: .left, count: 2, flags: []).suffix(4)
        XCTAssertEqual(double.map(\.clicks), [1, 1, 2, 2])
        XCTAssertEqual(double.map(\.delayMs), [1, 80, 1, 30])
        XCTAssertEqual(MousePlan.click(at: point, button: .right, count: 9, flags: []).count, 1 + 6)
        XCTAssertEqual(MousePlan.click(at: point, button: .right, count: 0, flags: []).count, 1 + 2)
    }

    func testDragMovesInSmallStepsThroughEveryPoint() {
        let path = [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 5)]
        let steps = MousePlan.drag(path, flags: [])
        XCTAssertEqual(steps.first?.type, .mouseMoved)
        XCTAssertEqual(steps[1].type, .leftMouseDown)
        XCTAssertEqual(steps.last?.type, .leftMouseUp)
        XCTAssertEqual(steps.last?.point, path.last)
        let drags = steps.filter { $0.type == .leftMouseDragged }
        XCTAssertEqual(drags.count, 3 + 1)
        XCTAssertTrue(drags.map(\.point).contains(CGPoint(x: 30, y: 0)))
        var previous = path[0]
        for step in drags {
            XCTAssertLessThanOrEqual(hypot(step.point.x - previous.x, step.point.y - previous.y), MousePlan.dragStep + 1e-9)
            previous = step.point
        }
    }
}

final class SkyLightRecordTests: XCTestCase {
    func testFocusRecordAddressesTheWindowAndFocusState() {
        let record = SkyLight.focusRecord(window: 0x0102_0304, focused: true)
        XCTAssertEqual(record.count, 0xF8)
        XCTAssertEqual(record[0x04], 0xF8)
        XCTAssertEqual(record[0x08], 0x0D)
        XCTAssertEqual(Array(record[0x3C..<0x40]), [4, 3, 2, 1])
        XCTAssertEqual(record[0x8A], 0x01)
        XCTAssertEqual(SkyLight.focusRecord(window: 1, focused: false)[0x8A], 0x02)
    }
}
