import HostKit
import MacSystem
import XCTest
@testable import MacAX

/// Calculator, an instance of its own: 12 + 30 = 42 pressed through accessibility alone.
final class CalculatorLiveTests: XCTestCase {
    private var calculator: LiveApp?

    override func setUpWithError() throws {
        try Live.require()
        calculator = try LiveApp.launch("Calculator")
    }

    override func tearDown() {
        calculator?.quit()
    }

    private func button(_ names: [String], in snapshot: Snapshot) throws -> Element {
        let found = snapshot.elements.first { $0.role == "Button" && names.contains($0.name) }
        return try XCTUnwrap(found, "no button named \(names) among \(snapshot.elements.filter { $0.role == "Button" }.map(\.name))")
    }

    func testPressesButtonsThroughAccessibilityToMakeFortyTwo() throws {
        let app = try AXApp(pid: try XCTUnwrap(calculator).pid)
        defer { app.release() }
        let input = RecordingInput()
        var snapshot = try app.observe()
        if let clear = snapshot.elements.first(where: { $0.role == "Button" && ["All Clear", "Clear", "AC"].contains($0.name) }) {
            try app.perform(.click, element: clear.id, in: snapshot, input: input)
            snapshot = try app.observe()
        }
        let before = app.settleProbe()
        for names in [["1"], ["2"], ["Add", "+"], ["3"], ["0"], ["Equals", "="]] {
            let use = try app.perform(.click, element: try button(names, in: snapshot).id, in: snapshot, input: input)
            XCTAssertEqual(use, ChannelUse(.accessibility, "ax.press"))
        }
        XCTAssertEqual(input.calls, [], "every press went through accessibility")
        let report = app.settle(since: before)
        XCTAssertTrue(report.reacted, "Calculator announced its display changing")
        let after = try app.observe()
        let shown = after.elements.compactMap { $0.value?.stringValue }.map { $0.filter(\.isNumber) }
        XCTAssertTrue(shown.contains("42"), "display shows 42: \(after.elements.compactMap(\.value))")
        XCTAssertNotEqual(after.revision, snapshot.revision)
        Live.report("calculator: \(after.elements.count) elements, settle \(report.compact.jsonString()), read \(after.context["read"]?.jsonString() ?? "-")")
    }

    func testIdsStayStableAndOldTargetsStayFresh() throws {
        let app = try AXApp(pid: try XCTUnwrap(calculator).pid)
        defer { app.release() }
        // A freshly launched Calculator takes focus after the first accessibility request; that read gains a
        // focused element, and keeps every id it had.
        let warm = try app.observe()
        let first = try app.observe()
        XCTAssertTrue(Set(warm.elements.map(\.id)).isSubset(of: first.elements.map(\.id)))
        let second = try app.observe()
        let changed = Set(first.elements.map(\.compact)).symmetricDifference(second.elements.map(\.compact))
        XCTAssertEqual(first.elements.map(\.id), second.elements.map(\.id), "ids are stable across observations: \(changed)")
        XCTAssertEqual(first.revision, second.revision)
        let seven = try button(["7"], in: first)
        XCTAssertTrue(try app.freshness(of: first, element: seven.id).isFresh)
        XCTAssertEqual(app.liveElement(id: seven.id, in: try XCTUnwrap(first.windowID)).map { AXCF.string($0.quick("AXRole")) }, "AXButton")
        let windows = try app.windows()
        XCTAssertEqual(windows.first?.windowID, first.windowID)
        XCTAssertTrue(windows.first?.onScreen ?? false)
    }

    func testListsAndRunsMenuCommandsInTheBackground() throws {
        let app = try AXApp(pid: try XCTUnwrap(calculator).pid)
        defer { app.release() }
        let commands = try app.commands()
        XCTAssertFalse(commands.isEmpty)
        XCTAssertFalse(commands.contains { $0.path.first == "Apple" }, "the Apple menu is left out")
        let copy = try XCTUnwrap(commands.first { $0.path == ["Edit", "Copy"] }, "\(commands.map(\.pathText))")
        XCTAssertEqual(copy.shortcut, KeyChord(key: "C", modifiers: .command))
        // Only enabled items run shortcuts, as in arc-cua; Hide is always available.
        let hide = try XCTUnwrap(commands.first { $0.shortcut == KeyChord(key: "H", modifiers: .command) })
        XCTAssertTrue(hide.enabled)
        XCTAssertEqual(try app.menuPath(for: KeyChord(key: "H", modifiers: .command)), hide.path)
        XCTAssertEqual(try app.commands(query: "cop").map(\.pathText).first, "Edit > Copy")
        XCTAssertThrowsError(try app.runCommand(path: ["Edit", "No Such Command"])) { error in
            XCTAssertEqual((error as? HostError)?.code, .commandNotFound)
        }
    }

    func testAReadOutOfTimeIsPartialAndKeepsWhatItRead() throws {
        let pid = try XCTUnwrap(calculator).pid
        let full = try AXApp(pid: pid, readPreference: .batched)
        defer { full.release() }
        let whole = try full.observe()
        let hurried = try AXApp(pid: pid, readPreference: .batched, limits: ReadLimits(budget: 0.003))
        defer { hurried.release() }
        let partial = try hurried.observe()
        XCTAssertEqual(partial.context["partial"], true)
        XCTAssertEqual(partial.context["partial_reason"], "deadline")
        XCTAssertLessThan(partial.elements.count, whole.elements.count)
        XCTAssertEqual(partial.elements.first?.role, "Window", "what was read is kept")
        Live.report("partial read: \(partial.elements.count) of \(whole.elements.count) elements in \(partial.context["read"]?["ms"]?.doubleValue ?? 0) ms")
    }

    func testAStoppedAppFailsWithinTheMessagingTimeout() throws {
        let pid = try XCTUnwrap(calculator).pid
        let app = try AXApp(pid: pid, messagingTimeout: 0.25)
        defer { app.release() }
        let window = try XCTUnwrap(try app.observe().windowID)
        kill(pid, SIGSTOP)
        defer { kill(pid, SIGCONT) }
        let started = HostClock.nowMs()
        XCTAssertThrowsError(try app.observe(windowID: window)) { error in
            XCTAssertEqual((error as? HostError)?.code, .targetUnavailable, "\(error)")
        }
        let elapsed = HostClock.nowMs() - started
        XCTAssertLessThan(elapsed, 4000, "a hung app costs the messaging timeout, not the system's 6 s per message")
        Live.report(String(format: "stopped app: observe failed after %.0f ms", elapsed))
    }

    func testReadsTheSameElementsOnBothReadPaths() throws {
        let pid = try XCTUnwrap(calculator).pid
        let batched = try AXApp(pid: pid, readPreference: .batched)
        defer { batched.release() }
        let automatic = try AXApp(pid: pid, readPreference: .automatic)
        defer { automatic.release() }
        try XCTSkipIf(automatic.hierarchyAPI == nil, "This Mac does not export AXUIElementCopyHierarchy")
        var timings: [String: [Double]] = [:]
        var shapes: [String: [String]] = [:]
        for _ in 0..<12 {
            for (label, app) in [("batched", batched), ("hierarchy", automatic)] {
                let started = HostClock.nowMs()
                let snapshot = try app.observe()
                timings[label, default: []].append(HostClock.nowMs() - started)
                shapes[label] = snapshot.elements.map { "\($0.role)|\($0.name)|\($0.actions.map(\.rawValue))|\($0.value?.jsonString() ?? "")" }
                if label == "hierarchy" { shapes["path"] = [snapshot.context["read"]?["path"]?.stringValue ?? "?"] }
            }
        }
        let onlyBatched = (shapes["batched"] ?? []).filter { !(shapes["hierarchy"] ?? []).contains($0) }
        let onlyHierarchy = (shapes["hierarchy"] ?? []).filter { !(shapes["batched"] ?? []).contains($0) }
        XCTAssertEqual(shapes["batched"], shapes["hierarchy"], "both paths read the same elements: \(onlyBatched) vs \(onlyHierarchy)")
        XCTAssertEqual(shapes["path"], ["hierarchy_whole"], "a window without lists is read whole once its plan is known")
        let batchedMs = timings["batched"]!.dropFirst(2).map { $0 }.median
        let hierarchyMs = timings["hierarchy"]!.dropFirst(2).map { $0 }.median
        Live.report(String(format: "calculator observe median: batched %.1f ms, hierarchy %.1f ms (%d elements)",
                           batchedMs, hierarchyMs, shapes["batched"]?.count ?? 0))
    }
}
