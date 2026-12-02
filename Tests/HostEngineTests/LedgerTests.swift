import Foundation
import HostKit
import XCTest
@testable import HostEngine

final class LedgerTests: XCTestCase {
    var dir: TemporaryDirectory!

    override func setUp() { dir = TemporaryDirectory("ledger") }
    override func tearDown() { dir.remove() }

    private func entry(_ kind: LedgerEntry.Kind, _ undo: LedgerEntry.Undo?, byDefault: Bool, id: String) -> LedgerEntry {
        LedgerEntry(id: id, kind: kind, subject: ["id": .string(id)], undo: undo, cleanupByDefault: byDefault)
    }

    /// A typical run: start state, an app launched, a file written, an email sent, a window parked, focus taken again.
    private func populated(_ ledger: Ledger) {
        ledger.recordStartState(focusPID: 100, focusWindowID: 7, clipboardArchive: "/tmp/clip-1")
        ledger.record(entry(.appLaunched, .quitApp(pid: 200, bundleID: "com.apple.TextEdit"), byDefault: true, id: "app"))
        ledger.record(entry(.fileCreated, .deleteFile(path: "/tmp/report.txt"), byDefault: false, id: "file"))
        ledger.record(entry(.other, nil, byDefault: false, id: "sent"))
        ledger.record(entry(.windowParked, .unpark(pid: 200, windowID: 9), byDefault: true, id: "park"))
        ledger.record(entry(.focusChanged, .restoreFocus(pid: 200, windowID: 9), byDefault: true, id: "focus-later"))
    }

    private func ids(_ entries: [LedgerEntry]) -> [String] {
        entries.map { $0.subject["id"]?.stringValue ?? $0.kind.rawValue }
    }

    func testEntriesSurviveReopenAndStampTheTask() throws {
        let ledger = try Ledger.begin(taskID: "task-1", root: dir.url)
        populated(ledger)
        let reopened = try Ledger.open(ledger.url)
        XCTAssertEqual(reopened.taskID, "task-1")
        XCTAssertEqual(reopened.entries, ledger.entries)
        XCTAssertEqual(reopened.entries.count, 7)
        XCTAssertTrue(reopened.entries.allSatisfy { $0.taskID == "task-1" })
        XCTAssertFalse(reopened.isFinished)
    }

    func testBeginReopensRatherThanOverwrites() throws {
        let first = try Ledger.begin(taskID: "same", root: dir.url)
        first.record(entry(.fileCreated, .deleteFile(path: "/tmp/a"), byDefault: true, id: "a"))
        let second = try Ledger.begin(taskID: "same", root: dir.url)
        XCTAssertEqual(ids(second.entries), ["a"])
    }

    func testUnfinishedFindsLedgersWhoseCleanupNeverRan() async throws {
        let crashed = try Ledger.begin(taskID: "crashed", root: dir.url)
        crashed.record(entry(.appLaunched, .quitApp(pid: 1, bundleID: nil), byDefault: true, id: "x"))
        let clean = try Ledger.begin(taskID: "clean", root: dir.url)
        clean.record(entry(.appLaunched, .quitApp(pid: 2, bundleID: nil), byDefault: true, id: "y"))
        let registry = UndoRegistry()
        registry.register(.quitApp) { _, _ in }
        _ = await clean.runCleanup(mode: .restore, registry: registry)

        let unfinished = Ledger.unfinished(root: dir.url)
        XCTAssertEqual(unfinished.map(\.taskID), ["crashed"])
        XCTAssertEqual(ids(unfinished[0].entries), ["x"])
    }

    func testInterruptedLastLineIsDroppedAndLedgerStaysUsable() throws {
        let ledger = try Ledger.begin(taskID: "torn", root: dir.url)
        ledger.record(entry(.fileCreated, .deleteFile(path: "/tmp/a"), byDefault: true, id: "a"))
        // A crash mid-write leaves a partial line with no newline.
        let handle = try FileHandle(forWritingTo: ledger.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"type":"entry","entry":{"id":"b","ki"#.utf8))
        try handle.close()

        let reopened = try Ledger.open(ledger.url)
        XCTAssertEqual(ids(reopened.entries), ["a"])
        reopened.record(entry(.fileCreated, .deleteFile(path: "/tmp/c"), byDefault: true, id: "c"))
        XCTAssertEqual(ids(try Ledger.open(ledger.url).entries), ["a", "c"])
    }

    func testRecordingAfterCleanupMakesTheLedgerUnfinishedAgain() async throws {
        let ledger = try Ledger.begin(taskID: "again", root: dir.url)
        _ = await ledger.runCleanup(mode: .restore, registry: UndoRegistry())
        XCTAssertTrue(try Ledger.open(ledger.url).isFinished)
        ledger.record(entry(.fileCreated, .deleteFile(path: "/tmp/a"), byDefault: true, id: "a"))
        XCTAssertFalse(ledger.isFinished)
        XCTAssertFalse(try Ledger.open(ledger.url).isFinished)
    }

    // MARK: Plans

    func testRestorePlanUndoesDefaultsAndStartStateNewestFirst() throws {
        let ledger = try Ledger.begin(taskID: "plan", root: dir.url)
        populated(ledger)
        // Later focus restores are superseded by the one taken at the start.
        XCTAssertEqual(ids(ledger.cleanupPlan(mode: .restore)), ["park", "app", "clipboard_changed", "focus_changed"])
    }

    func testKeepPlanOnlyPutsBackHiddenWindowsFocusAndClipboard() throws {
        let ledger = try Ledger.begin(taskID: "keep", root: dir.url)
        populated(ledger)
        let plan = ledger.cleanupPlan(mode: .keep)
        // The launched app stays; a window parked out of sight never does.
        XCTAssertEqual(ids(plan), ["park", "clipboard_changed", "focus_changed"])
        XCTAssertEqual(plan.last?.undo, .restoreFocus(pid: 100, windowID: 7))
    }

    func testUndoAllPlanUndoesEverythingReversible() throws {
        let ledger = try Ledger.begin(taskID: "all", root: dir.url)
        populated(ledger)
        XCTAssertEqual(ids(ledger.cleanupPlan(mode: .undoAll)), ["park", "file", "app", "clipboard_changed", "focus_changed"])
    }

    // MARK: Running cleanup

    func testCleanupRunsInOrderAndContinuesPastFailures() async throws {
        let ledger = try Ledger.begin(taskID: "run", root: dir.url)
        populated(ledger)
        let ran = Recorder<String>()
        let registry = UndoRegistry()
        registry.register(.unpark) { undo, _ in ran.append(undo.key.rawValue) }
        registry.register(.quitApp) { undo, _ in
            ran.append(undo.key.rawValue)
            throw HostError(.appNotRunning, "gone")
        }
        registry.register(.restoreFocus) { undo, _ in ran.append(undo.key.rawValue) }
        // No executor for restore_clipboard: reported, not fatal.

        let outcomes = await ledger.runCleanup(mode: .restore, registry: registry)

        XCTAssertEqual(ran.values, ["unpark", "quit_app", "restore_focus"])
        let byID = Dictionary(uniqueKeysWithValues: outcomes.map { ($0.entryID, $0) })
        XCTAssertEqual(outcomes.count, 7)
        XCTAssertEqual(byID["park"]?.status, .done)
        XCTAssertEqual(byID["app"]?.status, .failed)
        XCTAssertEqual(byID["app"]?.error?.code, .appNotRunning)
        XCTAssertEqual(byID["sent"]?.status, .skipped)
        XCTAssertEqual(byID["sent"]?.reason, .notReversible)
        XCTAssertEqual(byID["file"]?.status, .kept)
        XCTAssertEqual(byID["focus-later"]?.reason, .superseded)
        let clipboard = outcomes.first { $0.kind == .clipboardChanged }
        XCTAssertEqual(clipboard?.status, .failed)
        XCTAssertEqual(clipboard?.error?.code, .noUndoExecutor)
        XCTAssertEqual(outcomes.first?.entryID, "focus-later", "outcomes are newest first")
        XCTAssertTrue(ledger.isFinished)

        let reopened = try Ledger.open(ledger.url)
        XCTAssertTrue(reopened.isFinished)
        XCTAssertEqual(reopened.undoneEntryIDs, ["park", ledger.entries[0].id])
    }

    func testRecoveredCleanupSkipsWhatWasAlreadyUndone() async throws {
        let ledger = try Ledger.begin(taskID: "resume", root: dir.url)
        ledger.record(entry(.appLaunched, .quitApp(pid: 1, bundleID: nil), byDefault: true, id: "a"))
        ledger.record(entry(.windowOpened, .closeWindow(pid: 1, windowID: 2, title: "Doc"), byDefault: true, id: "w"))
        let registry = UndoRegistry()
        let ran = Recorder<String>()
        registry.register(.quitApp) { _, entry in ran.append(entry.id) }
        registry.register(.closeWindow) { _, entry in ran.append(entry.id) }
        // The host undid the window, then crashed before finishing.
        _ = await ledger.undo(entryIDs: ["w"], registry: registry)

        let recovered = try XCTUnwrap(Ledger.unfinished(root: dir.url).first)
        let outcomes = await recovered.runCleanup(mode: .restore, registry: registry)
        XCTAssertEqual(ran.values, ["w", "a"])
        XCTAssertEqual(outcomes.first { $0.entryID == "w" }?.reason, .alreadyUndone)
        XCTAssertEqual(outcomes.first { $0.entryID == "a" }?.status, .done)
    }

    func testFailedUndoIsRetriedByALaterCleanup() async throws {
        let ledger = try Ledger.begin(taskID: "retry", root: dir.url)
        ledger.record(entry(.appLaunched, .quitApp(pid: 1, bundleID: nil), byDefault: true, id: "a"))
        let attempts = Recorder<Int>()
        let registry = UndoRegistry()
        registry.register(.quitApp) { _, _ in
            attempts.append(1)
            if attempts.values.count == 1 { throw HostError(.timeout, "busy") }
        }
        _ = await ledger.runCleanup(mode: .restore, registry: registry)
        let second = await ledger.runCleanup(mode: .restore, registry: registry)
        XCTAssertEqual(attempts.values.count, 2)
        XCTAssertEqual(second.first?.status, .done)
    }

    func testHungUndoTimesOutWithoutStallingCleanup() async throws {
        let ledger = try Ledger.begin(taskID: "hung", root: dir.url)
        ledger.record(entry(.appLaunched, .quitApp(pid: 1, bundleID: nil), byDefault: true, id: "a"))
        ledger.record(entry(.windowOpened, .closeWindow(pid: 1, windowID: 2, title: "Doc"), byDefault: true, id: "w"))
        let registry = UndoRegistry()
        registry.register(.closeWindow) { _, _ in
            // Ignores cancellation, as a wedged app message would.
            let end = Date().addingTimeInterval(1)
            while Date() < end { usleep(10_000) }
        }
        registry.register(.quitApp) { _, _ in }
        let start = Date()
        let outcomes = await ledger.runCleanup(mode: .restore, registry: registry, entryTimeout: 0.1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.9)
        XCTAssertEqual(outcomes.first { $0.entryID == "w" }?.error?.code, .timeout)
        XCTAssertEqual(outcomes.first { $0.entryID == "a" }?.status, .done)
    }

    func testKeptEntriesCanBeUndoneLater() async throws {
        let ledger = try Ledger.begin(taskID: "later", root: dir.url)
        populated(ledger)
        let registry = UndoRegistry()
        for key: UndoKey in [.unpark, .quitApp, .restoreFocus, .restoreClipboard, .deleteFile] { registry.register(key) { _, _ in } }
        _ = await ledger.runCleanup(mode: .restore, registry: registry)
        XCTAssertEqual(ids(ledger.undoable), ["focus-later", "file"])

        let outcomes = await ledger.undo(entryIDs: ["file", "sent"], registry: registry)
        XCTAssertEqual(outcomes.map(\.status), [.skipped, .done])
        XCTAssertEqual(ids(ledger.undoable), ["focus-later"])
    }

    func testUndoKeysNameEveryCase() {
        XCTAssertEqual(LedgerEntry.Undo.quitApp(pid: 1, bundleID: nil).key, .quitApp)
        XCTAssertEqual(LedgerEntry.Undo.custom(kind: "mail.draft", arguments: [:]).key.rawValue, "custom:mail.draft")
        let registry = UndoRegistry()
        registry.register(.custom("mail.draft")) { _, _ in }
        XCTAssertNotNil(registry.executor(for: .custom(kind: "mail.draft", arguments: ["id": "1"])))
        XCTAssertNil(registry.executor(for: .custom(kind: "other", arguments: [:])))
    }
}

final class ParkedWindowCleanupTests: XCTestCase {
    func testParkedWindowsArePutBackInEveryMode() {
        let parked = [
            LedgerEntry(kind: .windowParked, subject: [:], undo: .unpark(pid: 1, windowID: 10), cleanupByDefault: true),
            LedgerEntry(kind: .windowParked, subject: [:], undo: .unpark(pid: 1, windowID: 11), cleanupByDefault: true),
        ]
        let launched = LedgerEntry(kind: .appLaunched, subject: [:], undo: .quitApp(pid: 1, bundleID: "x"), cleanupByDefault: true)
        let keep = Ledger.plan(mode: .keep, entries: parked + [launched], undone: [:])
        XCTAssertEqual(Set(keep.map(\.id)), Set(parked.map(\.id)), "keep still puts back every parked window, and nothing else")
    }
}
