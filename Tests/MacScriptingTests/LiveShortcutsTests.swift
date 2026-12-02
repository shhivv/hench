import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// Live: lists the user's shortcuts (read only) and asks for one that cannot exist. Never runs a real shortcut.
final class LiveShortcutsTests: XCTestCase {
    func testListAndMissingShortcut() async throws {
        try Live.requireEnabled()
        let shortcuts = Shortcuts()
        let start = Date()
        let list = try await shortcuts.list()
        let folders = try await shortcuts.folders()
        Report.note("Shortcuts.list(): \(list.count) shortcuts, \(list.filter { $0.identifier != nil }.count) with identifiers, \(folders.count) folders, \(list.filter { $0.folder != nil }.count) in folders; \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        XCTAssertTrue(list.allSatisfy { $0.identifier != nil })

        let missing = "thirdhand-no-such-shortcut-\(UUID().uuidString)"
        do {
            _ = try await shortcuts.run(name: missing, outputType: "public.plain-text", timeout: 30)
            XCTFail("expected not_found")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .notFound)
            Report.note("Shortcuts.run(missing): \(error.code.rawValue) (\(error.details?["stderr"]?.stringValue ?? ""))")
        }
    }
}
