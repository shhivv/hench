import AppKit
import CoreGraphics
import HostKit
import MacSystem
import XCTest
@testable import MacInput

/// Records what background input would post, instead of posting it.
final class RecordingPoster: EventPoster {
    struct Post {
        let event: CGEvent
        let pid: pid_t
        let window: UInt32?
        let point: CGPoint?
        let authenticate: Bool
    }

    let mechanism = "test"
    var posts: [Post] = []
    var loans: [UInt32] = []
    var restored = 0
    var onPost: (() -> Void)?

    func setField(_ event: CGEvent, _ field: UInt32, _ value: Int64) throws {
        event.setIntegerValueField(CGEventField(rawValue: field)!, value: value)
    }

    func borrowFocus(pid: pid_t, window: UInt32) throws -> FocusLoan? {
        loans.append(window)
        return FocusLoan(userPSN: PSN(low: 1), userWindow: 70, targetPSN: PSN(low: 2), targetWindow: window)
    }

    func restore(_ loan: FocusLoan?) { if loan != nil { restored += 1 } }

    func post(_ event: CGEvent, to pid: pid_t, window: UInt32?, at point: CGPoint?, authenticate: Bool) throws {
        posts.append(Post(event: event, pid: pid, window: window, point: point, authenticate: authenticate))
        onPost?()
    }
}

final class BackgroundInputTests: XCTestCase {
    var poster = RecordingPoster()
    var desktop = FakeDesktop()
    var calls: [String] = []
    var selectAllWorks = false
    var menuWorks = false
    var barsWork = false

    func makeInput(_ options: BackgroundInput.Options = .init()) -> BackgroundInput {
        let directory = FakeDirectory(windows: [window(9, 100, 100, 400, 300)], focused: [42: 9])
        let shortcuts = ShortcutRunner(
            selectAll: { _ in self.calls.append("select_all"); return self.selectAllWorks },
            menuShortcut: { _, chord in self.calls.append("menu \(chord)"); return self.menuWorks },
            scrollByBars: { _, _, _, _ in self.calls.append("bars"); return self.barsWork },
            inertPoint: { _, bounds in Point(x: bounds.center.x, y: bounds.y + 5) }
        )
        return BackgroundInput(options: options, activation: ActivationGuard(environment: desktop.environment, watchIntervalMs: nil),
                               directory: directory, makePoster: { _ in self.poster }, pause: { _ in }, shortcuts: shortcuts)
    }

    let target = InputTarget(pid: 42, windowID: 9)

    func testClickPostsArcsStreamToTheWindowWithFocusLent() throws {
        let use = try makeInput().click(target, at: Point(x: 150, y: 120), button: .left, count: 1, modifiers: .command)
        XCTAssertEqual(use, ChannelUse(.processInput, "test.click"))
        XCTAssertEqual(poster.loans, [9])
        XCTAssertEqual(poster.restored, 1)
        XCTAssertEqual(poster.posts.count, 5)
        for post in poster.posts {
            XCTAssertEqual(post.pid, 42)
            XCTAssertEqual(post.window, 9)
            XCTAssertFalse(post.authenticate)
            XCTAssertEqual(post.event.getIntegerValueField(.eventSourceUserData), InputMarker.userData)
            XCTAssertEqual(post.event.getIntegerValueField(.eventTargetUnixProcessID), 42)
            XCTAssertEqual(post.event.getIntegerValueField(CGEventField(rawValue: EventField.subtype)!), 3)
        }
        let groups = Set(poster.posts.map { $0.event.getIntegerValueField(CGEventField(rawValue: EventField.group)!) })
        XCTAssertEqual(groups.count, 1)
        // The window location is in the window's coordinates; the events' own locations stay global.
        XCTAssertEqual(poster.posts.map(\.point), [CGPoint(x: 50, y: 20), CGPoint(x: -101, y: -101), CGPoint(x: -101, y: -101),
                                                   CGPoint(x: 50, y: 20), CGPoint(x: 50, y: 20)])
        XCTAssertEqual(poster.posts.map(\.event.location), [CGPoint(x: 150, y: 120), MousePlan.offscreen, MousePlan.offscreen,
                                                            CGPoint(x: 150, y: 120), CGPoint(x: 150, y: 120)])
        XCTAssertEqual(poster.posts.last?.event.flags, .maskCommand)
    }

    func testAPointOutsideTheWindowPostsNothing() {
        XCTAssertThrowsError(try makeInput().click(target, at: Point(x: 10, y: 10), button: .left, count: 1, modifiers: []))
        XCTAssertTrue(poster.posts.isEmpty)
        XCTAssertTrue(poster.loans.isEmpty)
    }

    func testTypingLendsFocusPerBurstAndAuthenticatesEveryKey() throws {
        let use = try makeInput().type(target, text: String(repeating: "x", count: 20))
        XCTAssertEqual(use.mechanism, "test.type")
        XCTAssertEqual(poster.loans, [9, 9])
        XCTAssertEqual(poster.restored, 2)
        XCTAssertEqual(poster.posts.count, 40)
        XCTAssertTrue(poster.posts.allSatisfy { $0.authenticate && $0.window == nil && $0.event.flags == [] })
        XCTAssertEqual(poster.posts.map { $0.event.type }.prefix(2), [.keyDown, .keyUp])
    }

    func testSelectAllGoesThroughAccessibilityFirst() throws {
        selectAllWorks = true
        let use = try makeInput().press(target, chord: try KeyChord(parsing: "MOD+A"))
        XCTAssertEqual(use, ChannelUse(.accessibility, "ax.select_all"))
        XCTAssertEqual(calls, ["select_all"])
        XCTAssertTrue(poster.posts.isEmpty)
    }

    func testCommandChordsRunTheirMenuItemThenFallBackToKeys() throws {
        menuWorks = true
        XCTAssertEqual(try makeInput().press(target, chord: try KeyChord(parsing: "MOD+SHIFT+S")).mechanism, "ax.menu_shortcut")
        XCTAssertEqual(calls, ["menu SHIFT+MOD+S"])

        menuWorks = false
        calls = []
        let use = try makeInput().press(target, chord: try KeyChord(parsing: "MOD+S"))
        XCTAssertEqual(use, ChannelUse(.processInput, "test.key"))
        XCTAssertEqual(calls, ["menu MOD+S"])
        XCTAssertEqual(poster.posts.map { $0.event.getIntegerValueField(.keyboardEventKeycode) }, [1, 1])
        XCTAssertTrue(poster.posts.allSatisfy { $0.event.flags == .maskCommand })
    }

    func testOtherChordsArePressedInTheWindow() throws {
        XCTAssertEqual(try makeInput().press(target, chord: try KeyChord(parsing: "CTRL+K")).mechanism, "test.key")
        XCTAssertEqual(try makeInput(.init(chordsThroughAccessibility: false)).press(target, chord: try KeyChord(parsing: "MOD+A")).mechanism, "test.key")
        XCTAssertEqual(calls, [])
        XCTAssertEqual(poster.loans, [9, 9])
    }

    func testScrollTriesTheScrollBarsThenPostsWithoutLendingFocus() throws {
        barsWork = true
        XCTAssertEqual(try makeInput().scroll(target, at: Point(x: 200, y: 200), dx: 0, dy: -300).mechanism, "ax.scroll_bars")
        barsWork = false
        let use = try makeInput().scroll(target, at: Point(x: 200, y: 200), dx: 0, dy: -300)
        XCTAssertEqual(use, ChannelUse(.processInput, "test.scroll"))
        XCTAssertEqual(poster.posts.count, 1)
        XCTAssertEqual(poster.posts[0].window, 9)
        XCTAssertEqual(poster.posts[0].point, CGPoint(x: 100, y: 100))
        XCTAssertEqual(poster.posts[0].event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -300)
        XCTAssertTrue(poster.loans.isEmpty)
    }

    func testADragNeedsTwoPoints() {
        XCTAssertThrowsError(try makeInput().drag(target, along: [Point(x: 150, y: 150)], modifiers: [])) { error in
            XCTAssertEqual((error as? HostError)?.code, .invalidArguments)
        }
    }

    func testDragIsAddressedToTheWindowUnderItsFirstPoint() throws {
        let use = try makeInput().drag(InputTarget(pid: 42), along: [Point(x: 150, y: 150), Point(x: 190, y: 150)], modifiers: [])
        XCTAssertEqual(use.mechanism, "test.drag")
        XCTAssertTrue(poster.posts.allSatisfy { $0.window == 9 })
        XCTAssertEqual(poster.posts.last?.event.type, .leftMouseUp)
    }

    func testMakeKeyClicksAnInertSpotAtTheTop() throws {
        XCTAssertEqual(try makeInput().makeKey(target)?.mechanism, "test.click")
        XCTAssertEqual(poster.posts.last?.event.location, CGPoint(x: 300, y: 105))
        XCTAssertEqual(poster.posts.last?.point, CGPoint(x: 200, y: 5))
    }

    func testTheGuardReportsATargetThatActivatesItself() throws {
        let input = makeInput()
        poster.onPost = { self.desktop.front = 42 }
        _ = try input.click(target, at: Point(x: 150, y: 120), button: .left, count: 1, modifiers: [])
        XCTAssertEqual(input.activation.drainReports().map(\.userPID), [7])
        XCTAssertEqual(desktop.front, 7)
    }

    func testThePublicPathIsUsedOnlyWhenAllowed() throws {
        PrivateAPI.enabled = false
        defer { PrivateAPI.enabled = true }
        XCTAssertThrowsError(try BackgroundInput.livePoster(.init())) { error in
            XCTAssertEqual((error as? HostError)?.code, .privateAPIUnavailable)
        }
        XCTAssertEqual(try BackgroundInput.livePoster(.init(allowPublicPostToPid: true)).mechanism, "cgevent")
    }

    func testSecurityUIIsNeverATarget() throws {
        let loginWindow = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.loginwindow").first)
        let target = InputTarget(pid: loginWindow.processIdentifier)
        XCTAssertThrowsError(try makeInput().type(target, text: "x")) { error in
            XCTAssertEqual((error as? HostError)?.code, .protectedTarget)
        }
        XCTAssertTrue(poster.posts.isEmpty)
    }
}
