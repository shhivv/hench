import XCTest
@testable import Hench

final class ClaudeKeyTests: XCTestCase {
    func testAnAnthropicKeyLooksLikeOne() {
        XCTAssertTrue(AppDelegate.looksLikeClaudeKey("sk-ant-api03-" + String(repeating: "a", count: 40)))
    }

    func testAnythingElseIsTurnedAway() {
        XCTAssertFalse(AppDelegate.looksLikeClaudeKey(""), "nothing pasted")
        XCTAssertFalse(AppDelegate.looksLikeClaudeKey("sk-proj-" + String(repeating: "a", count: 40)), "another company's key")
        XCTAssertFalse(AppDelegate.looksLikeClaudeKey("sk-ant-"), "only the prefix")
        XCTAssertFalse(AppDelegate.looksLikeClaudeKey("sk-ant-api03-abc def" + String(repeating: "a", count: 20)), "a space inside")
    }
}
