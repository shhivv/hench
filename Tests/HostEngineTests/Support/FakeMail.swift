import Foundation
import HostKit
import MacScripting

/// Mail as a list of messages in memory: searches filter it the way Mail's own would, and everything asked of it is
/// kept for tests to check. Never talks to the real Mail.
final class FakeMail: MailScripting, @unchecked Sendable {
    private let lock = NSLock()
    private var _availability = MailAvailability(installed: true, running: true, control: .allowed)
    private var _accounts: [MailAccount] = []
    private var _messages: [MailMessage] = []
    private var _failure: HostError?
    private var _searches: [MailSearch] = []
    private var _composed: [(mail: OutgoingMail, send: Bool)] = []
    private var _replies: [(id: MailMessageID, body: String, replyAll: Bool, send: Bool)] = []
    private var _launches = 0
    private var _unread: Int?

    /// The inboxes' unread count it answers (nil: it can't tell).
    var unread: Int? {
        get { lock.withLock { _unread } }
        set { lock.withLock { _unread = newValue } }
    }

    func inboxUnreadCount() async throws -> Int? { unread }

    var state: MailAvailability {
        get { lock.withLock { _availability } }
        set { lock.withLock { _availability = newValue } }
    }
    var accountList: [MailAccount] {
        get { lock.withLock { _accounts } }
        set { lock.withLock { _accounts = newValue } }
    }
    var messages: [MailMessage] {
        get { lock.withLock { _messages } }
        set { lock.withLock { _messages = newValue } }
    }
    /// Thrown by every call that reaches Mail.
    var failure: HostError? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    var searches: [MailSearch] { lock.withLock { _searches } }
    var composed: [(mail: OutgoingMail, send: Bool)] { lock.withLock { _composed } }
    var replies: [(id: MailMessageID, body: String, replyAll: Bool, send: Bool)] { lock.withLock { _replies } }
    var launches: Int { lock.withLock { _launches } }

    func availability() -> MailAvailability { state }

    func launch() async throws {
        lock.withLock {
            _launches += 1
            _availability.running = true
        }
    }

    private func reach() throws {
        if let failure { throw failure }
    }

    func accounts() async throws -> [MailAccount] {
        try reach()
        return accountList
    }

    func search(_ search: MailSearch) async throws -> MailSearchResult {
        try reach()
        lock.withLock { _searches.append(search) }
        let query = search.query?.lowercased() ?? ""
        let matches = messages.filter { message in
            let inBox = search.mailboxes.isEmpty ? message.id.mailbox.isInbox : search.mailboxes.contains(message.id.mailbox)
            let text = query.isEmpty || [message.from, message.subject, message.body].contains { $0.lowercased().contains(query) }
            return inBox && text && (message.date ?? .distantPast) >= search.since && (!search.unreadOnly || message.unread)
        }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let envelopes = matches.prefix(search.limit).map { message in
            MailEnvelope(id: message.id, account: message.account, from: message.from, to: message.to, subject: message.subject,
                         date: message.date, unread: message.unread, snippet: String(message.body.prefix(search.snippetLength)))
        }
        return MailSearchResult(messages: Array(envelopes), more: matches.count > search.limit)
    }

    func message(_ id: MailMessageID, bodyLimit: Int) async throws -> MailMessage {
        try reach()
        guard var message = messages.first(where: { $0.id == id }) else { throw MailFailure.messageGone(id) }
        if bodyLimit == 0 { message.body = "" }
        return message
    }

    func compose(_ mail: OutgoingMail, send: Bool) async throws {
        try reach()
        lock.withLock { _composed.append((mail, send)) }
    }

    func reply(to id: MailMessageID, body: String, replyAll: Bool, send: Bool) async throws {
        try reach()
        guard messages.contains(where: { $0.id == id }) else { throw MailFailure.messageGone(id) }
        lock.withLock { _replies.append((id, body, replyAll, send)) }
    }
}

/// A Gmail account added in Mail, as Mail names it, with an inbox, Sent and All Mail.
enum MailFixtures {
    static let google = MailAccountKey.id("6F1C-GOOGLE")
    static let inbox = MailboxRef(account: google, path: ["INBOX"])
    static let sent = MailboxRef(account: google, path: ["[Gmail]", "Sent Mail"])
    static let allMail = MailboxRef(account: google, path: ["[Gmail]", "All Mail"])
    static let gmail = MailAccount(key: google, name: "Google", addresses: ["me@gmail.com"], fullName: "Robin Park",
                                   mailboxes: [inbox, sent, allMail])

    static func message(_ id: String, in box: MailboxRef = inbox, from: String = "Sam Lee <sam@example.com>", to: [String] = ["Robin Park <me@gmail.com>"],
                        cc: [String] = [], subject: String, body: String = "", received: Date, unread: Bool = true,
                        attachments: [MailAttachment] = []) -> MailMessage {
        MailMessage(id: MailMessageID(mailbox: box, messageID: id), account: "Google", from: from, to: to, cc: cc, subject: subject,
                    date: received, unread: unread, body: body, attachments: attachments)
    }
}
