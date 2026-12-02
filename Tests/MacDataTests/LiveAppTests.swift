import AppKit
import Foundation
import HostKit
import MacSystem
import XCTest
@testable import MacData

/// Launches the test's own Calculator instance. Opt in with THIRDHAND_LIVE=1.
final class LiveAppTests: XCTestCase {
    func testLaunchHiddenWithoutTakingFocusThenShowHideAndQuit() async throws {
        try XCTSkipUnless(liveTestsEnabled, "Set THIRDHAND_LIVE=1 to run live tests")
        let apps = AppLifecycle()
        let frontBefore = WindowServer.frontWindow()?.pid
        let ledger = RecordingLedger()

        let info = try await apps.launch(app: "com.apple.calculator", hidden: true, newInstance: true, freshState: true,
                                         waitForWindow: .seconds(15), ledger: ledger)
        let pid = info.pid
        // Quit our instance however the test ends.
        addTeardownBlock { if ProcessExit.isRunning(pid) { NSRunningApplication(processIdentifier: pid)?.forceTerminate() } }
        print("[live] launched Calculator pid \(pid), front window pid before \(frontBefore.map(String.init) ?? "none")")

        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.kind, .appLaunched)
        XCTAssertEqual(entry.undo, .quitApp(pid: pid, bundleID: "com.apple.calculator"))
        XCTAssertTrue(entry.cleanupByDefault)

        let window = try await apps.waitForWindow(pid: pid, timeout: .seconds(1))
        print("[live] window \(window.windowID) on screen \(window.onScreen) bounds \(String(describing: window.bounds))")
        XCTAssertFalse(WindowServer.onScreenWindows().contains { $0.pid == pid }, "launched hidden: nothing on screen")
        assertFocusUnchanged(from: frontBefore, ours: pid)

        XCTAssertTrue(info.hidden, "reported hidden")
        try await apps.unhide(pid: pid, activate: false, ledger: ledger)
        let shown = await waitUntil { WindowServer.onScreenWindows().contains { $0.pid == pid } }
        XCTAssertTrue(shown, "unhide showed the window")
        assertFocusUnchanged(from: frontBefore, ours: pid)
        XCTAssertEqual(ledger.entries.last?.undo, .hideApp(pid: pid))
        _ = try await DataUndo().run(.hideApp(pid: pid))
        let hiddenAgain = await waitUntil { !WindowServer.onScreenWindows().contains { $0.pid == pid } }
        XCTAssertTrue(hiddenAgain, "the undo hid it again")

        let outcome = try await DataUndo().run(entry.undo!)
        XCTAssertTrue(outcome.done, outcome.detail)
        XCTAssertFalse(ProcessExit.isRunning(pid))
        assertFocusUnchanged(from: frontBefore, ours: pid)
    }

    /// The user's front app must not change because of us. Other engineers' live tests run on this Mac too,
    /// so a change to some other app is reported rather than failed.
    private func assertFocusUnchanged(from before: Int32?, ours: Int32, file: StaticString = #filePath, line: UInt = #line) {
        let now = WindowServer.frontWindow()?.pid
        XCTAssertNotEqual(now, ours, "our Calculator came to the front", file: file, line: line)
        XCTAssertNotEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, ours, "our Calculator became active", file: file, line: line)
        if now != before { print("[live] front window moved from pid \(before.map(String.init) ?? "none") to \(now.map(String.init) ?? "none"), not ours") }
    }

    /// Window-server state changes asynchronously after hide and unhide; check it every 50 ms for up to 3 s.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<60 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}
