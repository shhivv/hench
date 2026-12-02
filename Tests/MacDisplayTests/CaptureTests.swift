import CoreGraphics
import HostKit
import XCTest
@testable import MacDisplay

final class CoordinatesTests: XCTestCase {
    func testVisionBoxesFlipIntoImagePixels() {
        let pixels = Coordinates.imagePixels(fromVision: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), imageWidth: 800, imageHeight: 400)
        XCTAssertEqual(pixels, Rect(x: 200, y: 100, width: 400, height: 100))
    }

    func testImagePixelsMapOntoTheWindowInGlobalPoints() {
        // A Retina image (2 px per point) of a window on a display to the left of the main one.
        let window = Rect(x: -1200, y: 100, width: 600, height: 400)
        let global = Coordinates.global(fromImagePixels: Rect(x: 100, y: 50, width: 200, height: 40), imageWidth: 1200, imageHeight: 800, windowBounds: window)
        XCTAssertEqual(global, Rect(x: -1150, y: 125, width: 100, height: 20))
    }

    func testScreenshotPixelsWindowPointsAndGlobalPointsRoundTrip() {
        let window = Rect(x: 1552, y: 40, width: 700, height: 500)
        let pixel = Point(x: 300, y: 120)
        let point = Coordinates.windowPoint(fromImagePixel: pixel, scale: 2)
        XCTAssertEqual(point, Point(x: 150, y: 60))
        XCTAssertEqual(Coordinates.imagePixel(fromWindowPoint: point, scale: 2), pixel)
        let global = Coordinates.global(fromWindowPoint: point, windowBounds: window)
        XCTAssertEqual(global, Point(x: 1702, y: 100))
        XCTAssertEqual(Coordinates.windowPoint(fromGlobal: global, windowBounds: window), point)
        XCTAssertEqual(Coordinates.global(fromImagePixel: pixel, scale: 2, windowBounds: window), global)
        XCTAssertEqual(Coordinates.windowPoint(fromImagePixel: pixel, scale: 0), pixel)
    }

    func testCaptureSizeFollowsResolutionAndMaxSide() {
        let bounds = Rect(x: 0, y: 0, width: 800, height: 600)
        XCTAssertTrue(WindowCapture.pixelSize(bounds, pointPixelScale: 2, resolution: .nominal, maxSide: nil) == (800, 600))
        XCTAssertTrue(WindowCapture.pixelSize(bounds, pointPixelScale: 2, resolution: .best, maxSide: nil) == (1600, 1200))
        XCTAssertTrue(WindowCapture.pixelSize(bounds, pointPixelScale: 2, resolution: .best, maxSide: 1568) == (1568, 1176))
        XCTAssertTrue(WindowCapture.pixelSize(bounds, pointPixelScale: 1, resolution: .nominal, maxSide: 1568) == (800, 600))
    }

    func testScreenshotSummaryHasArcsFields() {
        let shot = Screenshot(png: Data([1]), width: 640, height: 480, scale: 0.876543, windowID: 9, title: "Doc", bounds: Rect(x: 0, y: 0, width: 730, height: 548))
        XCTAssertEqual(shot.summary, ["width": 640, "height": 480, "scale": 0.8765, "window_id": 9, "title": "Doc"])
    }
}

final class ThumbnailTests: XCTestCase {
    func thumbnail(changing count: Int, by delta: Int) -> (Thumbnail, Thumbnail) {
        let before = [UInt8](repeating: 20, count: 96 * 64)
        var after = before
        for index in 0..<count { after[index] = UInt8(20 + delta) }
        return (Thumbnail(width: 96, height: 64, pixels: before), Thumbnail(width: 96, height: 64, pixels: after))
    }

    func testACaretBlinkIsNotAChange() {
        // arc-cua: more than 0.2% of 6144 pixels (12) must move by more than 24 levels.
        let (a, b) = thumbnail(changing: 12, by: 200)
        XCTAssertTrue(a.looksLike(b))
        let (c, d) = thumbnail(changing: 13, by: 200)
        XCTAssertFalse(c.looksLike(d))
        let (e, f) = thumbnail(changing: 6000, by: 24)
        XCTAssertTrue(e.looksLike(f))
    }

    func testDifferentSizesNeverMatch() {
        XCTAssertFalse(Thumbnail(width: 2, height: 1, pixels: [0, 0]).looksLike(Thumbnail(width: 1, height: 1, pixels: [0])))
    }

    func testProbesMatchOnlyForTheSameWindowAndEvents() {
        let (a, b) = thumbnail(changing: 3, by: 100)
        let bounds = Rect(x: 0, y: 0, width: 100, height: 100)
        let probe = VisualProbe(pid: 1, windowID: 2, bounds: bounds, thumbnail: a, axEvents: 5)
        XCTAssertTrue(probe.matches(VisualProbe(pid: 1, windowID: 2, bounds: bounds, thumbnail: b, axEvents: 5)))
        XCTAssertFalse(probe.matches(VisualProbe(pid: 1, windowID: 2, bounds: bounds, thumbnail: b, axEvents: 6)))
        XCTAssertFalse(probe.matches(VisualProbe(pid: 1, windowID: 3, bounds: bounds, thumbnail: b, axEvents: 5)))
        XCTAssertFalse(probe.matches(VisualProbe(pid: 1, windowID: 2, bounds: bounds, thumbnail: nil, axEvents: 5)))
        XCTAssertTrue(VisualProbe(pid: 1, windowID: nil, bounds: nil, thumbnail: nil, axEvents: 0)
            .matches(VisualProbe(pid: 1, windowID: nil, bounds: nil, thumbnail: nil, axEvents: 0)))
    }
}

final class SyncBridgeTests: XCTestCase {
    func testReturnsTheResult() throws {
        XCTAssertEqual(try SyncBridge.wait(timeout: 1) { 42 }, 42)
    }

    func testPassesErrorsThrough() {
        XCTAssertThrowsError(try SyncBridge.wait(timeout: 1) { () async throws -> Int in throw HostError.notFound("gone") }) { error in
            XCTAssertEqual((error as? HostError)?.code, .notFound)
        }
    }

    func testTimesOutAndCancels() {
        let started = Date()
        XCTAssertThrowsError(try SyncBridge.wait(timeout: 0.1) { () async throws -> Int in
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return 1
        }) { error in
            XCTAssertEqual((error as? HostError)?.code, .timeout)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testWorksOffTheMainThread() throws {
        let done = expectation(description: "background")
        DispatchQueue.global().async {
            XCTAssertEqual(try? SyncBridge.wait(timeout: 1) { "ok" }, "ok")
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }
}
