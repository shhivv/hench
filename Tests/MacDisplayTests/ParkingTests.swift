import Foundation
import HostKit
import XCTest
@testable import MacDisplay

/// An app whose windows behave like the window server's: on a display only while not minimized and the app is
/// not hidden.
final class FakeApp: ParkingBackend, @unchecked Sendable {
    struct Window { var title: String; var frame: Rect; var minimized: Bool }

    private let lock = NSLock()
    private var windows: [UInt32: Window]
    private var order: [UInt32]
    private var hidden: Bool
    var running = true
    /// Unhiding puts the windows back where they were once, as macOS sometimes does.
    var snapBackOnUnhide = false
    /// The window server never shows the windows.
    var neverShows = false
    private(set) var calls: [String] = []

    init(_ windows: [(UInt32, Window)], hidden: Bool = false) {
        self.windows = Dictionary(uniqueKeysWithValues: windows)
        self.order = windows.map(\.0)
        self.hidden = hidden
    }

    func window(_ id: UInt32) -> Window? { lock.withLock { windows[id] } }
    var isHiddenNow: Bool { lock.withLock { hidden } }

    func windows(pid: Int32) throws -> [ParkableWindow] {
        lock.withLock { order.compactMap { id in windows[id].map { ParkableWindow(windowID: id, title: $0.title, frame: $0.frame, minimized: $0.minimized) } } }
    }

    func isHidden(pid: Int32) -> Bool { lock.withLock { hidden } }

    func setHidden(pid: Int32, _ hidden: Bool) throws {
        lock.withLock {
            calls.append(hidden ? "hide" : "unhide")
            if !hidden, snapBackOnUnhide {
                for id in order { windows[id]?.frame.x = 10 }
                snapBackOnUnhide = false
            }
            self.hidden = hidden
        }
    }

    func move(pid: Int32, windowID: UInt32, to origin: Point) -> Bool {
        lock.withLock {
            calls.append("move \(windowID) \(Int(origin.x)),\(Int(origin.y))")
            windows[windowID]?.frame.x = origin.x
            windows[windowID]?.frame.y = origin.y
            return windows[windowID] != nil
        }
    }

    func resize(pid: Int32, windowID: UInt32, width: Double, height: Double) -> Bool {
        lock.withLock {
            calls.append("resize \(windowID) \(Int(width))x\(Int(height))")
            windows[windowID]?.frame.width = width
            windows[windowID]?.frame.height = height
            return true
        }
    }

    func setMinimized(pid: Int32, windowID: UInt32, _ minimized: Bool) -> Bool {
        lock.withLock {
            calls.append("\(minimized ? "minimize" : "unminimize") \(windowID)")
            windows[windowID]?.minimized = minimized
            return true
        }
    }

    func isMinimized(pid: Int32, windowID: UInt32) -> Bool { lock.withLock { windows[windowID]?.minimized ?? false } }

    func onScreenFrame(windowID: UInt32) -> Rect? {
        lock.withLock {
            guard !neverShows, !hidden, let window = windows[windowID], !window.minimized else { return nil }
            return window.frame
        }
    }

    func isRunning(pid: Int32) -> Bool { lock.withLock { running } }
}

final class FakeDisplay: ParkingDisplay, @unchecked Sendable {
    let bounds = Rect(x: 1512, y: 0, width: 1920, height: 1080)
    private let lock = NSLock()
    private(set) var holders = 0
    private(set) var acquired = 0
    var failure: HostError?

    func acquireBounds() throws -> Rect {
        try lock.withLock {
            if let failure { throw failure }
            holders += 1
            acquired += 1
            return bounds
        }
    }

    func release() { lock.withLock { holders -= 1 } }
}

final class Recorder: LedgerRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [LedgerEntry] = []
    func record(_ entry: LedgerEntry) { lock.withLock { entries.append(entry) } }
}

final class ParkingTests: XCTestCase {
    let home = Rect(x: 200, y: 150, width: 640, height: 480)
    let other = Rect(x: 300, y: 250, width: 500, height: 400)

    func testParksAMinimizedWindowAndPutsItBack() throws {
        let app = FakeApp([(11, .init(title: "Doc", frame: home, minimized: true))])
        let display = FakeDisplay()
        let parking = WindowParking(backend: app, display: display)
        let ledger = Recorder()

        let result = try parking.park(pid: 42, ledger: ledger)
        XCTAssertEqual(result.windowIDs, [11])
        XCTAssertEqual(result.unminimized, 11)
        XCTAssertFalse(result.unhid)
        XCTAssertFalse(result.alreadyParked)
        XCTAssertEqual(app.window(11)?.frame.origin, Point(x: 1552, y: 40))
        XCTAssertEqual(app.window(11)?.minimized, false)
        XCTAssertTrue(parking.isParked(pid: 42))
        XCTAssertEqual(parking.parkedWindowIDs(pid: 42), [11])
        XCTAssertEqual(parking.parkedWindowIDs, [11])
        XCTAssertEqual(display.holders, 1)
        // Moved while still minimized, so the user never sees it travel.
        XCTAssertEqual(app.calls, ["move 11 1552,40", "unminimize 11"])

        XCTAssertEqual(ledger.entries.count, 1)
        let entry = ledger.entries[0]
        XCTAssertEqual(entry.kind, .windowParked)
        XCTAssertEqual(entry.undo, .unpark(pid: 42, windowID: 11))
        XCTAssertTrue(entry.cleanupByDefault)
        XCTAssertEqual(entry.subject["minimized"], true)
        XCTAssertEqual(entry.subject["hidden"], false)
        XCTAssertEqual(result.entries, ledger.entries)

        XCTAssertTrue(parking.release(pid: 42))
        XCTAssertEqual(app.window(11)?.minimized, true)
        XCTAssertEqual(app.window(11)?.frame, home)
        XCTAssertFalse(parking.isParked(pid: 42))
        XCTAssertEqual(display.holders, 0)
        // Minimized again first, then moved back out of sight.
        XCTAssertEqual(Array(app.calls.suffix(2)), ["minimize 11", "move 11 200,150"])
        XCTAssertFalse(parking.release(pid: 42))
    }

    func testParksAllOpenWindowsOfAHiddenAppAndHidesItAgain() throws {
        let app = FakeApp([(1, .init(title: "A", frame: home, minimized: false)), (2, .init(title: "B", frame: other, minimized: false)),
                           (3, .init(title: "C", frame: home, minimized: true))], hidden: true)
        let display = FakeDisplay()
        let parking = WindowParking(backend: app, display: display)

        let result = try parking.park(pid: 7)
        XCTAssertEqual(result.windowIDs, [1, 2])
        XCTAssertTrue(result.unhid)
        XCTAssertNil(result.unminimized)
        XCTAssertFalse(app.isHiddenNow)
        XCTAssertEqual(app.window(1)?.frame.origin, Point(x: 1552, y: 40))
        XCTAssertEqual(app.window(2)?.frame.origin, Point(x: 1582, y: 70))
        XCTAssertEqual(app.window(3)?.minimized, true)

        XCTAssertEqual(parking.releaseAll(), [7])
        XCTAssertTrue(app.isHiddenNow)
        XCTAssertEqual(app.window(1)?.frame, home)
        XCTAssertEqual(app.window(2)?.frame, other)
        XCTAssertEqual(display.holders, 0)
    }

    func testAHiddenAppWithOnlyMinimizedWindowsUnhidesAndUnminimizesOne() throws {
        let app = FakeApp([(5, .init(title: "", frame: home, minimized: true))], hidden: true)
        let parking = WindowParking(backend: app, display: FakeDisplay())
        let result = try parking.park(pid: 1)
        XCTAssertEqual(result.windowIDs, [5])
        XCTAssertTrue(result.unhid)
        XCTAssertEqual(result.unminimized, 5)
        parking.release(pid: 1)
        XCTAssertTrue(app.isHiddenNow)
        XCTAssertEqual(app.window(5)?.minimized, true)
    }

    func testBringsTheWantedMinimizedWindow() throws {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: true)), (2, .init(title: "", frame: other, minimized: true))])
        let display = FakeDisplay()
        let parking = WindowParking(backend: app, display: display)
        XCTAssertEqual(try parking.park(pid: 1, windowID: 2).windowIDs, [2])
        XCTAssertEqual(app.window(1)?.minimized, true)

        // The same window again: nothing moves.
        let again = try parking.park(pid: 1, windowID: 2)
        XCTAssertTrue(again.alreadyParked)
        XCTAssertTrue(again.entries.isEmpty)
        XCTAssertEqual(display.acquired, 1)

        // Another window: the first goes back, then the other comes.
        XCTAssertEqual(try parking.park(pid: 1, windowID: 1).windowIDs, [1])
        XCTAssertEqual(app.window(2)?.minimized, true)
        XCTAssertEqual(app.window(2)?.frame, other)
        XCTAssertEqual(display.holders, 1)
        parking.release(pid: 1)
        XCTAssertEqual(display.holders, 0)
    }

    func testParksAgainWhenTheAppWasHiddenAfterParking() throws {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: true))])
        let display = FakeDisplay()
        let parking = WindowParking(backend: app, display: display)
        _ = try parking.park(pid: 1)
        try app.setHidden(pid: 1, true)

        let again = try parking.park(pid: 1)
        XCTAssertFalse(again.alreadyParked)
        XCTAssertTrue(again.unhid)
        XCTAssertFalse(app.isHiddenNow)
        XCTAssertEqual(app.window(1)?.frame.origin, Point(x: 1552, y: 40))
        XCTAssertEqual(display.holders, 1)
        parking.release(pid: 1)
        XCTAssertTrue(app.isHiddenNow)
        XCTAssertEqual(app.window(1)?.frame, home)
        XCTAssertEqual(display.holders, 0)
    }

    func testRestoresTheFrameWhenTheWindowWasResizedWhileParked() throws {
        let app = FakeApp([(9, .init(title: "", frame: home, minimized: true))])
        let parking = WindowParking(backend: app, display: FakeDisplay())
        _ = try parking.park(pid: 1)
        _ = app.resize(pid: 1, windowID: 9, width: 300, height: 200)
        parking.release(pid: 1)
        XCTAssertEqual(app.window(9)?.frame, home)
    }

    func testMovesWindowsAgainWhenUnhidingPutsThemBack() throws {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: false))], hidden: true)
        app.snapBackOnUnhide = true
        let parking = WindowParking(backend: app, display: FakeDisplay())
        _ = try parking.park(pid: 1)
        XCTAssertEqual(app.window(1)?.frame.origin, Point(x: 1552, y: 40))
        XCTAssertEqual(app.calls.filter { $0.hasPrefix("move") }.count, 2)
        parking.release(pid: 1)
    }

    func testFailsWithoutAWindowAndHoldsNothing() {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: false))])
        let display = FakeDisplay()
        let parking = WindowParking(backend: app, display: display)
        XCTAssertThrowsError(try parking.park(pid: 1)) { XCTAssertEqual(($0 as? HostError)?.code, .targetUnavailable) }
        XCTAssertEqual(display.acquired, 0)
        XCTAssertFalse(parking.isParked(pid: 1))
    }

    func testPutsEverythingBackWhenTheWindowNeverShows() {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: true))])
        app.neverShows = true
        let display = FakeDisplay()
        let parking = WindowParking(backend: app, display: display)
        let ledger = Recorder()
        XCTAssertThrowsError(try parking.park(pid: 1, ledger: ledger)) { XCTAssertEqual(($0 as? HostError)?.code, .targetUnavailable) }
        XCTAssertEqual(app.window(1)?.minimized, true)
        XCTAssertEqual(app.window(1)?.frame, home)
        XCTAssertEqual(display.holders, 0)
        XCTAssertTrue(ledger.entries.isEmpty)
    }

    func testReportsAMissingPrivateAPI() {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: true))])
        let display = FakeDisplay()
        display.failure = HostError(.privateAPIUnavailable, "no CGVirtualDisplay")
        let parking = WindowParking(backend: app, display: display)
        XCTAssertThrowsError(try parking.park(pid: 1)) { XCTAssertEqual(($0 as? HostError)?.code, .privateAPIUnavailable) }
        XCTAssertEqual(app.window(1)?.frame, home)
        XCTAssertFalse(parking.isParked(pid: 1))
    }

    func testForgetsAppsThatQuitAndGivesBackTheDisplay() throws {
        let first = FakeApp([(1, .init(title: "", frame: home, minimized: true))])
        let display = FakeDisplay()
        let parking = WindowParking(backend: first, display: display)
        _ = try parking.park(pid: 1)
        first.running = false
        XCTAssertThrowsError(try parking.park(pid: 2))  // The fake has no windows left to park; the dead session is pruned first.
        XCTAssertFalse(parking.isParked(pid: 1))
        XCTAssertEqual(display.holders, 0)
    }

    func testSeveralAppsShareTheDisplayAndCascade() throws {
        let display = FakeDisplay()
        let a = FakeApp([(1, .init(title: "", frame: home, minimized: true))])
        let parkingA = WindowParking(backend: a, display: display)
        _ = try parkingA.park(pid: 1)
        let b = FakeApp([(2, .init(title: "", frame: home, minimized: true)), (3, .init(title: "", frame: home, minimized: true))])
        // One parking per backend here; the shared one holds every app's sessions.
        let parkingB = WindowParking(backend: b, display: display)
        _ = try parkingB.park(pid: 2)
        XCTAssertEqual(display.holders, 2)
        parkingA.release(pid: 1)
        XCTAssertEqual(display.holders, 1)
        parkingB.release(pid: 2)
        XCTAssertEqual(display.holders, 0)
    }

    func testMarksParkedWindowsAndRunsItsUndo() throws {
        let app = FakeApp([(4, .init(title: "", frame: home, minimized: true))])
        let parking = WindowParking(backend: app, display: FakeDisplay())
        _ = try parking.park(pid: 3)
        let windows = parking.marked([
            WindowInfo(windowID: 4, pid: 3, title: "", onScreen: true, bounds: Rect(x: 1552, y: 40, width: 640, height: 480)),
            WindowInfo(windowID: 8, pid: 3, title: "", onScreen: true, bounds: home),
        ])
        XCTAssertEqual(windows.map(\.parked), [true, false])
        XCTAssertFalse(parking.undo(.hideApp(pid: 3)))
        XCTAssertTrue(parking.undo(.unpark(pid: 3, windowID: 4)))
        XCTAssertFalse(parking.isParked(pid: 3))
    }

    func testNeedsParkingForAWindowOffTheDisplays() {
        let app = FakeApp([(1, .init(title: "", frame: home, minimized: true)), (2, .init(title: "", frame: other, minimized: false))])
        let parking = WindowParking(backend: app, display: FakeDisplay())
        XCTAssertTrue(parking.needsParking(pid: 1, windowID: 1))
        XCTAssertFalse(parking.needsParking(pid: 1, windowID: 2))
    }
}

final class ParkingPlanTests: XCTestCase {
    func w(_ id: UInt32, minimized: Bool) -> ParkableWindow { ParkableWindow(windowID: id, frame: Rect(x: 0, y: 0, width: 100, height: 100), minimized: minimized) }

    func testChoosesAsArcDoes() {
        let windows = [w(1, minimized: false), w(2, minimized: true), w(3, minimized: true)]
        XCTAssertEqual(ParkingPlan.choose(windows: windows, hidden: false, wanted: nil), ParkingPlan(moving: [w(2, minimized: true)], unminimize: w(2, minimized: true)))
        XCTAssertEqual(ParkingPlan.choose(windows: windows, hidden: false, wanted: 3).unminimize?.windowID, 3)
        XCTAssertEqual(ParkingPlan.choose(windows: windows, hidden: true, wanted: 3), ParkingPlan(moving: [w(1, minimized: false)], unminimize: nil))
        XCTAssertEqual(ParkingPlan.choose(windows: [w(1, minimized: false)], hidden: false, wanted: nil).moving, [])
    }
}
