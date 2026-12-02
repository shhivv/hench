import AppKit
import ApplicationServices
import HostKit
import ImageIO
import MacSystem
import XCTest
@testable import MacDisplay

/// Live tests against a TextEdit instance of their own (THIRDHAND_LIVE=1). They run in name order on one
/// instance, which the class tear-down quits.
final class LiveDisplayTests: XCTestCase {
    nonisolated(unsafe) static var app: LiveTextEdit?
    nonisolated(unsafe) static var launchFailure: Error?
    nonisolated(unsafe) static var timings: [(String, Double)] = []

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["THIRDHAND_LIVE"] == "1", "Live tests need THIRDHAND_LIVE=1")
        try XCTSkipUnless(AXIsProcessTrusted() && CGPreflightScreenCaptureAccess(), "Needs Accessibility and Screen Recording")
        if Self.app == nil, let reason = LiveTextEdit.sessionUnusable { throw XCTSkip(reason) }
        if let failure = Self.launchFailure { throw failure }
        if Self.app == nil {
            time("ocr prewarm") { OCR.prewarm() }
            do {
                Self.app = try time("launch TextEdit") { try LiveTextEdit.launch() }
            } catch {
                Self.launchFailure = error  // Once, not once per test.
                throw error
            }
        }
    }

    /// A test that fails while parked must not leave the next one a parked window.
    override func tearDown() {
        WindowParking.shared.releaseAll()
        super.tearDown()
    }

    override class func tearDown() {
        WindowParking.shared.releaseAll()
        app?.quit()
        app = nil
        for (name, ms) in timings { print(String(format: "[timing] %@: %.1f ms", name, ms)) }
        super.tearDown()
    }

    var app: LiveTextEdit { Self.app! }

    @discardableResult
    func time<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        let started = HostClock.nowMs()
        let result = try work()
        Self.timings.append((name, HostClock.elapsedMs(since: started)))
        return result
    }

    // MARK: 1. Capture

    func test1CaptureIsAPictureOfTheWindowAtTheRightScale() throws {
        let bounds = try XCTUnwrap(WindowServer.window(app.windowID)?.bounds)
        let cold = try time("capture screenshot (cold)") { try WindowCapture.screenshot(windowID: app.windowID, pid: app.pid, timeout: 5) }
        let shot = try time("capture screenshot (warm)") { try WindowCapture.screenshot(windowID: app.windowID, pid: app.pid, timeout: 5) }
        XCTAssertEqual(cold.width, shot.width)
        let image = try decode(shot.png)
        XCTAssertEqual(image.width, shot.width)
        XCTAssertEqual(image.height, shot.height)
        try assertNotBlank(image)
        // Nominal: one image pixel per window point, as arc-cua.
        XCTAssertEqual(shot.scale, 1, accuracy: 0.01)
        XCTAssertEqual(Double(shot.width) / bounds.width, shot.scale, accuracy: 0.01)
        XCTAssertEqual(shot.windowID, app.windowID)

        let best = try time("capture image (best)") { try WindowCapture.image(windowID: app.windowID, resolution: .best, timeout: 5) }
        XCTAssertEqual(best.scale, backingScale(of: bounds), accuracy: 0.01)
        try assertNotBlank(best.image)

        let first = try time("thumbnail") { try WindowCapture.thumbnail(of: bounds, windowIDs: [app.windowID], timeout: 5) }
        let second = try WindowCapture.thumbnail(of: bounds, windowIDs: [app.windowID], timeout: 5)
        XCTAssertEqual(first.pixels.count, 96 * 64)
        XCTAssertGreaterThan(Set(first.pixels).count, 4, "The thumbnail is uniform")
        XCTAssertTrue(first.looksLike(second))
        let probe = try time("visual probe") { try VisualProbe.capture(pid: app.pid, axEvents: 0, timeout: 5) }
        XCTAssertEqual(probe.windowID, app.windowID)
        XCTAssertTrue(probe.matches(try VisualProbe.capture(pid: app.pid, axEvents: 0, timeout: 5)))
        XCTAssertFalse(app.frontmostIsMine)
    }

    // MARK: 2. OCR

    func test2OCRFindsTheText() throws {
        let bounds = try XCTUnwrap(WindowServer.window(app.windowID)?.bounds)
        let result = try time("ocr observe (nominal, capture + recognize)") { try OCR.observe(windowID: app.windowID, timeout: 10) }
        Self.timings.append(("ocr recognize only (nominal)", result.elapsedMs))
        let matches = OCR.find("parking probe 4821", in: result)
        let match = try XCTUnwrap(matches.first, "OCR read: \(result.elements.map(\.name))")
        XCTAssertGreaterThan(match.confidence, 0.5)
        XCTAssertTrue(bounds.contains(match.bounds.center))
        XCTAssertTrue(match.lineBounds.contains(match.bounds.center))
        XCTAssertTrue(OCRText.normalized(match.matched).contains("parking probe 4821"))
        XCTAssertTrue(result.elements.allSatisfy { $0.source == "ocr" && $0.id.hasPrefix("ocr_") })

        let again = try OCR.observe(windowID: app.windowID, timeout: 10)
        XCTAssertEqual(OCR.find("parking probe 4821", in: again).first?.elementID, match.elementID, "Ids are stable between reads")
        let best = try time("ocr observe (best)") { try OCR.observe(windowID: app.windowID, options: OCROptions(resolution: .best), timeout: 10) }
        XCTAssertFalse(OCR.find("4821", in: best).isEmpty)
    }

    // MARK: 3. A minimized window

    func test3ParksAMinimizedWindowAndMinimizesItAgain() throws {
        let geometry = WindowGeometry()
        let original = try geometry.frame(pid: app.pid, windowID: app.windowID)
        let minimized = try time("minimize (AX)") { try geometry.minimize(pid: app.pid, windowID: app.windowID) }
        XCTAssertEqual(minimized.first?.undo, .custom(kind: WindowGeometry.unminimizeUndo, arguments: ["pid": .number(Double(app.pid)), "window_id": .number(Double(app.windowID))]))
        XCTAssertTrue(Poll.until(timeout: 2) { AppWindows.known(self.app.windowID)?.onScreen == false })
        XCTAssertTrue(WindowParking.shared.needsParking(pid: app.pid, windowID: app.windowID))

        let ledger = LiveRecorder()
        let parked = try time("park minimized") { try WindowParking.shared.park(pid: app.pid, windowID: app.windowID, ledger: ledger) }
        XCTAssertEqual(parked.windowIDs, [app.windowID])
        XCTAssertEqual(parked.unminimized, app.windowID)
        XCTAssertEqual(ledger.entries.map(\.kind), [.windowParked])
        XCTAssertEqual(ledger.entries.first?.undo, .unpark(pid: app.pid, windowID: app.windowID))
        try assertParkedAndCapturable()

        // Resized while parked: release puts the original frame back.
        let resized = try geometry.resize(pid: app.pid, windowID: app.windowID, width: original.width - 60, height: original.height - 40)
        XCTAssertEqual(resized.first?.kind, .windowMoved)

        XCTAssertTrue(time("release minimized") { WindowParking.shared.release(pid: app.pid) })
        XCTAssertEqual(AppWindows.axWindow(pid: app.pid, windowID: app.windowID)?.bool(kAXMinimizedAttribute), true)
        XCTAssertEqual(AppWindows.known(app.windowID)?.onScreen, false)
        let restored = try geometry.frame(pid: app.pid, windowID: app.windowID)
        XCTAssertTrue(AppWindows.sameFrame(restored, original), "\(restored) is not \(original)")
        XCTAssertFalse(WindowParking.shared.isParked(pid: app.pid))
        XCTAssertNil(VirtualDisplay.shared.current)
        XCTAssertFalse(app.frontmostIsMine)
    }

    // MARK: 4. A hidden app

    func test4ParksAHiddenAppAndHidesItAgain() throws {
        let geometry = WindowGeometry()
        _ = try geometry.unminimize(pid: app.pid, windowID: app.windowID)
        XCTAssertTrue(Poll.until(timeout: 2) { WindowServer.window(self.app.windowID)?.onScreen == true })
        let original = try geometry.frame(pid: app.pid, windowID: app.windowID)
        // NSRunningApplication.hide() can answer false yet hide; the backend falls back to accessibility then.
        try AXParkingBackend().setHidden(pid: app.pid, true)
        XCTAssertTrue(Poll.until(timeout: 3) { AXParkingBackend().isHidden(pid: self.app.pid) })
        XCTAssertTrue(WindowParking.shared.needsParking(pid: app.pid))

        let parked = try time("park hidden") { try WindowParking.shared.park(pid: app.pid) }
        XCTAssertTrue(parked.unhid)
        XCTAssertNil(parked.unminimized)
        XCTAssertEqual(parked.windowIDs, [app.windowID])
        XCTAssertFalse(AXParkingBackend().isHidden(pid: app.pid))
        try assertParkedAndCapturable()

        XCTAssertTrue(time("release hidden") { WindowParking.shared.release(pid: app.pid) })
        XCTAssertTrue(AXParkingBackend().isHidden(pid: app.pid))
        XCTAssertEqual(AppWindows.known(app.windowID)?.onScreen, false)
        XCTAssertTrue(AppWindows.sameFrame(try geometry.frame(pid: app.pid, windowID: app.windowID), original))
        XCTAssertNil(VirtualDisplay.shared.current)
        XCTAssertFalse(app.frontmostIsMine)
    }

    // MARK: 5. Nothing left behind

    func test5TheVirtualDisplayIsGone() throws {
        WindowParking.shared.releaseAll()
        XCTAssertEqual(VirtualDisplay.shared.holders, 0)
        XCTAssertNil(VirtualDisplay.shared.current)
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            // The window server removes displays only while displays are awake (see VirtualDisplay).
            print("[note] the main display is asleep; removal of the released display waits for it to wake. Listed: \(VirtualDisplay.listedDisplays())")
            return
        }
        XCTAssertTrue(Poll.until(timeout: 3) { VirtualDisplay.listedDisplays().isEmpty }, "Still listed: \(VirtualDisplay.listedDisplays())")
    }

    // MARK: Checks

    /// The window is on the virtual display, on screen to the window server, and capturable there.
    func assertParkedAndCapturable(file: StaticString = #filePath, line: UInt = #line) throws {
        let display = try XCTUnwrap(VirtualDisplay.shared.current, file: file, line: line)
        let info = try XCTUnwrap(WindowServer.window(app.windowID), file: file, line: line)
        XCTAssertTrue(info.onScreen, "Not on screen to the window server", file: file, line: line)
        let bounds = try XCTUnwrap(info.bounds, file: file, line: line)
        XCTAssertTrue(display.bounds.contains(bounds.origin), "\(bounds) is not on \(display.bounds)", file: file, line: line)
        XCTAssertFalse(WindowServer.displays().filter { !VirtualDisplay.isHosts($0.id) }.contains { $0.bounds.contains(bounds.origin) },
                       "The window reaches a user display", file: file, line: line)
        XCTAssertTrue(WindowParking.shared.marked(AppWindows.onScreen(pid: app.pid)).contains { $0.windowID == app.windowID && $0.parked }, file: file, line: line)
        let shot = try time("capture parked window") { try WindowCapture.screenshot(windowID: app.windowID, pid: app.pid, timeout: 5) }
        try assertNotBlank(try decode(shot.png), file: file, line: line)
        // The virtual display has one pixel per point.
        XCTAssertEqual(try WindowCapture.image(windowID: app.windowID, resolution: .best, timeout: 5).scale, 1, accuracy: 0.01, file: file, line: line)
        let read = try time("ocr parked window") { try OCR.observe(windowID: app.windowID, timeout: 10) }
        XCTAssertFalse(OCR.find("parking probe 4821", in: read).isEmpty, "OCR read: \(read.elements.map(\.name))", file: file, line: line)
        XCTAssertFalse(app.frontmostIsMine, "TextEdit took the foreground", file: file, line: line)
    }

    func decode(_ png: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func assertNotBlank(_ image: CGImage, file: StaticString = #filePath, line: UInt = #line) throws {
        let pixels = ImageEncoding.luminance(image)
        let (low, high) = (pixels.min() ?? 0, pixels.max() ?? 0)
        XCTAssertGreaterThan(Int(high) - Int(low), 60, "The image is blank or uniform", file: file, line: line)
        XCTAssertGreaterThan(Set(pixels).count, 16, "The image has almost no distinct levels", file: file, line: line)
    }

    /// Pixels per point of the display showing the window.
    func backingScale(of bounds: Rect) -> Double {
        guard let display = WindowServer.displays().first(where: { $0.bounds.contains(bounds.center) }),
              let mode = CGDisplayCopyDisplayMode(display.id) else { return 1 }
        return Double(mode.pixelWidth) / display.bounds.width
    }
}

final class LiveRecorder: LedgerRecorder, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [LedgerEntry] = []
    func record(_ entry: LedgerEntry) { lock.withLock { entries.append(entry) } }
}
