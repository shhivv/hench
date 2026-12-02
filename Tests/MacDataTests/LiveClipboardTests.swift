import AppKit
import Foundation
import HostKit
import XCTest
@testable import MacData

/// The user's real clipboard, changed and put back exactly. Opt in with THIRDHAND_LIVE=1.
final class LiveClipboardTests: XCTestCase {
    func testGeneralClipboardRoundTripIsExactForEveryType() async throws {
        try XCTSkipUnless(liveTestsEnabled, "Set THIRDHAND_LIVE=1 to run live tests")
        let directory = try makeTemporaryDirectory(self)
        let clipboard = Clipboard(pasteboard: .general, archiveDirectory: directory)
        try XCTSkipUnless(clipboard.readAccess == .allowed, "Reading the clipboard would ask the user (access: \(clipboard.readAccess.rawValue))")

        let original = try clipboard.snapshot()
        // Whatever happens below, the user's clipboard ends as it was.
        let restoredFlag = RestoredFlag()
        addTeardownBlock { if !restoredFlag.value { try? clipboard.restore(original) } }
        // Types and sizes only; the contents are the user's.
        print("[live] clipboard held \(original.items.count) items, \(original.byteCount) bytes, types \(original.items.map { $0.representations.map(\.type) })")

        let ledger = RecordingLedger()
        let text = "Third Hand live clipboard test \(UUID().uuidString)"
        try clipboard.writeText(text, ledger: ledger)
        XCTAssertEqual(try clipboard.readText(), text)

        // Other live tests on this Mac may touch the clipboard at the same time: retry a refused undo briefly,
        // then fall back to the snapshot so the user's clipboard is put back regardless.
        let undo = DataUndo(clipboard: clipboard)
        let deadline = Date().addingTimeInterval(3)
        var undone = false
        while !undone && Date() < deadline {
            do {
                _ = try await undo.run(try XCTUnwrap(ledger.entries.first?.undo))
                undone = true
            } catch let error as HostError where error.code == .staleState {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        if !undone { try clipboard.restore(original) }
        restoredFlag.value = true
        assertSameClipboard(original, try clipboard.snapshot())
        XCTAssertTrue(undone, "the undo kept refusing because the clipboard kept changing; restored from the snapshot")
    }
}

private final class RestoredFlag: @unchecked Sendable {
    var value = false
}
