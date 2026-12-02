import HostKit
import XCTest
@testable import MacAX

final class ChangeJournalTests: XCTestCase {
    func testOnlyContainersCountWhenElementsComeAndGo() {
        XCTAssertTrue(ChangeJournal.isStructural("AXSheetCreated", role: ""))
        XCTAssertTrue(ChangeJournal.isStructural("AXCreated", role: "AXSheet"))
        XCTAssertFalse(ChangeJournal.isStructural("AXCreated", role: "AXRow"), "a row appearing is not structural")
        XCTAssertFalse(ChangeJournal.isStructural("AXUIElementDestroyed", role: ""), "a destroyed element reports no role")
        XCTAssertFalse(ChangeJournal.isStructural("AXValueChanged", role: "AXTextField"))
    }

    func testChangesAfterASnapshotsMarker() {
        let journal = ChangeJournal()
        journal.record("AXMenuOpened", role: "AXMenu")
        let marker = journal.sequence
        journal.record("AXSheetCreated", role: "AXSheet")
        journal.record("AXFocusedWindowChanged", role: "AXWindow")
        XCTAssertEqual(journal.since(marker).map(\.summary), ["AXSheetCreated AXSheet", "AXFocusedWindowChanged AXWindow"])
        XCTAssertTrue(journal.since(journal.sequence).isEmpty)
    }

    func testKeepsABoundedHistory() {
        let journal = ChangeJournal(history: 4)
        for _ in 0..<10 { journal.record("AXMenuOpened", role: "AXMenu") }
        XCTAssertEqual(journal.sequence, 10)
        XCTAssertEqual(journal.since(0).map(\.sequence), [7, 8, 9, 10])
    }

    func testWaitReturnsWhenAChangeArrives() {
        let journal = ChangeJournal()
        let started = HostClock.nowMs()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { journal.record("AXWindowCreated", role: "AXWindow") }
        let latest = journal.wait(after: 0, untilMs: started + 2000)
        XCTAssertEqual(latest, 1)
        XCTAssertLessThan(HostClock.nowMs() - started, 1000)
    }

    func testWaitGivesUpAtTheDeadline() {
        let journal = ChangeJournal()
        let started = HostClock.nowMs()
        XCTAssertEqual(journal.wait(after: 0, untilMs: started + 60), 0)
        XCTAssertGreaterThanOrEqual(HostClock.nowMs() - started, 55)
    }
}
