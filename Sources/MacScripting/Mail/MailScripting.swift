import Foundation
import HostKit

// The person's email through the Mail app on this Mac: its accounts (Gmail added in Mail, iCloud, Exchange…),
// searching, reading, drafting, sending and replying, all through Mail's own scripting. No hosted service is
// involved: Mail holds the accounts and talks to the mail servers.

/// What reaches Mail: the live app (`MailApp`), or a stand-in in tests.
public protocol MailScripting: Sendable {
    /// Whether Mail is installed and running, and whether Hench may control it. Never starts Mail or asks the person.
    func availability() -> MailAvailability
    /// Starts Mail hidden, without bringing it forward, and waits until it answers.
    func launch() async throws
    /// Mail's accounts with their addresses and mailboxes.
    func accounts() async throws -> [MailAccount]
    /// Messages matching the search, newest first.
    func search(_ search: MailSearch) async throws -> MailSearchResult
    /// One message in full; the body is cut at `bodyLimit` characters (0 leaves it out).
    func message(_ id: MailMessageID, bodyLimit: Int) async throws -> MailMessage
    /// A new message: sent when `send` is true, otherwise saved to Drafts.
    func compose(_ mail: OutgoingMail, send: Bool) async throws
    /// A reply to a message (to everyone on it with `replyAll`): sent when `send` is true, otherwise saved to Drafts.
    func reply(to id: MailMessageID, body: String, replyAll: Bool, send: Bool) async throws
    /// How many messages in the inboxes are unread: a question Mail answers at once, where a search takes seconds, so
    /// a watcher can ask every few seconds and search only when it changes. Nil when it can't tell.
    func inboxUnreadCount() async throws -> Int?
}

public extension MailScripting {
    func inboxUnreadCount() async throws -> Int? { nil }
}

/// Mail as Hench finds it before sending it anything.
public struct MailAvailability: Hashable, Sendable {
    /// Whether macOS lets Hench send Mail Apple Events (Privacy & Security › Automation).
    public enum Control: String, Sendable {
        case allowed
        case refused
        /// Nobody has answered macOS's question yet.
        case notAsked = "not_asked"
        /// Not known until Mail runs.
        case unknown
    }

    public var installed: Bool
    public var running: Bool
    public var control: Control

    public init(installed: Bool, running: Bool, control: Control) {
        self.installed = installed; self.running = running; self.control = control
    }
}

/// How Mail names an account in its references: by its id when it gives one, else by name.
public enum MailAccountKey: Hashable, Sendable, Codable {
    case id(String)
    case name(String)
}

/// A mailbox of one account. `path` is how Mail addresses it, outermost first (["INBOX"], or ["[Gmail]", "All Mail"]
/// when Mail nests it, or ["[Gmail]/All Mail"] when it names it whole).
public struct MailboxRef: Hashable, Sendable, Codable {
    public var account: MailAccountKey
    public var path: [String]

    public init(account: MailAccountKey, path: [String]) {
        self.account = account; self.path = path
    }

    /// The name people and planners use: the path joined with "/".
    public var name: String { path.joined(separator: "/") }

    public var isInbox: Bool { path.count == 1 && path[0].caseInsensitiveCompare("INBOX") == .orderedSame }
}

/// An account in Mail.
public struct MailAccount: Hashable, Sendable {
    public var key: MailAccountKey
    public var name: String
    public var addresses: [String]
    public var fullName: String?
    public var enabled: Bool
    public var mailboxes: [MailboxRef]

    public init(key: MailAccountKey, name: String, addresses: [String], fullName: String? = nil, enabled: Bool = true, mailboxes: [MailboxRef] = []) {
        self.key = key; self.name = name; self.addresses = addresses; self.fullName = fullName; self.enabled = enabled; self.mailboxes = mailboxes
    }

    /// What the person calls it: "Gmail" for a Google account, otherwise its name in Mail.
    public var displayName: String {
        let google = name.caseInsensitiveCompare("Google") == .orderedSame || name.caseInsensitiveCompare("Gmail") == .orderedSame
            || addresses.contains { $0.lowercased().hasSuffix("@gmail.com") || $0.lowercased().hasSuffix("@googlemail.com") }
        return google ? "Gmail" : name
    }

    public var inbox: MailboxRef? { mailboxes.first(where: \.isInbox) }

    /// The From line a message sent from this account carries.
    public func sender(address: String? = nil) -> String? {
        guard let address = address ?? addresses.first else { return nil }
        guard let fullName, !fullName.isEmpty else { return address }
        return "\(fullName) <\(address)>"
    }
}

/// Which message, wherever Mail keeps it: the mailbox and the message's Message-ID header. Planners see it as one
/// opaque token, since mailbox names and message ids can hold any character.
public struct MailMessageID: Hashable, Sendable, Codable {
    public var mailbox: MailboxRef
    public var messageID: String

    public init(mailbox: MailboxRef, messageID: String) {
        self.mailbox = mailbox; self.messageID = messageID
    }

    static let prefix = "m1."

    public var token: String {
        let data = (try? JSONEncoder.sorted.encode(self)) ?? Data()
        return Self.prefix + data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public init?(token: String) {
        guard token.hasPrefix(Self.prefix) else { return nil }
        var text = String(token.dropFirst(Self.prefix.count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let id = try? JSONDecoder().decode(MailMessageID.self, from: data) else { return nil }
        self = id
    }
}

/// One message in a list.
public struct MailEnvelope: Hashable, Sendable {
    public var id: MailMessageID
    public var account: String
    public var from: String
    public var to: [String]
    public var subject: String
    public var date: Date?
    public var unread: Bool
    public var snippet: String

    public init(id: MailMessageID, account: String, from: String, to: [String] = [], subject: String, date: Date?, unread: Bool, snippet: String = "") {
        self.id = id; self.account = account; self.from = from; self.to = to; self.subject = subject; self.date = date
        self.unread = unread; self.snippet = snippet
    }
}

/// A file attached to a message, by name only.
public struct MailAttachment: Hashable, Sendable {
    public var name: String
    public var type: String?
    public var size: Int?

    public init(name: String, type: String? = nil, size: Int? = nil) {
        self.name = name; self.type = type; self.size = size
    }
}

/// One message in full.
public struct MailMessage: Hashable, Sendable {
    public var id: MailMessageID
    public var account: String
    public var from: String
    public var to: [String]
    public var cc: [String]
    public var replyTo: String?
    public var subject: String
    public var date: Date?
    public var unread: Bool
    public var body: String
    /// The body's whole length, when `body` was cut.
    public var bodyLength: Int?
    public var attachments: [MailAttachment]

    public init(id: MailMessageID, account: String, from: String, to: [String] = [], cc: [String] = [], replyTo: String? = nil, subject: String,
                date: Date?, unread: Bool, body: String = "", bodyLength: Int? = nil, attachments: [MailAttachment] = []) {
        self.id = id; self.account = account; self.from = from; self.to = to; self.cc = cc; self.replyTo = replyTo; self.subject = subject
        self.date = date; self.unread = unread; self.body = body; self.bodyLength = bodyLength; self.attachments = attachments
    }
}

/// What to look for. No mailboxes means every account's inbox.
public struct MailSearch: Hashable, Sendable {
    /// Text in the sender, subject or body.
    public var query: String?
    public var mailboxes: [MailboxRef]
    public var unreadOnly: Bool
    /// Only messages received from then on.
    public var since: Date
    public var limit: Int
    /// Characters of each body kept as a preview; 0 for none.
    public var snippetLength: Int

    public init(query: String? = nil, mailboxes: [MailboxRef] = [], unreadOnly: Bool = false, since: Date, limit: Int = 10, snippetLength: Int = 200) {
        self.query = query; self.mailboxes = mailboxes; self.unreadOnly = unreadOnly; self.since = since; self.limit = limit
        self.snippetLength = snippetLength
    }
}

public struct MailSearchResult: Hashable, Sendable {
    public var messages: [MailEnvelope]
    /// More messages matched than were returned.
    public var more: Bool

    public init(messages: [MailEnvelope], more: Bool = false) {
        self.messages = messages; self.more = more
    }
}

/// An address as people write it: "Sam Lee <sam@example.com>" or just "sam@example.com".
public struct MailAddress: Hashable, Sendable {
    public var name: String?
    public var address: String

    public init(name: String? = nil, address: String) {
        self.name = name; self.address = address
    }

    public init(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let name = trimmed[..<open].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            self.init(name: name.isEmpty ? nil : name, address: trimmed[trimmed.index(after: open)..<close].trimmingCharacters(in: .whitespaces))
        } else {
            self.init(address: trimmed)
        }
    }

    /// Whether it looks like an email address at all.
    public var isValid: Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !address.contains(where: \.isWhitespace)
    }
}

/// A new message.
public struct OutgoingMail: Hashable, Sendable {
    public var to: [MailAddress]
    public var cc: [MailAddress]
    public var bcc: [MailAddress]
    public var subject: String
    public var body: String
    /// The From line ("Name <address>"), which picks the account it goes out from; nil for Mail's choice.
    public var sender: String?

    public init(to: [MailAddress], cc: [MailAddress] = [], bcc: [MailAddress] = [], subject: String, body: String, sender: String? = nil) {
        self.to = to; self.cc = cc; self.bcc = bcc; self.subject = subject; self.body = body; self.sender = sender
    }
}

/// The errors email calls end in, worded for the person (planners pass them on).
public enum MailFailure {
    public static let notInstalled = HostError(.notFound, "Mail isn't installed on this computer.")

    public static let notAllowed = HostError(
        .permissionDenied,
        "Hench isn't allowed to control Mail. On the computer, open System Settings › Privacy & Security › Automation and turn on Mail under Hench.",
        details: ["consent": "denied"])

    public static let notAsked = HostError(
        .consentRequired,
        "Hench hasn't been allowed to control Mail yet. On the computer, click Allow next to Mail in Hench's settings (macOS asks once), or turn on Mail under Hench in System Settings › Privacy & Security › Automation.",
        details: ["consent": "would_prompt"])

    public static let noAccounts = HostError(
        .targetUnavailable,
        "Mail has no email account yet. Add the account in Mail on the computer (Mail › Add Account…), then try again.")

    public static func messageGone(_ id: MailMessageID) -> HostError {
        HostError(.notFound, "That email isn't in \(id.mailbox.name) any more (it was moved or deleted). Search again for it.")
    }

    public static func timedOut(_ seconds: TimeInterval) -> HostError {
        HostError(.timeout, "Mail took longer than \(Int(seconds)) s to answer. Try a narrower search (a later since, or one mailbox).")
    }
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
