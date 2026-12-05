import Foundation
import HostEngine
import MacScripting

/// A new message in the inboxes, as the proactive engine keeps it: enough to tell the planner what came, and the id
/// email_read takes.
public struct ProactiveMail: Codable, Hashable, Sendable {
    public var id: String
    public var account: String
    public var mailbox: String
    public var from: String
    public var to: [String]
    public var subject: String
    public var date: Date?
    /// The start of the body.
    public var snippet: String

    public init(id: String, account: String, mailbox: String = "INBOX", from: String, to: [String] = [], subject: String, date: Date?,
                snippet: String = "") {
        self.id = id; self.account = account; self.mailbox = mailbox; self.from = from; self.to = to; self.subject = subject
        self.date = date; self.snippet = snippet
    }

    public init(_ envelope: MailEnvelope) {
        self.init(id: envelope.id.token, account: envelope.account, mailbox: envelope.id.mailbox.name, from: envelope.from, to: envelope.to,
                  subject: envelope.subject, date: envelope.date, snippet: envelope.snippet)
    }

    /// Mail's Message-ID header, which Gmail finds with `rfc822msgid:`.
    public var messageID: String? { MailMessageID(token: id)?.messageID }

    /// Mail no person wrote to them, judged cheaply from what the summary shows, so the planner never sees it: no-reply
    /// senders, notifications and newsletters, and junk. Not mail about plans of theirs (a flight, a booking, tickets),
    /// which comes from no-reply senders too.
    public var looksBulk: Bool {
        let box = mailbox.lowercased()
        if box.contains("junk") || box.contains("spam") { return true }
        let text = (subject + "\n" + snippet).lowercased()
        if Self.plans.contains(where: text.contains) { return false }
        let address = MailAddress(parsing: from).address.lowercased()
        let parts = address.split(separator: "@", maxSplits: 1).map(String.init)
        let local = parts.first ?? "", domain = parts.count > 1 ? parts[1] : ""
        let squeezed = local.filter { $0.isLetter || $0.isNumber }
        if Self.noReply.contains(where: squeezed.contains) { return true }
        let words = Set(local.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if !words.isDisjoint(with: Self.bulkSenders) { return true }
        if Self.bulkDomains.contains(where: { domain.hasPrefix($0) || domain.contains("." + $0) }) { return true }
        return Self.bulkPhrases.contains(where: text.contains)
    }

    static let noReply = ["noreply", "donotreply", "mailerdaemon"]
    /// What mail about a plan of theirs says near its top: travel, bookings, tickets, appointments.
    static let plans = [
        "booking confirm", "booking reference", "booking number", "your booking", "booking is confirmed", "confirmation number",
        "confirmation code", "reservation confirm", "your reservation", "reservation is confirmed", "itinerary", "e-ticket", "eticket",
        "boarding pass", "check-in is open", "check in now", "online check-in", "your flight", "flight confirm", "flight details",
        "flight to ", "your trip", "trip to ", "your stay", "your tickets", "your ticket", "your appointment", "appointment confirm",
        "pnr",
    ]
    /// Sender names that only machines and mailing lists use.
    static let bulkSenders: Set<String> = [
        "notification", "notifications", "notify", "newsletter", "newsletters", "news", "marketing", "promo", "promos", "promotions",
        "deals", "offers", "digest", "bounce", "bounces", "postmaster", "mailer",
    ]
    /// Domains of mailing services, and the subdomains companies send bulk mail from.
    static let bulkDomains = [
        "email.", "e.", "em.", "news.", "newsletter.", "marketing.", "mktg.", "mailer.", "mailchimp", "mcsv.net", "sendgrid", "mailgun",
        "amazonses", "sparkpostmail", "mandrillapp", "substack.com", "beehiiv",
    ]
    /// Words a newsletter or a notification shows near its top.
    static let bulkPhrases = [
        "unsubscribe", "view in browser", "view this email in your browser", "view it in your browser", "manage your preferences",
        "email preferences", "you are receiving this", "you're receiving this", "you received this email because",
    ]
}

/// Where new mail comes from: the inboxes, through `MailWatcher`, in the app; a stand-in in tests.
public protocol ProactiveMailSource: Sendable {
    /// Starts looking, handing new messages to `onNew`, oldest first.
    func start(onNew: @escaping @Sendable ([ProactiveMail]) async -> Void) async
    func stop() async
}

/// Mail's inboxes while Mail runs and Hench may control it (it never starts Mail): the unread count every two minutes,
/// a look when it has changed, and a look every ten minutes in any case.
public struct WatchedMail: ProactiveMailSource {
    let watcher: MailWatcher
    let every: TimeInterval
    let ring: TimeInterval

    public init(_ watcher: MailWatcher, every: TimeInterval = 600, ring: TimeInterval = 120) {
        self.watcher = watcher; self.every = every; self.ring = ring
    }

    public func start(onNew: @escaping @Sendable ([ProactiveMail]) async -> Void) async {
        await watcher.start(every: every, ring: ring) { envelopes in await onNew(envelopes.map(ProactiveMail.init)) }
    }

    public func stop() async {
        await watcher.stop()
    }
}
