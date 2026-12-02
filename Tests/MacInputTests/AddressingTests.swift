import HostKit
import XCTest
@testable import MacInput

final class AddressingTests: XCTestCase {
    let directory = FakeDirectory(
        windows: [window(9, 100, 100, 400, 300), window(11, 200, 150, 200, 100), window(12, 600, 100, 200, 200)],
        offDisplay: [13],
        sheets: [9: [11]],
        focused: [42: 12]
    )

    func resolve(_ target: InputTarget, _ point: Point?) throws -> UInt32 {
        try InputAddressing.window(for: target, at: point, in: directory).windowID
    }

    func testPointOutsideTheTargetWindowIsRefused() {
        XCTAssertThrowsError(try resolve(InputTarget(pid: 42, windowID: 9), Point(x: 50, y: 50))) { error in
            XCTAssertEqual((error as? HostError)?.code, .unsupportedAction)
            XCTAssertEqual((error as? HostError)?.message, "The point is outside Editor's window 9")
        }
    }

    func testEdgesCountAsInside() throws {
        XCTAssertEqual(try resolve(InputTarget(pid: 42, windowID: 9), Point(x: 500, y: 400)), 9)
        XCTAssertEqual(try resolve(InputTarget(pid: 42, windowID: 9), Point(x: 100, y: 100)), 9)
    }

    func testCallerBoundsWinOverTheWindowServers() {
        let target = InputTarget(pid: 42, windowID: 9, windowBounds: Rect(x: 100, y: 100, width: 50, height: 50))
        XCTAssertThrowsError(try resolve(target, Point(x: 300, y: 300)))
        XCTAssertEqual(try? resolve(target, Point(x: 120, y: 120)), 9)
    }

    func testAnAttachedSheetTakesItsWindowsInput() throws {
        XCTAssertEqual(try resolve(InputTarget(pid: 42, windowID: 9), Point(x: 250, y: 200)), 11)
        XCTAssertEqual(try resolve(InputTarget(pid: 42, windowID: 9), Point(x: 120, y: 120)), 9)
        XCTAssertEqual(try resolve(InputTarget(pid: 42, windowID: 9), nil), 11)
    }

    func testWithoutAWindowIDTheWindowUnderThePointOrTheKeyWindow() throws {
        XCTAssertEqual(try resolve(InputTarget(pid: 42), Point(x: 700, y: 150)), 12)
        XCTAssertEqual(try resolve(InputTarget(pid: 42), nil), 12)
        XCTAssertThrowsError(try resolve(InputTarget(pid: 42), Point(x: 5, y: 5))) { error in
            XCTAssertEqual((error as? HostError)?.code, .unsupportedAction)
        }
    }

    func testWindowsOffTheDisplayOrGoneAreUnavailable() {
        XCTAssertThrowsError(try resolve(InputTarget(pid: 42, windowID: 13), nil)) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable)
            XCTAssertEqual((error as? HostError)?.details?["reason"], "not_on_display")
        }
        XCTAssertThrowsError(try resolve(InputTarget(pid: 42, windowID: 99), nil)) { error in
            XCTAssertEqual((error as? HostError)?.details?["reason"], "gone")
        }
        XCTAssertThrowsError(try resolve(InputTarget(pid: 77, windowID: 9), nil)) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable)
        }
    }

    func testAnAppWithNoWindowHasNowhereForKeys() {
        let empty = FakeDirectory()
        XCTAssertThrowsError(try InputAddressing.window(for: InputTarget(pid: 42), at: nil, in: empty)) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable)
        }
    }
}

final class ActivationGuardTests: XCTestCase {
    func testTheFrontIsHandedBackWhenTheTargetTakesItAfterInput() throws {
        let desktop = FakeDesktop()
        let guarding = ActivationGuard(environment: desktop.environment, watchIntervalMs: nil)
        guarding.begin(42)
        XCTAssertNil(guarding.end(42))
        desktop.now += 500
        desktop.front = 42
        let report = try XCTUnwrap(guarding.check(42))
        XCTAssertEqual(report.targetPID, 42)
        XCTAssertEqual(report.userPID, 7)
        XCTAssertEqual(report.userWindowID, 70)
        XCTAssertEqual(report.afterMs, 500)
        XCTAssertTrue(report.restored)
        XCTAssertEqual(desktop.restores.map(\.0), [7])
        XCTAssertEqual(desktop.restores.map(\.1), [70])
        XCTAssertEqual(guarding.drainReports(), [report])
        XCTAssertEqual(guarding.drainReports(), [])
    }

    func testAfterTheWindowSwitchingToTheAppIsTheUsersChoice() {
        let desktop = FakeDesktop()
        let guarding = ActivationGuard(environment: desktop.environment, watchIntervalMs: nil)
        guarding.begin(42)
        guarding.end(42)
        desktop.now += ActivationGuard.windowMs + 1
        desktop.front = 42
        XCTAssertNil(guarding.check(42))
        XCTAssertTrue(desktop.restores.isEmpty)
    }

    func testActivationDuringTheInputIsCaughtAtTheEnd() {
        let desktop = FakeDesktop()
        let guarding = ActivationGuard(environment: desktop.environment, watchIntervalMs: nil)
        guarding.begin(42)
        desktop.now += 200
        desktop.front = 42
        XCTAssertEqual(guarding.end(42)?.afterMs, 0)
        XCTAssertEqual(desktop.front, 7)
    }

    func testNothingIsGuardedWhenTheUserIsInTheTargetApp() {
        let desktop = FakeDesktop()
        desktop.front = 42
        let guarding = ActivationGuard(environment: desktop.environment, watchIntervalMs: nil)
        guarding.begin(42)
        XCTAssertNil(guarding.end(42))
        XCTAssertNil(guarding.check(42))
        XCTAssertTrue(desktop.restores.isEmpty)
    }

    func testAFailedRestoreIsRecordedForCleanup() throws {
        let desktop = FakeDesktop()
        desktop.restoreSucceeds = false
        let ledger = RecordingLedger()
        let guarding = ActivationGuard(environment: desktop.environment, ledger: ledger, watchIntervalMs: nil)
        guarding.begin(42)
        desktop.front = 42
        XCTAssertEqual(guarding.end(42)?.restored, false)
        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.kind, .focusChanged)
        XCTAssertEqual(entry.undo, .restoreFocus(pid: 7, windowID: 70))
        XCTAssertTrue(entry.cleanupByDefault)
    }

    func testTheWatcherCatchesALateActivation() {
        let desktop = FakeDesktop()
        let guarding = ActivationGuard(environment: desktop.environment, watchIntervalMs: 5)
        guarding.begin(42)
        XCTAssertNil(guarding.end(42))
        desktop.now += 700
        desktop.front = 42
        let deadline = Date().addingTimeInterval(2)
        while desktop.restores.isEmpty, Date() < deadline { usleep(5_000) }
        XCTAssertEqual(desktop.restores.map(\.0), [7])
        XCTAssertEqual(guarding.drainReports().map(\.afterMs), [700])
    }

    func testTheWatcherStopsWhenTheWindowCloses() {
        let desktop = FakeDesktop()
        let guarding = ActivationGuard(environment: desktop.environment, watchIntervalMs: 5)
        guarding.begin(42)
        guarding.end(42)
        desktop.now += ActivationGuard.windowMs + 1
        usleep(50_000)
        desktop.front = 42
        usleep(50_000)
        XCTAssertTrue(desktop.restores.isEmpty)
    }

    func testTheLockScreenIsNeverTreatedAsTheUsersApp() {
        let desktop = FakeDesktop()
        var environment = desktop.environment
        environment.isProtected = { $0 == 7 }
        let guarding = ActivationGuard(environment: environment, watchIntervalMs: nil)
        guarding.begin(42)
        desktop.front = 42
        XCTAssertNil(guarding.end(42))
        XCTAssertTrue(desktop.restores.isEmpty)
    }
}
