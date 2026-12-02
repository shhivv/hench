import CoreGraphics
import HostKit
import MacSystem
import XCTest
@testable import MacDisplay

final class DisplayPlacementTests: XCTestCase {
    let main = Rect(x: 0, y: 0, width: 1512, height: 982)

    func testWhereMacOSPutsItAloneIsKept() {
        XCTAssertNil(DisplayPlacement.plan(virtual: Rect(x: 1512, y: 0, width: 1920, height: 1080), before: [1: main], after: [1: main]))
    }

    func testAUserDisplayPushedAsideGoesBackAndTheVirtualOneGoesPastIt() {
        let external = Rect(x: 1512, y: -200, width: 2560, height: 1440)
        let pushed = Rect(x: 3432, y: -200, width: 2560, height: 1440)
        let plan = DisplayPlacement.plan(virtual: Rect(x: 1512, y: 0, width: 1920, height: 1080), before: [1: main, 2: external], after: [1: main, 2: pushed])
        XCTAssertEqual(plan, DisplayPlacement.Plan(virtualOrigin: Point(x: 4072, y: -200), restore: [2: Point(x: 1512, y: -200)]))
    }

    func testOverlapMovesTheVirtualDisplayOnly() {
        let plan = DisplayPlacement.plan(virtual: Rect(x: 1000, y: 0, width: 1920, height: 1080), before: [1: main], after: [1: main])
        XCTAssertEqual(plan, DisplayPlacement.Plan(virtualOrigin: Point(x: 1512, y: 0), restore: [:]))
    }
}

final class VirtualDisplayAvailabilityTests: XCTestCase {
    func testRefusesWhenPrivateAPIsAreOff() {
        PrivateAPI.enabled = false
        defer { PrivateAPI.enabled = true }
        XCTAssertThrowsError(try VirtualDisplay.requireAvailable()) { error in
            XCTAssertEqual((error as? HostError)?.code, .privateAPIUnavailable)
        }
        XCTAssertFalse(VirtualDisplay.isAvailable)
        // Refused before anything is created.
        XCTAssertThrowsError(try VirtualDisplay().acquire())
    }

    func testReleaseWithoutAcquireIsHarmless() {
        let display = VirtualDisplay()
        display.release()
        XCTAssertEqual(display.holders, 0)
        XCTAssertNil(display.current)
    }
}
