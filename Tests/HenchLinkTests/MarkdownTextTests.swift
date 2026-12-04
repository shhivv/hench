@testable import HenchLink
import XCTest

final class MarkdownTextTests: XCTestCase {
    func testANotificationGetsTheWordsWithoutTheSymbols() {
        XCTAssertEqual(MarkdownText.plain("**Booked**: a [table](https://x.com) at *8*, `BA 117`"), "Booked: a table at 8, BA 117")
        XCTAssertEqual(MarkdownText.plain("## Today\n- Pick up the suit\n- Call Sam\n> quoted\n```\ncode\n```"),
                       "Today\n• Pick up the suit\n• Call Sam\nquoted\ncode")
        XCTAssertEqual(MarkdownText.plain("It costs **£4"), "It costs **£4", "half-written stays as typed")
    }

    func testTheMacDrawsBoldAndLinks() {
        let text = MarkdownText.attributed("Your **flight** leaves at [8](https://ba.com)")
        XCTAssertEqual(String(text.characters), "Your flight leaves at 8")
        let bold = text.runs.first { String(text[$0.range].characters) == "flight" }
        XCTAssertEqual(bold?.inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertTrue(text.runs.contains { $0.link == URL(string: "https://ba.com") })
    }
}
