import HostEngine
import XCTest
@testable import Hench

/// The floating panel asks about every Hench SDK caller's risky actions, but not about one Hench's window shows.
final class ApprovalPrompterTests: XCTestCase {
    private let now: Int64 = 1_700_000_000_000

    private func request(_ id: String, age seconds: Double = 10) -> ApprovalRequest {
        ApprovalRequest(id: id, taskID: nil, actionHash: "hash-\(id)", summary: "Send the email",
                        createdAtMs: now - Int64(seconds * 1000), expiresAtMs: now + 300_000)
    }

    private func changes(_ pending: [ApprovalRequest], open: Set<String> = [], window: ApprovalPrompter.Window = .init())
        -> (close: Set<String>, show: [String]) {
        let result = ApprovalPrompter.changes(pending: pending, open: open, window: window, now: now)
        return (result.close, result.show.map(\.id))
    }

    func testAskedWhenHenchWindowIsNotInFront() {
        let result = changes([request("a", age: 0), request("b")])
        XCTAssertEqual(result.show, ["a", "b"], "at once: nothing else on this computer asks")
        XCTAssertEqual(result.close, [])
    }

    func testNotAskedWhileHenchWindowShowsIt() {
        let window = ApprovalPrompter.Window(inFront: true, shows: "a")
        XCTAssertEqual(changes([request("a")], window: window).show, [])
        // A panel already open goes once the window shows the same approval, and comes back when it doesn't.
        XCTAssertEqual(changes([request("a")], open: ["a"], window: window).close, ["a"])
        XCTAssertEqual(changes([request("a")]).show, ["a"])
    }

    func testAnotherCallersRequestIsAskedAfterTheWindowHadAMoment() {
        let window = ApprovalPrompter.Window(inFront: true, shows: nil)
        XCTAssertEqual(changes([request("sdk", age: 0.5)], window: window).show, [], "the window may be about to show it")
        XCTAssertEqual(changes([request("sdk", age: ApprovalPrompter.windowGrace)], window: window).show, ["sdk"])
        XCTAssertEqual(changes([request("sdk"), request("a")], window: .init(inFront: true, shows: "a")).show, ["sdk"])
    }

    func testPanelsForAnsweredRequestsClose() {
        let result = changes([request("b")], open: ["a", "b"])
        XCTAssertEqual(result.close, ["a"])
        XCTAssertEqual(result.show, [], "b's panel is already open")
    }
}
