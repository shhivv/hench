import Foundation
import HostKit
import XCTest
@testable import MacData

/// File operations that reach outside a temporary folder (the Trash, the Spotlight index). Opt in with THIRDHAND_LIVE=1.
final class LiveFileTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(liveTestsEnabled, "Set THIRDHAND_LIVE=1 to run live tests")
    }

    func testTrashAndPutBack() async throws {
        let directory = try makeTemporaryDirectory(self)
        let ledger = RecordingLedger()
        let files = FileOps(backups: BackupStore(root: directory.appendingPathComponent("backups")), ledger: ledger)
        let original = PathResolver.canonical(directory.path) + "/thirdhand-trash-test-\(UUID().uuidString).txt"
        try files.write(original, text: "trash me")

        let change = try files.trash(original)
        let trashed = try XCTUnwrap(change.trashedTo)
        // Whatever happens below, our own test file does not stay in the user's Trash.
        addTeardownBlock { try? FileManager.default.removeItem(atPath: trashed) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: original))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed))
        let entry = try XCTUnwrap(ledger.entries.last)
        XCTAssertEqual(entry.kind, .fileTrashed)
        XCTAssertEqual(entry.undo, .moveFile(from: trashed, to: original))

        _ = try await DataUndo().run(entry.undo!)
        XCTAssertEqual(try String(contentsOfFile: original, encoding: .utf8), "trash me")
        XCTAssertFalse(FileManager.default.fileExists(atPath: trashed))
    }

    func testSpotlightFindsBySystemAppName() async throws {
        let files = FileOps(backups: BackupStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("unused-\(UUID())")))
        let result = try await files.search(FileSearchQuery(name: "Calculator", onlyIn: ["/System/Applications"], limit: 10))
        try XCTSkipIf(result.paths.isEmpty, "Spotlight returned nothing for \(result.query); indexing may be off")
        XCTAssertTrue(result.paths.contains("/System/Applications/Calculator.app"), "\(result.paths)")
    }
}
