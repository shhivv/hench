import Foundation
import SQLite3
import XCTest
@testable import HenchLink

final class ActivityCollectorsTests: XCTestCase {
    var folder: URL!
    /// Fri 4 Dec 2026, 10:00 UTC.
    let now = Date(timeIntervalSince1970: 1_796_378_400)

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Makes a database at `path` by running `sql`, with `blobs` bound in order to the `?` of statements that have one.
    func database(_ path: String, _ sql: [String], blobs: [Data] = []) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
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

    /// An archived NSAttributedString as Messages keeps it, around `text`.
    func attributedBody(_ text: String) -> Data {
        let utf8 = Array(text.utf8)
        var bytes = Array("\u{04}\u{0B}streamtyped".utf8) + [0x81, 0xE8, 0x03, 0x84, 0x01, 0x40, 0x84, 0x84, 0x84, 0x12]
        bytes += Array("NSAttributedString".utf8) + [0x00, 0x84, 0x84, 0x08] + Array("NSObject".utf8) + [0x00, 0x85, 0x92, 0x84, 0x84, 0x84, 0x08]
        bytes += Array("NSString".utf8) + [0x01, 0x94, 0x84, 0x01, 0x2B]
        bytes += utf8.count < 0x80 ? [UInt8(utf8.count)] : [0x81, UInt8(utf8.count & 0xFF), UInt8(utf8.count >> 8)]
        return Data(bytes + utf8 + [0x86, 0x84])
    }

    func testTextsComeFromMessagesWithTheirContactsNames() async throws {
        let path = folder.appendingPathComponent("chat.db").path
        let ns = { (hoursAgo: Double) in Int64(self.now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSinceReferenceDate * 1_000_000_000) }
        try database(path, [
            "CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT)",
            "CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, chat_identifier TEXT, display_name TEXT, style INTEGER)",
            "CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER)",
            "CREATE TABLE message (ROWID INTEGER PRIMARY KEY, date INTEGER, is_from_me INTEGER, text TEXT, attributedBody BLOB, cache_has_attachments INTEGER, handle_id INTEGER, associated_message_type INTEGER, item_type INTEGER)",
            "CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER)",
            "INSERT INTO handle VALUES (1, '+14155550100'), (2, 'priya@acme.com'), (3, '+447700900123')",
            "INSERT INTO chat VALUES (1, '+14155550100', '', 45), (2, 'chat123', 'Ski trip', 43), (3, 'old', '', 45)",
            "INSERT INTO chat_handle_join VALUES (1, 1), (2, 2), (2, 3), (3, 3)",
            "INSERT INTO message VALUES (1, \(ns(5)), 1, 'Dinner Friday?', NULL, 0, 0, 0, 0)",
            "INSERT INTO message VALUES (2, \(ns(2)), 0, NULL, ?, 0, 1, 0, 0)",
            "INSERT INTO message VALUES (3, \(ns(1.9)), 0, NULL, NULL, 0, 1, 2000, 0)",
            "INSERT INTO message VALUES (4, \(ns(30)), 0, 'Booked the cabin', NULL, 0, 3, 0, 0)",
            "INSERT INTO message VALUES (5, \(ns(29)), 1, '', NULL, 1, 0, 0, 0)",
            "INSERT INTO message VALUES (6, \(ns(24 * 40)), 0, 'Long ago', NULL, 0, 3, 0, 0)",
            "INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3), (2, 4), (2, 5), (3, 6)",
        ], blobs: [attributedBody("Yes! 8pm at Zuni?")])
        let people = [ContextFact(id: "contacts:p1", source: "contacts", ref: "p1", kind: .person, title: "Sam Lee",
                                  details: ["phones": "(415) 555-0100"], firstSeen: now, lastConfirmed: now, changedAt: now, status: .current),
                      ContextFact(id: "contacts:p2", source: "contacts", ref: "p2", kind: .person, title: "Priya Shah",
                                  details: ["emails": "Priya@Acme.com"], firstSeen: now, lastConfirmed: now, changedAt: now, status: .current)]
        let collector = MessagesCollector(path: path, names: { ContactNames(people) })
        let collected = await collector.collect(now: now)
        let result = try XCTUnwrap(collected)
        XCTAssertEqual(result.observed.map(\.title), ["Sam Lee", "Ski trip"], "newest first; nothing older than 30 days")
        let sam = result.observed[0]
        XCTAssertEqual(sam.details["last_from"], "them")
        XCTAssertEqual(sam.details["recent"], "You: Dinner Friday? | Them: Yes! 8pm at Zuni?", "decoded, and no tapback")
        XCTAssertEqual(sam.start, now.addingTimeInterval(-2 * 3600))
        let trip = result.observed[1]
        XCTAssertEqual(trip.details["with"], "Priya Shah, +447700900123")
        XCTAssertEqual(trip.details["recent"], "+447700900123: Booked the cabin | You: (attachment)")
        XCTAssertEqual(trip.details["last_from"], "you")

        let missing = MessagesCollector(path: folder.appendingPathComponent("none.db").path, names: { ContactNames([]) })
        let none = await missing.collect(now: now)
        XCTAssertEqual(none?.observed.count, 0, "Messages isn't used here: nothing, but no permission missing")
        try Data("not a database".utf8).write(to: folder.appendingPathComponent("bad.db"))
        let unreadable = await MessagesCollector(path: folder.appendingPathComponent("bad.db").path, names: { ContactNames([]) }).collect(now: now)
        XCTAssertNil(unreadable, "can't be read: Hench says it can't see it yet")
    }

    func testLongTextsInAttributedBodies() {
        let long = String(repeating: "word ", count: 60).trimmingCharacters(in: .whitespaces)
        XCTAssertEqual(MessagesCollector.attributedBodyText(attributedBody(long)), long)
        XCTAssertNil(MessagesCollector.attributedBodyText(Data("nothing here".utf8)))
    }

    func testMailComesFromInboxesAndSentMail() async throws {
        let mail = folder.appendingPathComponent("Mail")
        let path = mail.appendingPathComponent("V10/MailData/Envelope Index").path
        try FileManager.default.createDirectory(at: mail.appendingPathComponent("V9"), withIntermediateDirectories: true)
        let at = { (hoursAgo: Double) in Int64(self.now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970) }
        try database(path, [
            "CREATE TABLE addresses (ROWID INTEGER PRIMARY KEY, address TEXT, comment TEXT)",
            "CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY, subject TEXT)",
            "CREATE TABLE mailboxes (ROWID INTEGER PRIMARY KEY, url TEXT)",
            "CREATE TABLE summaries (ROWID INTEGER PRIMARY KEY, summary TEXT)",
            "CREATE TABLE recipients (ROWID INTEGER PRIMARY KEY, message INTEGER, address INTEGER, type INTEGER)",
            "CREATE TABLE messages (ROWID INTEGER PRIMARY KEY, date_received INTEGER, read INTEGER, flagged INTEGER, deleted INTEGER, sender INTEGER, subject INTEGER, mailbox INTEGER, summary INTEGER)",
            "INSERT INTO addresses VALUES (1, 'sam@example.com', 'Sam Lee'), (2, 'priya@acme.com', 'Priya Shah'), (3, 'me@example.com', '')",
            "INSERT INTO subjects VALUES (1, 'Dinner Friday'), (2, 'Contract'), (3, 'Old newsletter'), (4, 'Spam')",
            "INSERT INTO mailboxes VALUES (1, 'imap://me%40example.com@imap.example.com/INBOX'), (2, 'ews://abc/Sent%20Items'), (3, 'imap://x/Archive')",
            "INSERT INTO summaries VALUES (1, 'Are we still on for 8?\nSam')",
            "INSERT INTO messages VALUES (1, \(at(2)), 0, 1, 0, 1, 1, 1, 1)",
            "INSERT INTO messages VALUES (2, \(at(3)), 1, 0, 0, 3, 2, 2, NULL)",
            "INSERT INTO messages VALUES (3, \(at(4)), 0, 0, 0, 1, 3, 3, NULL)",
            "INSERT INTO messages VALUES (4, \(at(5)), 0, 0, 1, 1, 4, 1, NULL)",
            "INSERT INTO messages VALUES (5, \(at(24 * 20)), 0, 0, 0, 1, 3, 1, NULL)",
            "INSERT INTO recipients VALUES (1, 2, 2, 0)",
        ])
        let collected = await MailCollector(folder: mail.path).collect(now: now)
        let result = try XCTUnwrap(collected)
        XCTAssertEqual(result.observed.map(\.title), ["Dinner Friday", "Contract"], "inbox and sent; not archived, deleted or old mail")
        XCTAssertEqual(result.observed[0].details["from"], "Sam Lee <sam@example.com>")
        XCTAssertEqual(result.observed[0].details["read"], "no")
        XCTAssertEqual(result.observed[0].details["flagged"], "yes")
        XCTAssertEqual(result.observed[0].details["summary"], "Are we still on for 8? Sam")
        XCTAssertEqual(result.observed[1].details["mailbox"], "sent")
        XCTAssertEqual(result.observed[1].details["to"], "Priya Shah")

        let unused = await MailCollector(folder: folder.appendingPathComponent("NoMail").path).collect(now: now)
        XCTAssertEqual(unused?.observed.count, 0)
    }

    func testNotesNeedFullDiskAccess() async throws {
        let path = folder.appendingPathComponent("NoteStore.sqlite").path
        let modified = now.addingTimeInterval(-3600).timeIntervalSinceReferenceDate
        try database(path, [
            "CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER PRIMARY KEY, ZTITLE1 TEXT, ZTITLE2 TEXT, ZSNIPPET TEXT, ZMODIFICATIONDATE1 REAL, ZFOLDER INTEGER, ZMARKEDFORDELETION INTEGER)",
            "INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (1, NULL, 'Travel', NULL, NULL, NULL, 0)",
            "INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (2, NULL, 'Recently Deleted', NULL, NULL, NULL, 0)",
            "INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (3, 'NYC packing list', NULL, 'Passport, charger', \(modified), 1, 0)",
            "INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (4, 'Old idea', NULL, '', \(modified), 2, 0)",
            "INSERT INTO ZICCLOUDSYNCINGOBJECT VALUES (5, 'Gone', NULL, '', \(modified), 1, 1)",
        ])
        let notAllowed = await NotesCollector(path: path, allowed: { false }).collect(now: now)
        XCTAssertNil(notAllowed)
        let collected = await NotesCollector(path: path, allowed: { true }).collect(now: now)
        let result = try XCTUnwrap(collected)
        XCTAssertEqual(result.observed.map(\.title), ["NYC packing list"])
        XCTAssertEqual(result.observed[0].details["folder"], "Travel")
        XCTAssertEqual(result.observed[0].details["snippet"], "Passport, charger")
    }

    func testBrowsingComesFromEveryChromiumProfile() async throws {
        let support = folder.appendingPathComponent("Library/Application Support")
        let chromeTime = { (hoursAgo: Double) in Int64((self.now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 + 11_644_473_600) * 1_000_000) }
        try database(support.appendingPathComponent("Google/Chrome/Default/History").path, [
            "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER)",
            "INSERT INTO urls VALUES (1, 'https://www.google.com/travel/flights?q=SYD+to+NYC#x', 'Flights from Sydney to New York', 3, \(chromeTime(1)), 0)",
            "INSERT INTO urls VALUES (2, 'http://localhost:3000/', 'Dev', 9, \(chromeTime(1)), 0)",
            "INSERT INTO urls VALUES (3, 'https://old.example.com/', 'Old', 1, \(chromeTime(24 * 5)), 0)",
        ])
        try database(support.appendingPathComponent("Arc/User Data/Profile 1/History").path, [
            "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER)",
            "INSERT INTO urls VALUES (1, 'https://vercel.com/domains/hench', '', 2, \(chromeTime(0.5)))",
            "INSERT INTO urls VALUES (2, 'https://www.google.com/travel/flights?q=SYD+to+NYC', 'Flights (older)', 1, \(chromeTime(3)))",
        ])
        let collected = await BrowsingCollector(home: folder.path).collect(now: now)
        let result = try XCTUnwrap(collected)
        XCTAssertEqual(result.observed.map(\.title), ["vercel.com", "Flights from Sydney to New York"], "newest visit of each page; no localhost")
        XCTAssertEqual(result.observed[0].details["browser"], "Arc")
        XCTAssertEqual(result.observed[1].ref, "https://www.google.com/travel/flights?q=SYD+to+NYC")
        XCTAssertEqual(result.observed[1].details["site"], "google.com")
        XCTAssertEqual(result.observed[1].start!.timeIntervalSince1970, now.addingTimeInterval(-3600).timeIntervalSince1970, accuracy: 0.01)
    }

    func testAQuietSourceForgetsWhatFellOutOfItsWindow() {
        let store = ContextStore(directory: folder.appendingPathComponent("store"))
        let scope = ContextScope(kinds: [.page], quiet: true)
        store.reconcile(source: "browsing", scope: scope, observed: [ContextObservation(ref: "https://a.com/", kind: .page, title: "A", start: now)], now: now)
        store.reconcile(source: "browsing", scope: scope, observed: [], now: now.addingTimeInterval(60))
        XCTAssertNil(store.fact("browsing:https://a.com/"))
        XCTAssertEqual(store.changes(since: .distantPast), [])
    }

    func testWhatsGoingOnShowsTextsMailBrowsingAndNotes() throws {
        func fact(_ kind: ContextKind, _ title: String, _ hoursAgo: Double, _ details: [String: String]) -> ContextFact {
            ContextFact(id: "\(kind):\(title)", source: "s", ref: title, kind: kind, title: title, details: details,
                        start: now.addingTimeInterval(-hoursAgo * 3600), firstSeen: now, lastConfirmed: now, changedAt: now, status: .current)
        }
        let facts = [
            fact(.conversation, "Sam Lee", 2, ["last_from": "them", "recent": "You: Dinner Friday? | Them: Yes! 8pm at Zuni?"]),
            fact(.conversation, "Mum", 20, ["last_from": "you", "recent": "Them: Call me | You: Tomorrow"]),
            fact(.conversation, "Old chat", 24 * 5, ["last_from": "them"]),
            fact(.email, "Dinner Friday", 1, ["from": "Sam Lee <sam@example.com>", "mailbox": "inbox", "read": "no"]),
            fact(.email, "Read already", 1, ["from": "x@y.com", "mailbox": "inbox", "read": "yes"]),
            fact(.page, "Flights from Sydney to New York", 1, ["site": "google.com"]),
            fact(.page, "Flights from Sydney to New York", 2, ["site": "google.com"]),
            fact(.note, "NYC packing list", 3, [:]),
        ]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let text = try XCTUnwrap(Situation.make(facts: facts, changes: [], unreadable: [], live: nil, now: now, calendar: calendar))
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[1], "- Texts: Sam Lee (2 h ago, they wrote last: “Yes! 8pm at Zuni?”); Mum (20 h ago, you wrote last)")
        XCTAssertEqual(lines[2], "- Unread mail from the last 3 days (1): Sam Lee: “Dinner Friday” (1 h ago)")
        XCTAssertEqual(lines[3], "- Browsing lately: Flights from Sydney to New York (google.com)")
        XCTAssertEqual(lines[4], "- Notes edited lately: NYC packing list]")
    }
}
