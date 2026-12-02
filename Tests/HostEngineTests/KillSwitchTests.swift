import CoreGraphics
import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class KillSwitchLogicTests: XCTestCase {
    let hotkey = KeyChord(key: "PERIOD", modifiers: [.control, .option, .command])

    private func logic(onUserInput: Bool = true, armed: Bool = true) -> KillSwitchLogic {
        var logic = KillSwitchLogic(settings: KillSwitchSettings(onUserInput: onUserInput, hotkey: hotkey, debounce: 1, resumeGrace: 0.3,
                                                                 minPointerTravel: 4))
        logic.armed = armed
        return logic
    }

    private func key(_ code: UInt16, _ modifiers: KeyModifiers = [], at ms: Double, userData: Int64 = 0) -> InputSample {
        InputSample(kind: .keyDown, userData: userData, keyCode: code, modifiers: modifiers, atMs: ms)
    }

    private func move(_ travel: Double, at ms: Double) -> InputSample {
        InputSample(kind: .mouseMoved, travel: travel, atMs: ms)
    }

    func testTheHostsOwnInputIsIgnored() {
        var logic = logic()
        XCTAssertEqual(logic.decide(key(0, at: 10_000, userData: InputMarker.userData)), .ignore(.ownInput))
        XCTAssertEqual(logic.decide(InputSample(kind: .mouseDown, userData: InputMarker.userData, atMs: 10_000)), .ignore(.ownInput))
        XCTAssertEqual(logic.decide(key(0, at: 10_000, userData: 42)), .trip(.userInput), "other marks are the user's")
    }

    func testUserInputTripsOnlyWhileArmedAndEnabled() {
        var disarmed = logic(armed: false)
        XCTAssertEqual(disarmed.decide(key(0, at: 10_000)), .ignore(.disarmed))
        var disabled = logic(onUserInput: false)
        XCTAssertEqual(disabled.decide(key(0, at: 10_000)), .ignore(.disabled))
        for kind: InputSample.Kind in [.keyDown, .flagsChanged, .mouseDown, .mouseDragged, .scroll, .anyInput] {
            var armed = logic()
            XCTAssertEqual(armed.decide(InputSample(kind: kind, keyCode: 0, atMs: 10_000)), .trip(.userInput), kind.rawValue)
        }
    }

    func testTheHotkeyAlwaysTrips() {
        var logic = logic(onUserInput: false, armed: false)
        logic.pause()
        XCTAssertEqual(logic.decide(key(47, [.control, .option, .command], at: 10_000)), .trip(.hotkey))
        var other = self.logic(onUserInput: false)
        XCTAssertEqual(other.decide(key(47, [.control, .option, .command, .shift], at: 10_000)), .ignore(.disabled), "extra modifiers")
        XCTAssertEqual(other.decide(key(47, [.control, .command], at: 10_000)), .ignore(.disabled), "missing modifier")
        XCTAssertEqual(other.decide(InputSample(kind: .flagsChanged, keyCode: 47, modifiers: [.control, .option, .command], atMs: 10_000)),
                       .ignore(.disabled), "only a key press counts")
    }

    func testTripsAreDebounced() {
        var logic = logic()
        XCTAssertEqual(logic.decide(key(0, at: 10_000)), .trip(.userInput))
        XCTAssertEqual(logic.decide(key(1, at: 10_500)), .ignore(.debounced))
        XCTAssertEqual(logic.decide(key(47, [.control, .option, .command], at: 10_900)), .ignore(.debounced))
        XCTAssertEqual(logic.decide(key(2, at: 11_001)), .trip(.userInput))
        XCTAssertEqual(logic.manualTrip(at: 11_500), .ignore(.debounced))
        XCTAssertEqual(logic.manualTrip(at: 12_100), .trip(.manual))
    }

    func testPausesNestAndAGraceFollowsThem() {
        var logic = logic()
        logic.pause()
        logic.pause()
        XCTAssertEqual(logic.decide(key(0, at: 10_000)), .ignore(.paused))
        logic.resume(at: 10_100)
        XCTAssertEqual(logic.decide(key(0, at: 10_150)), .ignore(.paused), "still one pause open")
        logic.resume(at: 10_200)
        XCTAssertEqual(logic.decide(key(0, at: 10_400)), .ignore(.grace))
        XCTAssertEqual(logic.decide(key(0, at: 10_501)), .trip(.userInput))
        logic.resume(at: 20_000)
        XCTAssertEqual(logic.pauses, 0, "an extra resume does not go negative")
    }

    func testPointerJitterIsIgnored() {
        var logic = logic()
        XCTAssertEqual(logic.decide(move(1.5, at: 10_000)), .ignore(.jitter))
        XCTAssertEqual(logic.decide(InputSample(kind: .other, atMs: 10_000)), .ignore(.jitter))
        XCTAssertEqual(logic.decide(move(12, at: 10_000)), .trip(.userInput))
    }
}

final class KillSwitchTests: XCTestCase {
    private func killSwitch() -> KillSwitch {
        KillSwitch(settings: KillSwitchSettings(debounce: 0.05, resumeGrace: 0.05))
    }

    func testTripsCallEveryHandler() {
        let kill = killSwitch()
        let first = expectation(description: "first"), second = expectation(description: "second")
        let trips = Recorder<KillSwitchTrip>()
        kill.onTrip { trips.append($0); first.fulfill() }
        let removed = kill.onTrip { _ in XCTFail("removed handlers are not called") }
        kill.removeHandler(removed)
        kill.onTrip { _ in second.fulfill() }
        kill.setArmed(true)
        XCTAssertEqual(kill.handle(InputSample(kind: .mouseDown)), .trip(.userInput))
        wait(for: [first, second], timeout: 1)
        XCTAssertEqual(trips.values.first?.reason, .userInput)
        XCTAssertEqual(trips.values.first?.input, "mouse_down")
        XCTAssertEqual(trips.values.first?.error.code, .killed)
    }

    func testPauseTokensResumeOnceAndOnRelease() async throws {
        let kill = killSwitch()
        kill.setArmed(true)
        var pause: KillSwitchPause? = kill.pause()
        XCTAssertEqual(kill.handle(InputSample(kind: .keyDown, keyCode: 0)), .ignore(.paused))
        pause?.resume()
        pause?.resume()
        pause = nil
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(kill.handle(InputSample(kind: .keyDown, keyCode: 0)), .trip(.userInput))

        do { _ = kill.pause() }  // released at once
        try await Task.sleep(nanoseconds: 80_000_000)
        let afterRelease = kill.handle(InputSample(kind: .keyDown, keyCode: 1))
        XCTAssertEqual(afterRelease, .trip(.userInput))

        let inside = await kill.whilePaused { kill.handle(InputSample(kind: .scroll)) }
        XCTAssertEqual(inside, .ignore(.paused))
        XCTAssertEqual(kill.status["paused"], false)
    }

    func testStatusBeforeStarting() {
        let kill = KillSwitch(config: HostConfig())
        XCTAssertEqual(kill.mode, .off)
        XCTAssertEqual(kill.status["hotkey"], "CTRL+ALT+MOD+PERIOD")
        XCTAssertEqual(kill.status["armed"], false)
        XCTAssertEqual(kill.status["hotkey_available"], false)
    }

    func testEventFieldsAreReadFromSyntheticEvents() throws {
        // Built, never posted: nothing reaches any app.
        let source = CGEventSource(stateID: .privateState)
        source?.userData = InputMarker.userData
        let key = try XCTUnwrap(CGEvent(keyboardEventSource: source, virtualKey: 47, keyDown: true))
        key.flags = [.maskControl, .maskAlternate, .maskCommand, .maskAlphaShift]
        let sample = EventTapMonitor.sample(.keyDown, key)
        XCTAssertEqual(sample.kind, .keyDown)
        XCTAssertEqual(sample.keyCode, 47)
        XCTAssertEqual(sample.modifiers, [.control, .option, .command], "caps lock is not a modifier here")
        XCTAssertEqual(sample.userData, InputMarker.userData)

        let user = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: .zero, mouseButton: .left))
        user.setDoubleValueField(.mouseEventDeltaX, value: 3)
        user.setDoubleValueField(.mouseEventDeltaY, value: 4)
        let moved = EventTapMonitor.sample(.mouseMoved, user)
        XCTAssertEqual(moved.kind, .mouseMoved)
        XCTAssertEqual(moved.travel, 5, accuracy: 0.001)
        XCTAssertEqual(moved.userData, 0)
        XCTAssertEqual(EventTapMonitor.sample(.rightMouseDown, user).kind, .mouseDown)
    }
}

final class KillSwitchTaskTests: XCTestCase {
    var dir: TemporaryDirectory!

    override func setUp() { dir = TemporaryDirectory("kill") }
    override func tearDown() { dir.remove() }

    func testATripStopsRunningTasksAndArmsOnlyWhileTheyRun() async throws {
        let env = try testEnvironment(dir)
        let manager = TaskManager(environment: env, executor: ClosureExecutor { context in
            try await Gate().pass(context)
            return .complete()
        })
        let kill = KillSwitch(settings: KillSwitchSettings(debounce: 0.01, resumeGrace: 0.01))
        await manager.bind(to: kill)
        XCTAssertEqual(kill.status["armed"], false)

        let id = try await manager.create(spec: TaskSpec(goal: "g"), caller: .local).id
        await waitUntil("armed") { kill.status["armed"] == true }
        XCTAssertEqual(kill.handle(InputSample(kind: .keyDown, userData: InputMarker.userData, keyCode: 0)), .ignore(.ownInput))
        XCTAssertEqual(kill.handle(InputSample(kind: .keyDown, keyCode: 0)), .trip(.userInput))

        let report = try await manager.wait(id, until: .terminal, timeout: 5)
        XCTAssertEqual(report.status, .cancelled)
        XCTAssertEqual(report.error?.code, .killed)
        await waitUntil("disarmed") { kill.status["armed"] == false }
        let records = try XCTUnwrap(env.audit).records()
        XCTAssertTrue(records.contains { $0.op == "kill_switch" && $0.task == id && $0.errorCode == "killed" })
    }
}

/// Creates a real listen-only event tap. Only with THIRDHAND_LIVE=1; it never blocks or changes events.
final class KillSwitchLiveTests: XCTestCase {
    func testStartsAndStopsWithoutTouchingInput() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THIRDHAND_LIVE"] == "1", "Set THIRDHAND_LIVE=1 to create a real event tap")
        let kill = KillSwitch(config: HostConfig())
        kill.onTrip { _ in }
        let mode = kill.start()
        XCTAssertEqual(mode, CGPreflightListenEventAccess() ? .eventTap : .polling)
        XCTAssertEqual(kill.status["mode"], .string(mode.rawValue))
        // Disarmed, so ordinary input during the test is only observed.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        kill.stop()
        XCTAssertEqual(kill.mode, .off)
    }
}
