import Foundation
import HostEngine
import HostKit
import XCTest
@testable import HenchLink

/// Notes: what Hench writes and reads, through scripts answered here instead of by the Notes app.
final class NotesOperationsTests: XCTestCase {
    private var registry: OperationRegistry!
    private var notes: FakeNotes!

    /// Notes' side: records each script and answers it.
    final class FakeNotes: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        var answer: @Sendable (String) throws -> JSONValue = { _ in ["x-coredata://n/1", "Groceries", "Notes"] }
        func run(_ script: String) throws -> JSONValue {
            lock.withLock { seen.append(script) }
            return try answer(script)
        }
        var scripts: [String] { lock.withLock { seen } }
    }

    override func setUp() {
        registry = OperationRegistry()
        let notes = FakeNotes()
        self.notes = notes
        NotesOperations.register(registry, scripter: { try notes.run($0) })
    }

    private func context(_ approvals: ApprovalCenter? = nil) -> OperationContext {
        OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                         policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: approvals, approvalTimeout: 5,
                         asksForRisks: approvals != nil)
    }

    private func run(_ name: String, _ args: [String: JSONValue], _ context: OperationContext? = nil) async throws -> JSONValue {
        let operation = try XCTUnwrap(registry.operation(named: name))
        return try await operation.handler(Arguments(args), context ?? self.context()).structured
    }

    // MARK: Writing

    func testANewNoteGoesInTheDefaultFolderWithoutAsking() async throws {
        // Approvals are on: a note asks nothing first, so this finishes without anyone answering.
        let result = try await run(NotesOperations.write, ["title": "Groceries", "text": "- milk\n- eggs"], context(ApprovalCenter()))
        XCTAssertEqual(result["made"]?.boolValue, true)
        XCTAssertEqual(result["title"]?.stringValue, "Groceries")
        let script = try XCTUnwrap(notes.scripts.first)
        XCTAssertTrue(script.contains("set place to default folder of default account"))
        XCTAssertTrue(script.contains("make new note at place with properties {body:v1}"))
        XCTAssertFalse(script.contains("set body of n"))
    }

    func testTheNoteIsTheTitleThenALineEachWithDashLinesAsAList() {
        XCTAssertEqual(NotesOperations.HTML.body("Buy:\n- milk\n- eggs\n\nThat's all", title: "Groceries"),
                       "<div><b>Groceries</b></div><div>Buy:</div><ul><li>milk</li><li>eggs</li></ul><div><br></div><div>That's all</div>")
        XCTAssertEqual(NotesOperations.HTML.body("a <b> & \"c\"", title: nil), "<div>a &lt;b&gt; &amp; &quot;c&quot;</div>")
    }

    func testAddingToANoteKeepsItsTextAndRefusesPicturesAndLocks() async throws {
        let result = try await run(NotesOperations.write, ["note": "Groceries", "text": "- bread", "title": "ignored"])
        XCTAssertEqual(result["added_to"]?.boolValue, true)
        let script = try XCTUnwrap(notes.scripts.first)
        XCTAssertTrue(script.contains("set body of n to (body of n) & v2"))
        XCTAssertTrue(script.contains("if password protected of n then error"))
        XCTAssertTrue(script.contains("if (count of attachments of n) > 0 then error"))
        XCTAssertTrue(script.contains("notes whose name is v1"), "a title finds the note by name")
        XCTAssertFalse(script.contains("ignored"), "no title when adding")
        XCTAssertFalse(script.contains("make new note"))
    }

    func testANewFolderIsMadeWhenTheyHaveNoneByThatName() async throws {
        _ = try await run(NotesOperations.write, ["text": "Pasta: 12 min", "folder": "Recipes"])
        let script = try XCTUnwrap(notes.scripts.first)
        XCTAssertTrue(script.contains("set places to (folders whose name is v2)"))
        XCTAssertTrue(script.contains("make new folder at (default account) with properties {name:v2}"))
    }

    func testNothingToWriteIsRefusedBeforeNotesIsAsked() async throws {
        do {
            _ = try await run(NotesOperations.write, ["text": "   "])
            XCTFail("an empty note was written")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .invalidArguments)
        }
        XCTAssertTrue(notes.scripts.isEmpty)
    }

    // MARK: Reading

    func testASearchGivesTheNewestTwentyOutsideRecentlyDeleted() async throws {
        let base = Date(timeIntervalSince1970: 1_796_378_400)
        let iso = ISO8601DateFormatter()
        notes.answer = { script in
            if script.contains("set theIDs to id of every note") {
                let ids = (0..<25).map { JSONValue.string("x-coredata://n/\($0)") }
                // Note 0 is the oldest, 24 the newest.
                let dates = (0..<25).map { JSONValue.string(iso.string(from: base.addingTimeInterval(Double($0) * 60))) }
                return [.array(ids), .array(dates)]
            }
            return .array([
                ["x-coredata://n/24", "Ski trip", "Notes", .string(iso.string(from: base)), .string(String(repeating: "a", count: 300))],
                ["x-coredata://n/23", "Old ski list", "Recently Deleted", .string(iso.string(from: base)), "gone"],
            ])
        }
        let result = try await run(NotesOperations.read, ["search": "ski"])
        let first = try XCTUnwrap(notes.scripts.first)
        XCTAssertTrue(first.contains("whose (name contains v1 or plaintext contains v1)"))
        let second = try XCTUnwrap(notes.scripts.last)
        XCTAssertTrue(second.contains("\"x-coredata://n/24\", \"x-coredata://n/23\""), "newest first")
        XCTAssertFalse(second.contains("\"x-coredata://n/4\""), "only the newest 20")
        let found = try XCTUnwrap(result["notes"]?.arrayValue)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0]["title"]?.stringValue, "Ski trip")
        XCTAssertEqual(found[0]["text"]?.stringValue?.count, 201, "200 characters and an ellipsis")
    }

    func testNoMatchSaysSo() async throws {
        notes.answer = { _ in [[], []] }
        let result = try await run(NotesOperations.read, ["search": "zebra"])
        XCTAssertEqual(result["notes"]?.arrayValue?.count, 0)
        XCTAssertEqual(notes.scripts.count, 1, "nothing more to ask")
    }

    func testANoteReadsWholeWithPlainLineBreaks() async throws {
        notes.answer = { _ in ["x-coredata://n/1", "Groceries", "Notes", "2026-12-04T10:00:00Z", "Groceries\rmilk\r\neggs"] }
        let result = try await run(NotesOperations.read, ["note": "x-coredata://n/1"])
        XCTAssertTrue(try XCTUnwrap(notes.scripts.first).contains("set n to note id v1"))
        XCTAssertEqual(result["note"]?["text"]?.stringValue, "Groceries\nmilk\neggs")
        XCTAssertEqual(result["note"]?["folder"]?.stringValue, "Notes")
    }

    // MARK: Failures

    func testNotesFailuresSayWhatToDo() {
        let attachments = NotesOperations.explain(HostError(.scriptError, "Attachments", details: ["number": 6502]))
        XCTAssertTrue(attachments.message.contains("Make a new note instead"))
        XCTAssertEqual(NotesOperations.explain(HostError(.scriptError, "No such note", details: ["number": 6501])).code, .notFound)
        XCTAssertEqual(NotesOperations.explain(HostError(.scriptError, "Not allowed", details: ["number": -1743])).code, .consentRequired)
        XCTAssertEqual(NotesOperations.explain(HostError(.timeout, "slow")).code, .timeout)
    }
}
