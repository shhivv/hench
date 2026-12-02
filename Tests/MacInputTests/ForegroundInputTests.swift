import CoreGraphics
import HostKit
import XCTest
@testable import MacInput

/// Records what foreground input would do to the desktop, instead of doing it.
final class FakeForegroundDesktop: ForegroundDesktop {
    var screenLocked = false
    var front: pid_t? = 7
    var keyWindows: [pid_t: UInt32] = [7: 70]
    var location = CGPoint(x: 900, y: 600)
    var activates = true
    var restores = true
    var log: [String] = []
    var events: [CGEvent] = []

    func isProtected(_ pid: pid_t) -> Bool { pid == 1 }
    func frontPID() -> pid_t? { front }
    func keyWindow(of pid: pid_t) -> UInt32? { keyWindows[pid] }
    func pointer() -> CGPoint { location }

    func activate(_ pid: pid_t, window: UInt32, timeoutMs: Double) -> Bool {
        log.append("activate \(pid) \(window)")
        if activates { front = pid; keyWindows[pid] = window }
        return activates
    }

    func restore(_ pid: pid_t, window: UInt32?, timeoutMs: Double) -> Bool {
        log.append("restore \(pid) \(window.map(String.init) ?? "-")")
        if restores { front = pid }
        return restores
    }

    func warpPointer(to point: CGPoint) {
        log.append("warp \(Int(point.x)),\(Int(point.y))")
        location = point
    }

    func post(_ event: CGEvent) {
        if event.type == .mouseMoved { location = event.location }
        events.append(event)
    }
}

final class ForegroundInputTests: XCTestCase {
    var desktop = FakeForegroundDesktop()
    var busy: String?
    let ledger = RecordingLedger()
    let target = InputTarget(pid: 42, windowID: 9)

    func makeInput() -> ForegroundInput {
        let probe = UserActivityHook { [unowned self] in self.busy }
        return ForegroundInput(userActivity: probe, options: .init(), ledger: ledger, desktop: desktop,
                               directory: FakeDirectory(windows: [window(9, 100, 100, 400, 300)], focused: [42: 9]), pause: { _ in })
    }

    func testRefusesWhileTheUserIsTypingAndTouchesNothing() {
        busy = "the user is typing"
        XCTAssertThrowsError(try makeInput().type(target, text: "hi")) { error in
            XCTAssertEqual((error as? HostError)?.code, .userBusy)
            XCTAssertEqual((error as? HostError)?.details?["reason"], "the user is typing")
        }
        XCTAssertEqual(desktop.log, [])
        XCTAssertTrue(desktop.events.isEmpty)
    }

    func testRefusesWhileTheScreenIsLocked() {
        desktop.screenLocked = true
        XCTAssertThrowsError(try makeInput().press(target, chord: KeyChord(key: "ENTER"))) { error in
            XCTAssertEqual((error as? HostError)?.code, .protectedTarget)
        }
        desktop.screenLocked = false
        desktop.front = 1
        XCTAssertThrowsError(try makeInput().press(target, chord: KeyChord(key: "ENTER")))
        XCTAssertTrue(desktop.events.isEmpty)
    }

    func testClickActivatesPostsMarkedEventsThenRestoresFrontAndPointer() throws {
        let use = try makeInput().click(target, at: Point(x: 150, y: 120), button: .left, count: 2, modifiers: .shift)
        XCTAssertEqual(use, ChannelUse(.foregroundInput, "hid.click"))
        XCTAssertEqual(desktop.log, ["activate 42 9", "warp 900,600", "restore 7 70"])
        XCTAssertEqual(desktop.front, 7)
        XCTAssertEqual(desktop.location, CGPoint(x: 900, y: 600))
        // No off-screen primer at the hardware level: the real pointer would go to the screen's corner.
        XCTAssertEqual(desktop.events.map(\.type), [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp])
        XCTAssertEqual(desktop.events.map { $0.getIntegerValueField(.mouseEventClickState) }, [0, 1, 1, 2, 2])
        XCTAssertTrue(desktop.events.allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == InputMarker.userData })
        XCTAssertTrue(desktop.events.allSatisfy { $0.location == CGPoint(x: 150, y: 120) })
        XCTAssertEqual(desktop.events.last?.flags, .maskShift)
    }

    func testChordsPressAndReleaseTheirModifiers() throws {
        _ = try makeInput().press(target, chord: KeyChord(parsing: "MOD+SHIFT+Z"))
        let codes = desktop.events.map { $0.getIntegerValueField(.keyboardEventKeycode) }
        XCTAssertEqual(codes, [55, 56, 6, 6, 56, 55])
        XCTAssertEqual(desktop.events.map(\.type), [.flagsChanged, .flagsChanged, .keyDown, .keyUp, .flagsChanged, .flagsChanged])
        XCTAssertEqual(desktop.events.map(\.flags), [.maskCommand, [.maskCommand, .maskShift], [.maskCommand, .maskShift],
                                                     [.maskCommand, .maskShift], .maskCommand, []])
    }

    func testTypingPostsOneMarkedKeyPairPerCharacter() throws {
        XCTAssertEqual(try makeInput().type(target, text: "hé").mechanism, "hid.type")
        XCTAssertEqual(desktop.events.count, 4)
        XCTAssertTrue(desktop.events.allSatisfy { $0.flags == [] && $0.getIntegerValueField(.eventSourceUserData) == InputMarker.userData })
    }

    func testAlreadyInFrontNeedsNoActivationButThePointerStillComesBack() throws {
        desktop.front = 42
        desktop.keyWindows[42] = 9
        _ = try makeInput().scroll(target, at: Point(x: 200, y: 200), dx: 0, dy: -40)
        XCTAssertEqual(desktop.log, ["warp 900,600"])
        XCTAssertEqual(desktop.events.map(\.type), [.mouseMoved, .scrollWheel])
    }

    func testATargetThatWillNotComeForwardIsRefusedAndTheUserKeepsTheFront() {
        desktop.activates = false
        XCTAssertThrowsError(try makeInput().press(target, chord: KeyChord(key: "ENTER"))) { error in
            XCTAssertEqual((error as? HostError)?.code, .timeout)
        }
        XCTAssertTrue(desktop.events.isEmpty)
        XCTAssertEqual(desktop.front, 7)
    }

    func testAFailedRestoreIsRecordedForCleanup() throws {
        desktop.restores = false
        _ = try makeInput().press(target, chord: KeyChord(key: "ENTER"))
        XCTAssertEqual(ledger.entries.map(\.kind), [.focusChanged])
        XCTAssertEqual(ledger.entries.first?.undo, .restoreFocus(pid: 7, windowID: 70))
    }

    func testPointsOutsideTheWindowAreRefusedBeforeActivating() {
        XCTAssertThrowsError(try makeInput().click(target, at: Point(x: 5, y: 5), button: .left, count: 1, modifiers: []))
        XCTAssertEqual(desktop.log, [])
    }
}
