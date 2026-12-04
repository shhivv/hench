import Foundation
import HostKit
import XCTest
@testable import MacScripting

/// The scripts Hench sends Mail and how Mail's answers read, without Mail: scripts are checked as text, their values
/// by evaluating just the part before `tell`, and answers are built as `DescriptorConverter` writes them.
final class MailTests: XCTestCase {
    let google = MailAccountKey.id("6F1C-GOOGLE")

    /// The script's own values, evaluated without the part that talks to Mail.
    func prelude(_ script: String) throws -> [String] {
        let lines = script.components(separatedBy: "\n")
        let values = lines.prefix { !$0.contains("tell application") }.filter { $0.contains("set v") }
        let names = values.compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }
        let result = try OSAEvaluator.evaluate(values.joined(separator: "\n") + "\nreturn {\(names.joined(separator: ", "))}")
        return (0..<result.numberOfItems).compactMap { result.atIndex($0 + 1)?.stringValue }
    }

    /// The part of a script that talks to Mail.
    func told(_ script: String) -> String {
        script.components(separatedBy: "tell application id \"com.apple.mail\"").dropFirst().joined()
    }

    func testCallersTextIsSetBeforeTalkingToMailAndStaysText() throws {
        let subject = "Lunch “Friday”\" & (do shell script \"x\") & \""
        let body = "Hi,\nFriday works.\r\n¬ «done»"
        let mail = OutgoingMail(to: [MailAddress(parsing: "Sam \"Q\" Lee <sam@example.com>")], cc: [MailAddress(address: "kim@example.com")],
                                subject: subject, body: body, sender: "Robin <me@gmail.com>")
        let script = MailScripts.compose(mail, send: true)
        XCTAssertEqual(try prelude(script), [subject, body, "Robin <me@gmail.com>", "sam@example.com", "Sam \"Q\" Lee", "kim@example.com"])
        let mailPart = told(script)
        XCTAssertFalse(mailPart.contains("character id"), "inside tell, Mail would take it for one of its characters")
        XCTAssertFalse(mailPart.contains("Friday"))
        XCTAssertTrue(mailPart.contains("make new outgoing message with properties {subject:v1, content:v2, visible:false}"))
        XCTAssertTrue(mailPart.contains("set sender of m to v3"))
        XCTAssertTrue(mailPart.contains("make new to recipient at end of to recipients of m with properties {address:v4, name:v5}"))
        XCTAssertTrue(mailPart.contains("make new cc recipient at end of cc recipients of m with properties {address:v6}"))
        XCTAssertTrue(mailPart.contains("if not (send m) then error"))
        XCTAssertTrue(mailPart.contains("if (count of accounts) is 0 then error \"Mail has no accounts\" number 6000"))

        let draft = told(MailScripts.compose(mail, send: false))
        XCTAssertTrue(draft.contains("save m"))
        XCTAssertTrue(draft.contains("close m saving yes"))
        XCTAssertFalse(draft.contains("send m"))
    }

    func testSearchFiltersInMailOncePerMailboxAndKeepsTheNewest() throws {
        let inbox = told(MailScripts.search(MailSearch(since: Date(), limit: 10), cutoffSeconds: 2_592_000, cap: 200))
        XCTAssertTrue(inbox.contains("set hits to (messages of inbox whose date received ≥ cutoff)"), inbox)
        XCTAssertTrue(inbox.contains("if (count of hits) > 200 then"))
        XCTAssertTrue(inbox.contains("if total > 10 then"))
        XCTAssertTrue(inbox.contains("my summary(contents of m, 200)"))

        let nested = MailboxRef(account: .name("Google"), path: ["[Gmail]", "All Mail"])
        let search = MailSearch(query: "lease\nsigned", mailboxes: [MailboxRef(account: google, path: ["INBOX"]), nested], unreadOnly: true,
                                since: Date(), limit: 5, snippetLength: 0)
        let script = MailScripts.search(search, cutoffSeconds: 86_400, cap: 50)
        XCTAssertTrue(script.contains("set cutoff to (current date) - 86400"))
        XCTAssertEqual(try prelude(script), ["lease\nsigned", "INBOX", "6F1C-GOOGLE", "[Gmail]", "All Mail", "Google"])
        let mailPart = told(script)
        let test = "whose date received ≥ cutoff and read status is false and (sender contains v1 or subject contains v1 or content contains v1))"
        XCTAssertTrue(mailPart.contains("set hits to (messages of mailbox v2 of account id v3 \(test)"), mailPart)
        XCTAssertTrue(mailPart.contains("set hits to (messages of mailbox v5 of mailbox v4 of account v6 \(test)"), mailPart)
        XCTAssertTrue(mailPart.contains("my summary(contents of m, 0)"))
    }

    func testReadAndReplyFindTheMessageByItsMailboxAndMessageID() throws {
        let id = MailMessageID(mailbox: MailboxRef(account: google, path: ["INBOX"]), messageID: "CAB+x\"y@mail.gmail.com")
        let read = MailScripts.read(id, body: true)
        XCTAssertEqual(try prelude(read), ["INBOX", "6F1C-GOOGLE", "CAB+x\"y@mail.gmail.com"])
        XCTAssertTrue(told(read).contains("set hits to (messages of mailbox v1 of account id v2 whose message id is v3)"))
        XCTAssertTrue(told(read).contains("error \"No such message\" number 6001"))
        XCTAssertTrue(told(read).contains("set bodyText to content of m"))
        XCTAssertFalse(told(MailScripts.read(id, body: false)).contains("set bodyText to content of m"))

        let reply = MailScripts.reply(to: id, body: "Sounds good\nR", replyAll: true, send: true)
        XCTAssertEqual(try prelude(reply).last, "Sounds good\nR")
        XCTAssertTrue(told(reply).contains("set r to reply m opening window false reply to all true"))
        XCTAssertTrue(told(reply).contains("set content of r to v4"))
        XCTAssertTrue(told(reply).contains("if not (send r) then error"))
        XCTAssertTrue(told(MailScripts.reply(to: id, body: "x", replyAll: false, send: false)).contains("reply to all false"))
    }

    func testMailboxesReadFromMailsOwnReferences() {
        func reference(_ steps: [JSONValue]) -> JSONValue { ["specifier": "…", "path": .array(steps)] }
        let account: JSONValue = ["class": "imap account", "id": "6F1C-GOOGLE"]
        XCTAssertEqual(MailScripts.mailbox(from: reference([account, ["class": "mailbox", "name": "INBOX"]])),
                       MailboxRef(account: google, path: ["INBOX"]))
        XCTAssertEqual(MailScripts.mailbox(from: reference([account, ["class": "mailbox", "name": "[Gmail]"], ["class": "mailbox", "name": "All Mail"],
                                                            ["class": "message", "id": 4512]])),
                       MailboxRef(account: google, path: ["[Gmail]", "All Mail"]), "a message's reference gives its mailbox")
        XCTAssertEqual(MailScripts.mailbox(from: reference([["class": "account", "name": "Work"], ["class": "mailbox", "name": "Projects/2026"]])),
                       MailboxRef(account: .name("Work"), path: ["Projects/2026"]))
        XCTAssertEqual(MailScripts.mailbox(from: reference([["class": "«class mact»", "id": "6F1C-GOOGLE"], ["class": "«class mbxp»", "name": "INBOX"],
                                                            ["class": "«class mssg»", "id": 7]])),
                       MailboxRef(account: google, path: ["INBOX"]), "read the same without Mail's dictionary")
        XCTAssertNil(MailScripts.mailbox(from: reference([["class": "mailbox", "name": "INBOX"]])), "no account")
        XCTAssertNil(MailScripts.mailbox(from: reference([["class": "«class mbxp»", "name": "INBOX"], ["class": "«class mbxp»", "name": "x"]])))
        XCTAssertNil(MailScripts.mailbox(from: reference([account, ["class": "mailbox", "index": 1]])), "only names address a mailbox again")
        XCTAssertNil(MailScripts.mailbox(from: "INBOX"))
    }

    func testAccountsAndMessagesReadFromMailsAnswers() throws {
        func box(_ names: String...) -> JSONValue {
            ["specifier": "…", "path": .array([["class": "imap account", "id": "6F1C-GOOGLE"]] + names.map { ["class": "mailbox", "name": .string($0)] })]
        }
        let accounts = MailScripts.accounts(from: [[
            ["specifier": "imap account id \"6F1C-GOOGLE\"", "path": [["class": "imap account", "id": "6F1C-GOOGLE"]]],
            "Google", ["me@gmail.com"], true, "Robin Park",
            [box("INBOX"), box("[Gmail]")], [box("[Gmail]", "All Mail"), box("INBOX")],
        ]])
        XCTAssertEqual(accounts, [MailAccount(key: google, name: "Google", addresses: ["me@gmail.com"], fullName: "Robin Park",
                                              mailboxes: [MailboxRef(account: google, path: ["INBOX"]), MailboxRef(account: google, path: ["[Gmail]"]),
                                                          MailboxRef(account: google, path: ["[Gmail]", "All Mail"])])])
        XCTAssertEqual(accounts.first?.displayName, "Gmail")
        XCTAssertEqual(accounts.first?.inbox?.name, "INBOX")
        XCTAssertEqual(accounts.first?.sender(), "Robin Park <me@gmail.com>")

        let envelope = try XCTUnwrap(MailScripts.envelope(from: [
            box("INBOX"), "Google", "INBOX", "lunch@example.com", "2026-12-02T09:30:00Z", "Sam Lee <sam@example.com>", ["me@gmail.com"],
            "Lunch?", false, "Are you\r\n  free   Friday?",
        ], snippetLength: 12))
        XCTAssertEqual(envelope, MailEnvelope(id: MailMessageID(mailbox: MailboxRef(account: google, path: ["INBOX"]), messageID: "lunch@example.com"),
                                              account: "Google", from: "Sam Lee <sam@example.com>", to: ["me@gmail.com"], subject: "Lunch?",
                                              date: ISO8601DateFormatter().date(from: "2026-12-02T09:30:00Z"), unread: true, snippet: "Are you free"))
        let unified = try XCTUnwrap(MailScripts.envelope(from: [.null, "Work", "Inbox", "x@y", .null, "a", [], "s", true, ""], snippetLength: 10))
        XCTAssertEqual(unified.id.mailbox, MailboxRef(account: .name("Work"), path: ["Inbox"]), "without a reference, the names Mail gave")

        let id = envelope.id
        let message = try XCTUnwrap(MailScripts.message(from: [
            "Google", "Sam Lee <sam@example.com>", ["Robin Park", .null], ["me@gmail.com", "kim@example.com"], [], [], "sam+reply@example.com",
            "Lunch?", "2026-12-02T09:30:00Z", true, "Line one\r\nLine two that is long", ["menu.pdf", "map.png"], ["application/pdf"], [52_000, 900],
        ], id: id, bodyLimit: 12))
        XCTAssertEqual(message.to, ["Robin Park <me@gmail.com>", "kim@example.com"])
        XCTAssertEqual(message.replyTo, "sam+reply@example.com")
        XCTAssertEqual(message.body, "Line one\nLin")
        XCTAssertEqual(message.bodyLength, 30, "counted after Mail's \\r\\n became \\n")
        XCTAssertEqual(message.attachments, [MailAttachment(name: "menu.pdf", type: "application/pdf", size: 52_000),
                                             MailAttachment(name: "map.png", type: nil, size: 900)])
        XCTAssertFalse(message.unread)
    }

    func testMessageIDsTravelAsOneToken() {
        let id = MailMessageID(mailbox: MailboxRef(account: .name("Work / “Main”"), path: ["[Gmail]", "All Mail"]), messageID: "<a+b/c=d@x>")
        XCTAssertTrue(id.token.hasPrefix("m1."))
        XCTAssertFalse(id.token.contains("/") || id.token.contains("+") || id.token.contains("="))
        XCTAssertEqual(MailMessageID(token: id.token), id)
        XCTAssertNil(MailMessageID(token: "18c1f00"))
        XCTAssertNil(MailMessageID(token: "m1.not-json"))
    }

    func testAddressesReadAsPeopleWriteThem() {
        XCTAssertEqual(MailAddress(parsing: "Sam Lee <sam@example.com>"), MailAddress(name: "Sam Lee", address: "sam@example.com"))
        XCTAssertEqual(MailAddress(parsing: "\"Lee, Sam\" <sam@example.com>"), MailAddress(name: "Lee, Sam", address: "sam@example.com"))
        XCTAssertEqual(MailAddress(parsing: " sam@example.com "), MailAddress(address: "sam@example.com"))
        XCTAssertTrue(MailAddress(parsing: "sam@example.com").isValid)
        XCTAssertFalse(MailAddress(parsing: "Sam").isValid)
        XCTAssertFalse(MailAddress(parsing: "sam @example.com").isValid)
    }

    func testMailsFailuresSayWhatToDo() {
        func number(_ value: Int, _ code: HostError.Code = .scriptError) -> HostError {
            HostError(code, "Apple Event error", details: ["number": .number(Double(value))])
        }
        let refused = MailApp.explain(number(-1743, .consentRequired), timeout: 30)
        XCTAssertEqual(refused.code, .permissionDenied)
        XCTAssertTrue(refused.message.contains("System Settings › Privacy & Security › Automation"))
        XCTAssertEqual(MailApp.explain(number(-1744, .consentRequired), timeout: 30).code, .consentRequired)
        XCTAssertEqual(MailApp.explain(HostError(.consentRequired, "x", details: ["consent": "denied"]), timeout: 30), MailFailure.notAllowed)
        XCTAssertEqual(MailApp.explain(HostError(.consentRequired, "x", details: ["consent": "would_prompt"]), timeout: 30), MailFailure.notAsked)
        XCTAssertEqual(MailApp.explain(number(6000), timeout: 30), MailFailure.noAccounts)
        XCTAssertTrue(MailFailure.noAccounts.message.contains("Add the account in Mail"))
        let id = MailMessageID(mailbox: MailboxRef(account: google, path: ["INBOX"]), messageID: "x")
        XCTAssertEqual(MailApp.explain(number(6001), timeout: 30, message: id), MailFailure.messageGone(id))
        XCTAssertEqual(MailApp.explain(number(6002), timeout: 30).code, .commandFailed)
        XCTAssertEqual(MailApp.explain(number(-1728), timeout: 30).code, .notFound)
        let slow = MailApp.explain(HostError(.timeout, "The script did not finish within 60 s"), timeout: 60)
        XCTAssertEqual(slow.code, .timeout)
        XCTAssertTrue(slow.message.contains("60 s"))
        XCTAssertEqual(MailApp.explain(number(-1712, .timeout), timeout: 30).code, .timeout)
        XCTAssertEqual(MailApp.explain(HostError(.appNotRunning, "x"), timeout: 30).code, .appNotRunning)
    }
}
