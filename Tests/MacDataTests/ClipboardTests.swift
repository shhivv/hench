import AppKit
import Foundation
import HostKit
import XCTest
@testable import MacData

/// Asserts every original item, type and byte is back. Lists any type the pasteboard added on its own.
func assertSameClipboard(_ original: ClipboardArchive, _ now: ClipboardArchive, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(now.items.count, original.items.count, "item count", file: file, line: line)
    for (index, (before, after)) in zip(original.items, now.items).enumerated() {
        let afterByType = Dictionary(after.representations.map { ($0.type, $0.data) }, uniquingKeysWith: { a, _ in a })
        for representation in before.representations {
            XCTAssertEqual(afterByType[representation.type], representation.data, "item \(index) \(representation.type)", file: file, line: line)
        }
        let added = Set(afterByType.keys).subtracting(before.representations.map(\.type))
        XCTAssertTrue(added.isEmpty, "item \(index) gained types \(added)", file: file, line: line)
    }
}

final class ClipboardTests: XCTestCase {
    var pasteboard: NSPasteboard!
    var clipboard: Clipboard!
    var directory: URL!

    override func setUpWithError() throws {
        // A private pasteboard: the user's clipboard is never touched by these tests.
        pasteboard = NSPasteboard(name: NSPasteboard.Name("com.thirdhand.test.\(UUID().uuidString)"))
        let pasteboard = self.pasteboard!
        addTeardownBlock { pasteboard.releaseGlobally() }
        directory = try makeTemporaryDirectory(self)
        clipboard = Clipboard(pasteboard: pasteboard, archiveDirectory: directory)
    }

    func fill() {
        let first = NSPasteboardItem()
        first.setString("hello", forType: .string)
        first.setData(Data("{\\rtf1 hello}".utf8), forType: .rtf)
        first.setData(Data([0, 1, 2, 0xFF]), forType: NSPasteboard.PasteboardType("com.thirdhand.test.binary"))
        let second = NSPasteboardItem()
        second.setString("https://example.com/", forType: .URL)
        second.setData(Data(repeating: 0xAB, count: 4096), forType: .png)
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([first, second]))
    }

    func testSnapshotWriteAndRestoreRoundTrip() async throws {
        fill()
        XCTAssertEqual(clipboard.readAccess, .allowed, "named pasteboards never ask")
        let original = try clipboard.snapshot()
        XCTAssertEqual(original.items.count, 2)
        XCTAssertGreaterThan(original.byteCount, 4096)

        let ledger = RecordingLedger()
        let change = try clipboard.writeText("replaced by the host", ledger: ledger)
        XCTAssertEqual(try clipboard.readText(), "replaced by the host")
        let entry = try XCTUnwrap(ledger.entries.first)
        XCTAssertEqual(entry.kind, .clipboardChanged)
        XCTAssertEqual(entry.undo, .restoreClipboard(archive: change.archive))
        XCTAssertTrue(entry.cleanupByDefault)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: change.archive)[.posixPermissions] as? Int, 0o600)
        var saved = try ClipboardArchive.load(from: URL(fileURLWithPath: change.archive))
        saved.replacedBy = nil
        XCTAssertEqual(saved.items, original.items)

        _ = try await DataUndo(clipboard: clipboard).run(entry.undo!)
        assertSameClipboard(original, try clipboard.snapshot())
    }

    func testRestoreLeavesALaterCopyByTheUserAlone() async throws {
        fill()
        let ledger = RecordingLedger()
        try clipboard.writeText("host text", ledger: ledger)
        pasteboard.clearContents()
        pasteboard.setString("the user copied this", forType: .string)
        await assertHostError(.staleState) { try await DataUndo(clipboard: self.clipboard).run(ledger.entries[0].undo!) }
        XCTAssertEqual(try clipboard.readText(), "the user copied this")
    }

    func testAnEmptyClipboardIsRestoredEmpty() throws {
        pasteboard.clearContents()
        let change = try clipboard.writeText("temporary")
        try clipboard.restore(archiveAt: change.archive)
        XCTAssertEqual(try clipboard.snapshot().items.count, 0)
    }
}
