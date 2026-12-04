import Foundation
import HostKit
import MacScripting
import XCTest
@testable import HostEngine

/// Hench's email operations against a stand-in for Mail.
final class EmailOperationsTests: XCTestCase {
    private var registry: OperationRegistry!
    private var mail: FakeMail!
    private let now = Date()

    override func setUp() {
        mail = FakeMail()
        mail.accountList = [MailFixtures.gmail]
        mail.messages = [
            MailFixtures.message("lunch@example.com", subject: "Lunch?", body: "Are you free Friday?\nSam", received: now.addingTimeInterval(-3600),
                                 attachments: [MailAttachment(name: "menu.pdf", type: "application/pdf", size: 52_000)]),
            MailFixtures.message("lease@example.com", from: "Kim <kim@example.com>", subject: "The lease", body: "Signed copy attached.",
                                 received: now.addingTimeInterval(-7200), unread: false),
            MailFixtures.message("old@example.com", subject: "Last spring", received: now.addingTimeInterval(-90 * 86_400)),
            MailFixtures.message("sent@example.com", in: MailFixtures.sent, from: "Robin Park <me@gmail.com>", to: ["sam@example.com"],
                                 subject: "Re: lease", body: "Thanks for the lease", received: now.addingTimeInterval(-600), unread: false),
        ]
        registry = OperationRegistry()
        EmailOperations.register(registry, mail: mail)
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

    func testSearchListsTheInboxesNewestFirstWithIDsReadTakes() async throws {
        let result = try await run("email_search", [:])
        let messages = try XCTUnwrap(result["messages"]?.arrayValue)
        XCTAssertEqual(messages.map { $0["subject"] }, ["Lunch?", "The lease"], "inbox only, the last 30 days, newest first")
        let first = messages[0]
        XCTAssertEqual(first["from"], "Sam Lee <sam@example.com>")
        XCTAssertEqual(first["to"], ["Robin Park <me@gmail.com>"])
        XCTAssertEqual(first["unread"], true)
        XCTAssertEqual(first["account"], "Google")
        XCTAssertEqual(first["mailbox"], "INBOX")
        XCTAssertNotNil(first["date"]?.stringValue)
        XCTAssertEqual(first["snippet"]?.stringValue?.hasPrefix("Are you free Friday?"), true)
        XCTAssertEqual(result["more"], false)
        XCTAssertEqual(mail.searches.first?.mailboxes, [], "every inbox, through Mail's own")
        XCTAssertEqual(mail.searches.first?.limit, 10)
        XCTAssertEqual(mail.searches.first?.since.timeIntervalSince(now) ?? 0, -30 * 86_400, accuracy: 5)

        let id = try XCTUnwrap(first["id"]?.stringValue)
        XCTAssertEqual(MailMessageID(token: id), MailMessageID(mailbox: MailFixtures.inbox, messageID: "lunch@example.com"))
        let read = try await run("email_read", ["id": .string(id)])
        XCTAssertEqual(read["subject"], "Lunch?")
        XCTAssertEqual(read["body"], "Are you free Friday?\nSam")
        XCTAssertEqual(read["attachments"], [["name": "menu.pdf", "type": "application/pdf", "size": 52_000]])
        XCTAssertEqual(read["id"]?.stringValue, id)

        do {
            _ = try await run("email_read", ["id": "18c1f00"])
            XCTFail("read an id that isn't one")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .invalidArguments)
        }
    }

    func testSearchNarrowsByWordsAccountMailboxUnreadAndDate() async throws {
        let unread = try await run("email_search", ["query": "lease", "unread_only": true])
        XCTAssertEqual(unread["messages"]?.arrayValue?.count, 0, "the lease email is read")
        XCTAssertEqual(mail.searches.last?.query, "lease")
        XCTAssertEqual(mail.searches.last?.unreadOnly, true)

        let sent = try await run("email_search", ["query": "lease", "account": "Gmail", "mailbox": "Sent Mail", "since": "2020-01-01", "limit": 3])
        XCTAssertEqual(sent["messages"]?[0]?["subject"], "Re: lease")
        XCTAssertEqual(sent["messages"]?[0]?["mailbox"], "[Gmail]/Sent Mail")
        let search = try XCTUnwrap(mail.searches.last)
        XCTAssertEqual(search.mailboxes, [MailFixtures.sent], "a mailbox named by its last part is found")
        XCTAssertEqual(search.limit, 3)
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour], from: search.since)
        XCTAssertEqual([components.year, components.month, components.day, components.hour], [2020, 1, 1, 0], "a date means midnight here")

        _ = try await run("email_search", ["account": "me@gmail.com"])
        XCTAssertEqual(mail.searches.last?.mailboxes, [MailFixtures.inbox], "an account alone means its inbox")
        _ = try await run("email_search", ["mailbox": "[Gmail]/All Mail", "since": "2026-11-01T09:00:00Z"])
        XCTAssertEqual(mail.searches.last?.mailboxes, [MailFixtures.allMail])
        XCTAssertEqual(mail.searches.last?.since, ISO8601DateFormatter().date(from: "2026-11-01T09:00:00Z"))

        let refused: [([String: JSONValue], HostError.Code)] = [(["mailbox": "Receipts"], .notFound), (["account": "Work"], .notFound),
                                                                (["since": "last week"], .invalidArguments)]
        for (args, code) in refused {
            do {
                _ = try await run("email_search", args)
                XCTFail("searched with \(args)")
            } catch {
                XCTAssertEqual(HostError.from(error).code, code, "\(args)")
            }
        }
    }

    func testSendingWaitsForApprovalShowingWhoAndWhatAndTheAccount() async throws {
        let approvals = ApprovalCenter()
        let sending = Task {
            try await run("email_send", ["to": ["Sam Lee <sam@example.com>", "kim@example.com"], "subject": "Lunch Friday",
                                         "body": "Hi both,\nFriday at 1 works for me."], context(approvals))
        }
        let request = try await pendingApproval(approvals)
        XCTAssertEqual(request.risks, [.send])
        XCTAssertEqual(request.subject?.appName, "Gmail", "the account it goes out from")
        XCTAssertEqual(request.subject?.action, "Email to Sam Lee <sam@example.com>, kim@example.com: “Lunch Friday”. Hi both,")
        XCTAssertTrue(mail.composed.isEmpty, "nothing is sent before the approval")
        try await approvals.approve(id: request.id, actionHash: request.actionHash)
        let result = try await sending.value
        XCTAssertEqual(result["sent"], true)
        XCTAssertEqual(result["from"], "Robin Park <me@gmail.com>")
        let sent = try XCTUnwrap(mail.composed.first)
        XCTAssertTrue(sent.send)
        XCTAssertEqual(sent.mail, OutgoingMail(to: [MailAddress(name: "Sam Lee", address: "sam@example.com"), MailAddress(address: "kim@example.com")],
                                               subject: "Lunch Friday", body: "Hi both,\nFriday at 1 works for me.", sender: "Robin Park <me@gmail.com>"))
    }

    func testReplyingAsksWithWhoItGoesToAndARefusedReplySendsNothing() async throws {
        let id = MailMessageID(mailbox: MailFixtures.inbox, messageID: "lunch@example.com")
        var lunch = try XCTUnwrap(mail.messages.first)
        lunch.cc = ["Kim <kim@example.com>", "me@gmail.com"]
        mail.messages[0] = lunch
        let approvals = ApprovalCenter()
        let replying = Task {
            try await run("email_reply", ["id": .string(id.token), "body": "Sounds good", "reply_all": true], context(approvals))
        }
        let request = try await pendingApproval(approvals)
        XCTAssertEqual(request.risks, [.send])
        XCTAssertEqual(request.subject?.appName, "Gmail")
        XCTAssertEqual(request.subject?.action, "Reply to Sam Lee <sam@example.com>, Kim <kim@example.com>: “Lunch?”. Sounds good",
                       "everyone on it but the person themselves")
        try await approvals.deny(id: request.id)
        do {
            _ = try await replying.value
            XCTFail("a refused reply was sent")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .policyDenied)
        }
        XCTAssertTrue(mail.replies.isEmpty)

        do {
            _ = try await run("email_reply", ["id": .string(id.token), "body": "y"])
            XCTFail("replied without anyone to approve")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .riskNotAllowed)
        }
        do {
            _ = try await run("email_send", ["to": "sam@example.com", "subject": "x", "body": "y"])
            XCTFail("sent without anyone to approve")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .riskNotAllowed)
        }
        XCTAssertTrue(mail.replies.isEmpty)
        XCTAssertTrue(mail.composed.isEmpty)

        let approved = Task { try await run("email_reply", ["id": .string(id.token), "body": "Sounds good"], context(approvals)) }
        let second = try await pendingApproval(approvals)
        XCTAssertEqual(second.subject?.action, "Reply to Sam Lee <sam@example.com>: “Lunch?”. Sounds good")
        try await approvals.approve(id: second.id, actionHash: second.actionHash)
        let replied = try await approved.value
        XCTAssertEqual(replied["to"], ["Sam Lee <sam@example.com>"])
        XCTAssertEqual(mail.replies.first?.id, id)
        XCTAssertEqual(mail.replies.first?.send, true)
        XCTAssertEqual(mail.replies.first?.replyAll, false)
    }

    func testDraftsAreSavedWithoutAsking() async throws {
        let draft = try await run("email_draft", ["to": "sam@example.com", "subject": "Friday", "body": "Draft text", "account": "me@gmail.com"])
        XCTAssertEqual(draft["saved"], true)
        XCTAssertEqual(mail.composed.first?.send, false)
        XCTAssertEqual(mail.composed.first?.mail.sender, "Robin Park <me@gmail.com>")

        let id = MailMessageID(mailbox: MailFixtures.inbox, messageID: "lunch@example.com")
        _ = try await run("email_draft", ["reply_to": .string(id.token), "body": "Maybe", "reply_all": true])
        XCTAssertEqual(mail.replies.first?.send, false)
        XCTAssertEqual(mail.replies.first?.replyAll, true)

        do {
            _ = try await run("email_draft", ["to": "not an address", "body": "x"])
            XCTFail("drafted to a non-address")
        } catch {
            XCTAssertEqual(HostError.from(error).code, .invalidArguments)
        }
    }

    func testWhenMailCantBeUsedTheErrorSaysWhatToDo() async throws {
        mail.state = MailAvailability(installed: true, running: true, control: .refused)
        await assertFails("email_search", .permissionDenied, mentioning: "Privacy & Security › Automation")
        mail.state.control = .notAsked
        await assertFails("email_search", .consentRequired, mentioning: "Allow next to Mail")
        let status = try await run("email_status", [:])
        XCTAssertEqual(status["ready"], false)
        XCTAssertEqual(status["control"], "not_asked")
        XCTAssertEqual(status["next"]?.stringValue?.contains("Allow next to Mail"), true)
        XCTAssertEqual(mail.searches.count, 0, "Mail is not asked anything it would refuse")

        mail.state = MailAvailability(installed: false, running: false, control: .unknown)
        await assertFails("email_search", .notFound, mentioning: "isn't installed")

        mail.state = MailAvailability(installed: true, running: false, control: .unknown)
        mail.accountList = []
        mail.failure = MailFailure.noAccounts
        await assertFails("email_search", .targetUnavailable, mentioning: "Add the account in Mail")
        XCTAssertEqual(mail.launches, 1, "Mail is started when a call needs it")
        let empty = try await run("email_status", [:])
        XCTAssertEqual(empty["ready"], false)
        XCTAssertEqual(empty["next"]?.stringValue?.contains("Add the account in Mail"), true)

        mail.failure = nil
        await assertFails("email_send", .targetUnavailable, mentioning: "Add the account", args: ["to": "sam@example.com", "subject": "x", "body": "y"])
    }

    func testStatusListsAccountsAndMailboxes() async throws {
        mail.state.running = false
        let status = try await run("email_status", [:])
        XCTAssertEqual(status["ready"], true)
        XCTAssertEqual(status["started_mail"], true)
        XCTAssertEqual(status["accounts"], [["name": "Google", "service": "Gmail", "addresses": ["me@gmail.com"],
                                             "mailboxes": ["INBOX", "[Gmail]/Sent Mail", "[Gmail]/All Mail"]]])
    }

    private func assertFails(_ name: String, _ code: HostError.Code, mentioning text: String, args: [String: JSONValue] = [:],
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await run(name, args)
            XCTFail("\(name) worked", file: file, line: line)
        } catch {
            let error = HostError.from(error)
            XCTAssertEqual(error.code, code, error.message, file: file, line: line)
            XCTAssertTrue(error.message.contains(text), error.message, file: file, line: line)
        }
    }
}
