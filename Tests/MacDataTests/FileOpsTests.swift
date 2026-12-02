import Foundation
import HostKit
import XCTest
@testable import MacData

final class FileOpsTests: XCTestCase {
    var directory: URL!
    var ledger: RecordingLedger!
    var files: FileOps!
    let undo = DataUndo()

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory(self)
        ledger = RecordingLedger()
        files = FileOps(backups: BackupStore(root: directory.appendingPathComponent("backups")), ledger: ledger)
    }

    /// The canonical folder plus `name`, without resolving `name` itself (it may be a symlink under test).
    func path(_ name: String) -> String { PathResolver.canonical(directory.path) + "/" + name }

    func undoAll() async throws {
        for entry in ledger.entries.reversed() { _ = try await undo.run(try XCTUnwrap(entry.undo)) }
    }

    func testWriteModifyAndRestoreGivesBackTheOriginalBytes() async throws {
        let original = Data([0, 1, 2, 0xFF, 0xFE]) + Data("original\n".utf8)
        let created = try files.write(path("a.bin"), data: original)
        XCTAssertEqual(created.change, "created")
        let modified = try files.write(path("a.bin"), text: "changed")
        XCTAssertEqual(modified.change, "modified")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(modified.backup))), original)

        let entries = ledger.entries
        XCTAssertEqual(entries.map(\.kind), [.fileCreated, .fileModified])
        XCTAssertEqual(entries[0].undo, .deleteFile(path: path("a.bin")))
        XCTAssertEqual(entries[1].undo, .restoreFile(path: path("a.bin"), backup: modified.backup!))
        XCTAssertFalse(entries.contains { $0.cleanupByDefault }, "files a task wrote are kept by default")

        _ = try await undo.run(entries[1].undo!)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path("a.bin"))), original)
        _ = try await undo.run(entries[0].undo!)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("a.bin")))
    }

    func testRestoreRefusesWhenTheFileChangedAfterTheHostWroteIt() async throws {
        try files.write(path("notes.txt"), text: "v1")
        let change = try files.write(path("notes.txt"), text: "v2 by host")
        try Data("v3 by the user".utf8).write(to: URL(fileURLWithPath: path("notes.txt")))
        do {
            _ = try await undo.run(.restoreFile(path: path("notes.txt"), backup: change.backup!))
            XCTFail("expected stale_state")
        } catch {
            XCTAssertEqual((error as? HostError)?.code, .staleState)
        }
        XCTAssertEqual(try String(contentsOfFile: path("notes.txt"), encoding: .utf8), "v3 by the user")
    }

    func testOverwriteKeepsPermissions() throws {
        try files.write(path("script.sh"), text: "echo 1")
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: path("script.sh"))
        try files.write(path("script.sh"), text: "echo 2")
        XCTAssertEqual(try files.stat(path("script.sh")).permissions, "0750")
    }

    func testAppendBacksUpFirst() async throws {
        try files.write(path("log.txt"), text: "one\n")
        let appended = try files.append(path("log.txt"), text: "two\n")
        XCTAssertEqual(try String(contentsOfFile: path("log.txt"), encoding: .utf8), "one\ntwo\n")
        XCTAssertEqual(ledger.entries.last?.undo, .restoreFile(path: path("log.txt"), backup: appended.backup!))
        _ = try await undo.run(ledger.entries.last!.undo!)
        XCTAssertEqual(try String(contentsOfFile: path("log.txt"), encoding: .utf8), "one\n")
    }

    func testCreatedFoldersAreRecordedOutermostFirstAndRemovedOnlyWhenEmpty() async throws {
        let change = try files.write(path("x/y/z.txt"), text: "deep", createDirectories: true)
        XCTAssertEqual(change.createdDirectories, [path("x"), path("x/y")])
        XCTAssertEqual(ledger.entries.map(\.kind), [.directoryCreated, .directoryCreated, .fileCreated])
        XCTAssertHostError(.notFound) { try files.write(path("missing/file.txt"), text: "no") }

        try "user file".write(toFile: path("x/user.txt"), atomically: true, encoding: .utf8)
        var outcomes: [DataUndo.Outcome] = []
        for entry in ledger.entries.reversed() { outcomes.append(try await undo.run(entry.undo!)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("x/y")))
        XCTAssertEqual(outcomes.last?.done, false, "a folder the user put something in stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path("x/user.txt")))
    }

    func testMoveOverAnExistingFileUndoesInOrder() async throws {
        try "A".write(toFile: path("a.txt"), atomically: true, encoding: .utf8)
        try "B".write(toFile: path("b.txt"), atomically: true, encoding: .utf8)
        XCTAssertHostError(.invalidArguments) { try files.move(path("a.txt"), to: path("b.txt")) }
        let moved = try files.move(path("a.txt"), to: path("b.txt"), overwrite: true)
        XCTAssertNotNil(moved.backup)
        XCTAssertEqual(ledger.entries.map(\.kind), [.fileModified, .fileMoved])
        XCTAssertEqual(ledger.entries[1].undo, .moveFile(from: path("b.txt"), to: path("a.txt")))
        try await undoAll()
        XCTAssertEqual(try String(contentsOfFile: path("a.txt"), encoding: .utf8), "A")
        XCTAssertEqual(try String(contentsOfFile: path("b.txt"), encoding: .utf8), "B")
    }

    func testMovingBackRefusesToReplaceSomethingNew() async throws {
        try "A".write(toFile: path("a.txt"), atomically: true, encoding: .utf8)
        try files.move(path("a.txt"), to: path("moved.txt"))
        try "new".write(toFile: path("a.txt"), atomically: true, encoding: .utf8)
        await assertHostError(.staleState) { try await self.undo.run(self.ledger.entries[0].undo!) }
    }

    func testCopyIsRecordedAsCreated() async throws {
        try files.write(path("src.txt"), text: "copy me")
        try files.copy(path("src.txt"), to: path("dst.txt"))
        XCTAssertEqual(ledger.entries.last?.undo, .deleteFile(path: path("dst.txt")))
        XCTAssertEqual(try files.readText(path("dst.txt")).text, "copy me")
        _ = try await undo.run(ledger.entries.last!.undo!)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path("dst.txt")))
    }

    func testReadsRespectLimitsAndCharacterBoundaries() throws {
        try files.write(path("t.txt"), text: "héllo")
        let cut = try files.readText(path("t.txt"), limit: 2)
        XCTAssertEqual(cut.text, "h", "the cut fell inside é and was trimmed back")
        XCTAssertTrue(cut.truncated)
        XCTAssertFalse(cut.lossy)
        XCTAssertEqual(cut.size, 6)
        let bytes = try files.readData(path("t.txt"), offset: 3, limit: 10)
        XCTAssertEqual(bytes.data, Data("llo".utf8))
        XCTAssertFalse(bytes.truncated)
        try Data([0x66, 0xFF, 0x67]).write(to: URL(fileURLWithPath: path("bad.txt")))
        XCTAssertTrue(try files.readText(path("bad.txt")).lossy)
        XCTAssertHostError(.notFound) { try files.readText(path("nope.txt")) }
        XCTAssertHostError(.invalidArguments) { try files.readText(directory.path) }
    }

    func testListAndStat() throws {
        try files.write(path("visible.txt"), text: "1")
        try files.write(path(".hidden"), text: "2")
        try files.createDirectory(path("sub"))
        try files.write(path("sub/inner.txt"), text: "3")
        try FileManager.default.createSymbolicLink(atPath: path("link"), withDestinationPath: path("visible.txt"))

        let top = try files.list(directory.path)
        XCTAssertEqual(Set(top.entries.map(\.name)), ["visible.txt", "sub", "link"])
        XCTAssertTrue(try files.list(directory.path, includeHidden: true).entries.contains { $0.name == ".hidden" })
        XCTAssertTrue(try files.list(directory.path, recursive: true).entries.contains { $0.name == "inner.txt" })
        XCTAssertTrue(try files.list(directory.path, recursive: true, limit: 1).truncated)

        let link = try files.stat(path("link"))
        XCTAssertEqual(link.type, "symlink")
        XCTAssertEqual(link.symlinkTarget, path("visible.txt"))
        let file = try files.stat(path("visible.txt"))
        XCTAssertEqual(file.type, "file")
        XCTAssertEqual(file.size, 1)
        XCTAssertEqual(try files.stat(path("missing")).exists, false)
    }

    func testWritingThroughASymlinkChangesItsTarget() throws {
        try files.write(path("real.txt"), text: "before")
        try FileManager.default.createSymbolicLink(atPath: path("alias.txt"), withDestinationPath: path("real.txt"))
        let change = try files.write(path("alias.txt"), text: "after")
        XCTAssertEqual(change.path, path("real.txt"))
        XCTAssertEqual(FileOps.type(of: path("alias.txt")), "symlink")
        XCTAssertEqual(try String(contentsOfFile: path("real.txt"), encoding: .utf8), "after")
    }

    func testProtectedLocationsAndTheBackupsAreRefused() throws {
        XCTAssertHostError(.policyDenied) { try files.write("~/Library/Keychains/thirdhand-test", text: "x") }
        XCTAssertHostError(.policyDenied) { try files.readText("/Library/Application Support/com.apple.TCC/TCC.db") }
        XCTAssertHostError(.policyDenied) { try files.write("/System/Library/thirdhand-test", text: "x") }
        try files.write(path("a.txt"), text: "1")
        let backup = try XCTUnwrap(try files.write(path("a.txt"), text: "2").backup)
        XCTAssertHostError(.policyDenied) { try files.write(backup, text: "tampered") }
        XCTAssertNoThrow(try files.readText(backup))
    }

    func testSpotlightQueriesQuoteCallerText() throws {
        let query = FileSearchQuery(name: "re\"port*", content: "a\\b")
        XCTAssertEqual(try query.spotlightQuery(),
                       #"kMDItemFSName == "*re\"port\**"cd && kMDItemTextContent == "*a\\b*"cd"#)
        XCTAssertEqual(try FileSearchQuery(rawQuery: "kMDItemKind == \"PDF\"").spotlightQuery(), "(kMDItemKind == \"PDF\")")
        XCTAssertHostError(.invalidArguments) { try FileSearchQuery().spotlightQuery() }
    }

    func testStandardBackupStoreNamesAreSafe() {
        let store = BackupStore.standard(task: "../evil/task 1")
        XCTAssertEqual(store.root.deletingLastPathComponent().path, BackupStore.defaultParent.path)
        XCTAssertEqual(store.root.lastPathComponent, ".._evil_task_1")
        XCTAssertEqual(BackupStore.standard(task: "..").root.lastPathComponent, "task")
    }
}
