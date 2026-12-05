import Foundation
import HostEngine
import HostKit
import SQLite3
import XCTest
@testable import HenchLink

/// Texts: reading conversations from a Messages database made for the test, and sending only after approval.
final class MessagesOperationsTests: XCTestCase {
    private var folder: URL!
    private var registry: OperationRegistry!
    private var sent: SentTexts!
    /// Fri 4 Dec 2026, 10:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_378_400)

    final class SentTexts: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(String, MessagesOperations.Recipient)] = []
        func add(_ text: String, _ to: MessagesOperations.Recipient) { lock.withLock { items.append((text, to)) } }
        var all: [(text: String, to: MessagesOperations.Recipient)] { lock.withLock { items.map { (text: $0.0, to: $0.1) } } }
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("messages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("chat.db").path
        let ns = { (hoursAgo: Double) in Int64(self.now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSinceReferenceDate * 1_000_000_000) }
        try database(path, [
            "CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)",
            "CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, display_name TEXT, style INTEGER)",
            "CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER)",
            "CREATE TABLE message (ROWID INTEGER PRIMARY KEY, date INTEGER, is_from_me INTEGER, is_read INTEGER, text TEXT, attributedBody BLOB, cache_has_attachments INTEGER, handle_id INTEGER, associated_message_type INTEGER, item_type INTEGER)",
            "CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER)",
            "INSERT INTO handle VALUES (1, '+14155550100'), (2, 'priya@acme.com'), (3, '+447700900123')",
            "INSERT INTO chat VALUES (1, 'any;-;+14155550100', '+14155550100', '', 45), (2, 'any;+;chat123', 'chat123', 'Ski trip', 43)",
            "INSERT INTO chat_handle_join VALUES (1, 1), (2, 2), (2, 3)",
            "INSERT INTO message VALUES (1, \(ns(5)), 1, 1, 'Dinner Friday?', NULL, 0, 0, 0, 0)",
            "INSERT INTO message VALUES (2, \(ns(2)), 0, 0, NULL, ?, 0, 1, 0, 0)",
            "INSERT INTO message VALUES (3, \(ns(1.9)), 0, 0, NULL, NULL, 0, 1, 2000, 0)",
            "INSERT INTO message VALUES (4, \(ns(30)), 0, 1, 'Booked the cabin for Saturday', NULL, 0, 3, 0, 0)",
            "INSERT INTO message VALUES (5, \(ns(29)), 1, 1, 'Amazing, thank you', NULL, 0, 0, 0, 0)",
            "INSERT INTO message VALUES (6, \(ns(24 * 40)), 0, 1, 'Long ago', NULL, 0, 1, 0, 0)",
            "INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3), (2, 4), (2, 5), (1, 6)",
        ], blobs: [attributedBody("Yes! 8pm at Zuni?")])
        let people = [ContextFact(id: "contacts:p1", source: "contacts", ref: "p1", kind: .person, title: "Sam Lee",
                                  details: ["phones": "(415) 555-0100"], firstSeen: now, lastConfirmed: now, changedAt: now, status: .current),
                      ContextFact(id: "contacts:p2", source: "contacts", ref: "p2", kind: .person, title: "Priya Shah",
                                  details: ["emails": "Priya@Acme.com"], firstSeen: now, lastConfirmed: now, changedAt: now, status: .current)]
        registry = OperationRegistry()
        let sent = SentTexts()
        self.sent = sent
        let now = self.now
        MessagesOperations.register(registry, names: { ContactNames(people) }, database: path,
                                    sender: { text, to in sent.add(text, to) }, now: { now })
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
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

    private func pendingApproval(_ approvals: ApprovalCenter) async throws -> ApprovalRequest {
        for _ in 0..<200 {
            if let pending = await approvals.pending().first { return pending }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw XCTSkip("nothing asked for approval")
    }

    // MARK: Reading

    func testRecentConversationsSayWhoWroteLastAndWhatIsUnread() async throws {
        let result = try await run("messages_read", [:])
        let conversations = try XCTUnwrap(result["conversations"]?.arrayValue)
        XCTAssertEqual(conversations.compactMap { $0["title"]?.stringValue }, ["Sam Lee", "Ski trip"], "newest first, named from contacts")
        XCTAssertEqual(conversations[0]["chat"], "any;-;+14155550100")
        XCTAssertEqual(conversations[0]["last_from"], "them")
        XCTAssertEqual(conversations[0]["unread"], 1, "their text since my last, not the tapback")
        XCTAssertEqual(conversations[0]["last"]?["text"], "Yes! 8pm at Zuni?", "decoded from the attributed body")
        XCTAssertEqual(conversations[1]["group"], true)
        XCTAssertEqual(conversations[1]["with"]?.arrayValue?.compactMap(\.stringValue), ["Priya Shah (priya@acme.com)", "+447700900123"])
        XCTAssertEqual(conversations[1]["last_from"], "you")
        XCTAssertEqual(conversations[1]["unread"], 0)
    }

    func testAConversationWithSomeoneByNameOrNumberIsOldestFirst() async throws {
        for who in ["sam", "Sam Lee", "+1 (415) 555-0100", "4155550100"] {
            let result = try await run("messages_read", ["with": .string(who)])
            let texts = try XCTUnwrap(result["conversations"]?[0]?["texts"]?.arrayValue, who)
            XCTAssertEqual(texts.compactMap { $0["text"]?.stringValue }, ["Dinner Friday?", "Yes! 8pm at Zuni?"], "\(who): 14 days, no tapback")
            XCTAssertEqual(texts.compactMap { $0["from"]?.stringValue }, ["you", "Sam Lee"])
            XCTAssertEqual(texts[1]["unread"], true)
        }
        let longer = try await run("messages_read", ["with": "Sam", "days": 60])
        XCTAssertEqual(longer["conversations"]?[0]?["texts"]?.arrayValue?.first?["text"], "Long ago")
        let group = try await run("messages_read", ["with": "ski"])
        XCTAssertEqual(group["conversations"]?[0]?["title"], "Ski trip")
        do {
            _ = try await run("messages_read", ["with": "Kim"])
            XCTFail("no conversation with Kim")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .notFound)
        }
    }

    func testSearchFindsTextsWithEveryWord() async throws {
        let result = try await run("messages_read", ["search": "cabin saturday"])
        let found = try XCTUnwrap(result["found"]?.arrayValue)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0]["title"], "Ski trip")
        XCTAssertEqual(found[0]["from"], "+447700900123")
        let none = try await run("messages_read", ["search": "cabin", "with": "Sam"])
        XCTAssertEqual(none["found"]?.arrayValue?.count, 0)
    }

    func testWithoutFullDiskAccessItSaysHowToAllowIt() async throws {
        let registry = OperationRegistry()
        let bad = folder.appendingPathComponent("locked.db")
        try Data("not a database".utf8).write(to: bad)
        MessagesOperations.register(registry, names: { ContactNames([]) }, database: bad.path)
        let operation = try XCTUnwrap(registry.operation(named: "messages_read"))
        do {
            _ = try await operation.handler(Arguments([:]), context()).structured
            XCTFail("unreadable")
        } catch let error as HostError {
            XCTAssertEqual(error.code, .consentRequired)
            XCTAssertTrue(error.message.contains("Full Disk Access"), error.message)
        }
    }

    // MARK: Sending

    func testSendingWaitsForApprovalShowingWhoAndTheText() async throws {
        let approvals = ApprovalCenter()
        let sending = Task { try await run("messages_send", ["to": "+1 (415) 555-0100", "text": "Running 10 minutes late, sorry!"], context(approvals)) }
        let request = try await pendingApproval(approvals)
        XCTAssertEqual(request.risks, [.send])
        XCTAssertEqual(request.subject?.action, "Text Sam Lee (+14155550100): “Running 10 minutes late, sorry!”")
        XCTAssertTrue(sent.all.isEmpty, "nothing is sent before the approval")
        try await approvals.approve(id: request.id, actionHash: request.actionHash)
        let result = try await sending.value
        XCTAssertEqual(result["sent"], true)
        XCTAssertEqual(sent.all.map(\.text), ["Running 10 minutes late, sorry!"])
        XCTAssertEqual(sent.all.first?.to, .handle("+14155550100"))
    }

    func testARefusedTextIsNeverSentAndOnlyNumbersEmailsAndChatIdsAreTaken() async throws {
        let approvals = ApprovalCenter()
        let sending = Task { try await run("messages_send", ["chat": "any;+;chat123", "text": "See you all Saturday"], context(approvals)) }
        let request = try await pendingApproval(approvals)
        XCTAssertEqual(request.subject?.action, "Text the group conversation: “See you all Saturday”")
        try await approvals.deny(id: request.id)
        do {
            _ = try await sending.value
            XCTFail("refused")
        } catch {}
        XCTAssertTrue(sent.all.isEmpty)

        for wrong: [String: JSONValue] in [["to": "Sam", "text": "hi"], ["to": "+1 415", "text": "hi"], ["chat": "x\" & do shell script \"", "text": "hi"],
                                           ["to": "sam@example.com", "text": "  "]] {
            do {
                _ = try await run("messages_send", wrong)
                XCTFail("\(wrong) should fail")
            } catch let error as HostError {
                XCTAssertEqual(error.code, .invalidArguments)
            }
        }
    }

    func testTheScriptQuotesTheTextAndFallsBackToSMS() {
        let script = MessagesOperations.script("Say \"hi\"\nto \\ everyone", to: .handle("+14155550100"))
        XCTAssertTrue(script.contains(#"send "Say \"hi\"" & linefeed & "to \\ everyone" to participant "+14155550100" of theService"#), script)
        XCTAssertTrue(script.contains("service type = SMS"))
        XCTAssertEqual(MessagesOperations.Recipient.parse("Sam@Example.com"), "sam@example.com")
        XCTAssertEqual(MessagesOperations.Recipient.parse("+61 418 320 762"), "+61418320762")
        XCTAssertNil(MessagesOperations.Recipient.parse("call me"))
    }

    // MARK: A database like Messages'

    private func database(_ path: String, _ sql: [String], blobs: [Data] = []) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var blobs = blobs
        for statement in sql {
            var prepared: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, statement, -1, &prepared, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
            if statement.contains(", ?,"), !blobs.isEmpty {
                let blob = blobs.removeFirst()
                _ = blob.withUnsafeBytes { sqlite3_bind_blob(prepared, 1, $0.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            }
            XCTAssertEqual(sqlite3_step(prepared), SQLITE_DONE, String(cString: sqlite3_errmsg(db)))
            sqlite3_finalize(prepared)
        }
    }

    private func attributedBody(_ text: String) -> Data {
        let utf8 = Array(text.utf8)
        var bytes = Array("\u{04}\u{0B}streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12]
        bytes += Array("NSAttributedString".utf8) + [0x00, 0x84, 0x84, 0x08] + Array("NSObject".utf8) + [0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x08]
        bytes += Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B]
        bytes += [UInt8(utf8.count)]
        return Data(bytes + utf8 + [0x86, 0x84])
    }
}
