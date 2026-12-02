import Foundation
import HostKit
import MacSystem
import XCTest
@testable import MacAX

/// Finder is the user's: the test opens one window of its own, on a temporary folder of 2,000 files, reads only
/// that window, and closes only it.
final class FinderLiveTests: XCTestCase {
    static let fileCount = 2000

    func testReadsAWindowOfTwoThousandFilesAndClosesIt() throws {
        try Live.require()
        let tabbing = Live.run("/usr/bin/defaults", ["read", "-g", "AppleWindowTabbingMode"]).trimmingCharacters(in: .whitespacesAndNewlines)
        try XCTSkipIf(tabbing == "always", "Folders would open as tabs of the user's own windows")
        let finderPid = try XCTUnwrap(Live.pids(named: "Finder").first, "Finder is not running")

        let folder = try Live.temporaryDirectory("finder")
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 1...Self.fileCount {
            FileManager.default.createFile(atPath: folder.appendingPathComponent(String(format: "file-%04d.txt", index)).path, contents: nil)
        }
        let batched = try AXApp(pid: finderPid, readPreference: .batched)
        defer { batched.release() }
        let rows = try AXApp(pid: finderPid, readPreference: .hierarchy)
        defer { rows.release() }
        let automatic = try AXApp(pid: finderPid, readPreference: .automatic)
        defer { automatic.release() }
        let existing = Set(try batched.windows().map(\.windowID))

        Live.run("/usr/bin/open", ["-g", folder.path])
        var window: WindowInfo?
        _ = Live.waitFor(10) {
            window = (try? batched.windows())?.first { !existing.contains($0.windowID) && $0.title == folder.lastPathComponent }
            return window != nil
        }
        let id = try XCTUnwrap(window, "Finder opened no new window on the folder").windowID
        var closed = false
        defer {
            // Close only the window this test opened, if the test did not get to.
            if !closed, let snapshot = try? batched.observe(windowID: id),
               let close = snapshot.elements.first(where: { $0.metadata["window_control"] == "close" }) {
                _ = try? batched.perform(.click, element: close.id, in: snapshot)
            }
        }
        // Finder fills a new window's list as it reads the folder.
        _ = Live.waitFor(10) { ((try? batched.observe(windowID: id))?.elements.filter { $0.name.hasPrefix("file-") }.count ?? 0) > 5 }

        var timings: [String: [Double]] = [:]
        var last: [String: Snapshot] = [:]
        for _ in 0..<12 {
            for (label, app) in [("batched", batched), ("rows", rows), ("automatic", automatic)] {
                let started = HostClock.nowMs()
                let snapshot = try app.observe(windowID: id)
                timings[label, default: []].append(HostClock.nowMs() - started)
                last[label] = snapshot
            }
        }
        let plain = try XCTUnwrap(last["batched"]), fast = try XCTUnwrap(last["rows"])
        let files = plain.elements.filter { $0.name.hasPrefix("file-") || ($0.value?.stringValue ?? "").hasPrefix("file-") }
        XCTAssertFalse(files.isEmpty, "the window shows the folder's files: \(plain.elements.prefix(40).map(\.compact))")
        XCTAssertLessThan(plain.elements.count, 1200, "only the files on screen are read, not all \(Self.fileCount)")
        XCTAssertNil(plain.context["partial"])
        func shape(_ snapshot: Snapshot) -> [String] { snapshot.elements.map { "\($0.role)|\($0.name)|\($0.actions.map(\.rawValue))|\($0.value?.jsonString() ?? "")" } }
        let onlyPlain = shape(plain).filter { !shape(fast).contains($0) }, onlyFast = shape(fast).filter { !shape(plain).contains($0) }
        XCTAssertEqual(shape(plain), shape(fast), "both paths read the same elements: \(onlyPlain.prefix(5)) vs \(onlyFast.prefix(5))")
        XCTAssertEqual(last["automatic"]?.context["read"]?["path"], "batched", "a window with a list is read batched")
        func median(_ label: String) -> Double { Array(timings[label]!.dropFirst(2)).median }
        Live.report(String(
            format: "finder %d files: %d elements (%d file entries), observe median batched %.1f ms, hierarchy rows %.1f ms, automatic %.1f ms; rows read %@",
            Self.fileCount, plain.elements.count, files.count, median("batched"), median("rows"), median("automatic"),
            fast.context["read"]?.jsonString() ?? "-"
        ))

        let input = RecordingInput()
        let close = try XCTUnwrap(plain.elements.first { $0.metadata["window_control"] == "close" }, "the window has a close button")
        XCTAssertEqual(try batched.perform(.click, element: close.id, in: plain, input: input), ChannelUse(.accessibility, "ax.press"))
        XCTAssertEqual(input.calls, [])
        closed = Live.waitFor(5) { !AppWindows.exists(id) }
        XCTAssertTrue(closed, "the test's window closed")
        XCTAssertThrowsError(try batched.observe(windowID: id)) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable)
        }
    }
}
