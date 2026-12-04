import Foundation
import XCTest
@testable import HenchLink

final class HenchHomeTests: XCTestCase {
    func testTheFolderIsCalledHench() {
        XCTAssertEqual(HenchHome().root.lastPathComponent, "Hench")
    }
}
