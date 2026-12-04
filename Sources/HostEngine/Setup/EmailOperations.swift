import Foundation
import HostKit
import MacScripting

/// The person's email through the Mail app on this computer, with whatever accounts they added there (Gmail, iCloud,
/// work): find, read, draft, send and reply. Sending and replying carry the send risk, so they wait for the person's
/// approval (on their phone, with the recipients and subject) unless the caller allowed sending. Mail is started
/// hidden when a call needs it; nothing here makes macOS ask the person anything.
enum EmailOperations {
    /// Mail itself, for calls that only read it; sending names the account it goes out from.
    static let mailTarget = PolicyTarget(name: "Mail")
    static let channel = ChannelUse(.scripting, "applescript")
    /// How far back a search looks unless told otherwise.
    static let searchWindow: TimeInterval = 30 * 86_400
    /// Characters of a body email_read returns.
    static let bodyLimit = 20_000

    static func register(_ registry: OperationRegistry, mail: MailScripting) {
        let recipients = Schema.array(Schema.string(), description: "Email addresses (\"Sam Lee <sam@example.com>\" or sam@example.com)")
        let account = Schema.string("The account to send from: its name or address from email_status (Mail's first account by default)")

        registry.register(OperationSpec(
            name: "email_status", title: "Check email",
            description: "Whether email works: Mail on this computer, whether Hench may use it, and its accounts with their addresses and mailbox names (for email_search). Call it when unsure, or after another email tool failed.",
            inputSchema: Schema.object([:]), opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_status", opClass: .data, args: args.values, target: mailTarget))
            let state = mail.availability()
            var result: [String: JSONValue] = ["mail_installed": .bool(state.installed), "mail_running": .bool(state.running),
                                               "control": .string(state.control.rawValue), "ready": false]
            do {
                try await ready(mail)
                let accounts = try await mail.accounts()
                result["control"] = .string(MailAvailability.Control.allowed.rawValue)
                if !state.running { result["started_mail"] = true }
                result["accounts"] = .array(accounts.map(json))
                if accounts.isEmpty {
                    result["next"] = .string(MailFailure.noAccounts.message)
                } else {
                    result["ready"] = true
                }
            } catch let error as HostError where [.consentRequired, .permissionDenied, .notFound, .targetUnavailable].contains(error.code) {
                result["next"] = .string(error.message)
            }
            return OperationResult(.object(result), channel: channel)
        }

        registry.register(OperationSpec(
            name: "email_search", title: "Find email",
            description: "The person's email, newest first: sender, recipients, subject, date, whether it's unread, the start of the body, and an id for email_read and email_reply. query matches words in the sender, subject or body; leave it out for the newest mail. Searches every account's inbox unless account or mailbox says otherwise.",
            inputSchema: Schema.object([
                "query": Schema.string("Words in the sender, subject or body"),
                "account": Schema.string("An account's name or address from email_status"),
                "mailbox": Schema.string("A mailbox name from email_status, such as Sent or [Gmail]/All Mail (the inbox by default)"),
                "unread_only": Schema.boolean("Only unread messages"),
                "since": Schema.string("Only mail received since then: a date (2026-11-01) or ISO 8601 time. Default 30 days ago; go further back only when needed, since longer searches are slower"),
                "limit": Schema.integer("How many (default 10)", minimum: 1, maximum: 50),
            ]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_search", opClass: .data, args: args.values, target: mailTarget))
            let since = try args.optionalString("since").map(date) ?? Date().addingTimeInterval(-searchWindow)
            let limit = min(max(try args.optionalInt("limit") ?? 10, 1), 50)
            try await ready(mail)
            let account = try args.optionalString("account"), mailbox = try args.optionalString("mailbox")
            var boxes: [MailboxRef] = []
            if account != nil || mailbox != nil { boxes = try mailboxes(account: account, mailbox: mailbox, in: try await mail.accounts()) }
            let found = try await mail.search(MailSearch(query: try args.optionalString("query"), mailboxes: boxes,
                                                         unreadOnly: try args.bool("unread_only"), since: since, limit: limit))
            return OperationResult(["messages": .array(found.messages.map(json)), "more": .bool(found.more), "since": .string(iso(since))],
                                   channel: channel)
        }

        registry.register(OperationSpec(
            name: "email_read", title: "Read email",
            description: "One message in full, by its id from email_search: sender, recipients, subject, date, the plain-text body and the names of attached files. Reading doesn't mark it read.",
            inputSchema: Schema.object(["id": Schema.string("From email_search")], required: ["id"]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            let id = try messageID(args, "id")
            try await context.authorize(PolicyRequest(op: "email_read", opClass: .data, args: args.values, target: mailTarget))
            try await ready(mail)
            return OperationResult(json(try await mail.message(id, bodyLimit: bodyLimit)), channel: channel)
        }

        registry.register(OperationSpec(
            name: "email_draft", title: "Draft an email",
            description: "Save a draft in Mail, written as them, without sending it: a new message, or with reply_to (an id from email_search) a reply in that conversation. They can look it over and send it themselves.",
            inputSchema: Schema.object(["to": recipients, "cc": recipients, "bcc": recipients, "subject": Schema.string(), "body": Schema.string("Plain text"),
                                        "account": account, "reply_to": Schema.string("An id from email_search, to draft a reply"),
                                        "reply_all": Schema.boolean("With reply_to: reply to everyone on the message")], required: ["body"]),
            opClass: .data, group: .data
        )) { args, context in
            let body = try args.string("body")
            let replyTo = try args.optionalString("reply_to").map { _ in try messageID(args, "reply_to") }
            try await context.authorize(PolicyRequest(op: "email_draft", opClass: .data, args: args.values, target: mailTarget))
            try await ready(mail)
            if let replyTo {
                try await mail.reply(to: replyTo, body: body, replyAll: try args.bool("reply_all"), send: false)
                return OperationResult(["saved": true, "mailbox": "Drafts", "reply_to": .string(replyTo.token)], channel: channel)
            }
            let from = try sender(try args.optionalString("account"), in: try await mail.accounts())
            try await mail.compose(try outgoing(args, sender: from.line), send: false)
            return OperationResult(["saved": true, "mailbox": "Drafts", "account": .string(from.account.name)], channel: channel)
        }

        registry.register(OperationSpec(
            name: "email_send", title: "Send an email",
            description: "Send an email from Mail, written as them. It waits for their approval, which shows the recipients and subject.",
            inputSchema: Schema.object(["to": Schema.array(Schema.string(), description: "Email addresses", minItems: 1), "cc": recipients, "bcc": recipients,
                                        "subject": Schema.string(), "body": Schema.string("Plain text"), "account": account],
                                       required: ["to", "subject", "body"]),
            opClass: .data, group: .data
        )) { args, context in
            let to = try args.strings("to")
            guard !to.isEmpty else { throw HostError(.invalidArguments, "Say who it goes to.") }
            let subject = try args.string("subject"), body = try args.string("body")
            _ = try outgoing(args, sender: nil)
            // Reading Mail's accounts first (to name the one it goes out from) is checked as the read it is; sending
            // is checked after, with the send risk.
            try await context.authorize(PolicyRequest(op: "email_status", opClass: .data, target: mailTarget))
            try await ready(mail)
            let from = try sender(try args.optionalString("account"), in: try await mail.accounts())
            var request = PolicyRequest(op: "email_send", opClass: .data, args: args.values, target: PolicyTarget(name: from.account.displayName),
                                        risks: [.send])
            request.action = describe(to: to + (try args.strings("cc")), subject: subject, body: body)
            try await context.authorize(request)
            try await mail.compose(try outgoing(args, sender: from.line), send: true)
            return OperationResult(["sent": true, "from": .string(from.line ?? from.account.name), "to": .array(to.map(JSONValue.string)),
                                    "subject": .string(subject)], channel: channel)
        }

        registry.register(OperationSpec(
            name: "email_reply", title: "Reply to an email",
            description: "Reply to a message (id from email_search) from the account it came to, written as them: to the sender, or to everyone on it with reply_all. It waits for their approval, which shows who it goes to.",
            inputSchema: Schema.object(["id": Schema.string("From email_search"), "body": Schema.string("Plain text"),
                                        "reply_all": Schema.boolean("Reply to everyone on the message")], required: ["id", "body"]),
            opClass: .data, group: .data
        )) { args, context in
            let id = try messageID(args, "id")
            let body = try args.string("body"), replyAll = try args.bool("reply_all")
            // Reading the message first (to show who the reply goes to) is checked as the read it is; sending is checked
            // after, with the send risk.
            try await context.authorize(PolicyRequest(op: "email_read", opClass: .data, args: ["id": .string(id.token)], target: mailTarget))
            try await ready(mail)
            let original = try await mail.message(id, bodyLimit: 0)
            let accounts = try await mail.accounts()
            let account = accounts.first { $0.key == id.mailbox.account } ?? accounts.first { $0.name == original.account }
            let to = replyRecipients(original, replyAll: replyAll, own: accounts.flatMap(\.addresses))
            var request = PolicyRequest(op: "email_reply", opClass: .data, args: args.values,
                                        target: PolicyTarget(name: account?.displayName ?? "Mail"), risks: [.send])
            request.action = describe(to: to, subject: original.subject, body: body, reply: true)
            try await context.authorize(request)
            try await mail.reply(to: id, body: body, replyAll: replyAll, send: true)
            return OperationResult(["sent": true, "to": .array(to.map(JSONValue.string)), "subject": .string(original.subject)], channel: channel)
        }
    }

    // MARK: Mail

    /// Mail ready for a call: installed, Hench allowed to control it, and running (started hidden when it isn't).
    static func ready(_ mail: MailScripting) async throws {
        let state = mail.availability()
        guard state.installed else { throw MailFailure.notInstalled }
        switch state.control {
        case .refused: throw MailFailure.notAllowed
        case .notAsked: throw MailFailure.notAsked
        case .allowed, .unknown: break
        }
        if !state.running { try await mail.launch() }
    }

    /// The account a call names, by its name in Mail, one of its addresses, or "Gmail".
    static func account(_ query: String, in accounts: [MailAccount]) throws -> MailAccount {
        let wanted = query.trimmingCharacters(in: .whitespaces).lowercased()
        let address = MailAddress(parsing: wanted).address
        if let found = accounts.first(where: { $0.name.lowercased() == wanted || $0.addresses.contains { $0.lowercased() == address } })
            ?? accounts.first(where: { $0.displayName.lowercased() == wanted }) {
            return found
        }
        let names = accounts.map(\.name).joined(separator: ", ")
        throw HostError(.notFound, accounts.isEmpty ? MailFailure.noAccounts.message : "Mail has no account called \(query). Its accounts: \(names).")
    }

    /// The mailboxes a search covers: the named mailbox in the named account (or in every account), or the account's
    /// inbox.
    static func mailboxes(account name: String?, mailbox: String?, in accounts: [MailAccount]) throws -> [MailboxRef] {
        guard !accounts.isEmpty else { throw MailFailure.noAccounts }
        let scope = try name.map { [try account($0, in: accounts)] } ?? accounts.filter(\.enabled)
        guard let mailbox else {
            return try scope.map { account in
                guard let inbox = account.inbox else { throw HostError(.notFound, "\(account.name) has no inbox in Mail.") }
                return inbox
            }
        }
        let wanted = mailbox.lowercased()
        let exact = scope.flatMap { $0.mailboxes.filter { $0.name.lowercased() == wanted } }
        let found = exact.isEmpty ? scope.flatMap { $0.mailboxes.filter { $0.path.last?.lowercased() == wanted } } : exact
        guard !found.isEmpty else {
            throw HostError(.notFound, "Mail has no mailbox called \(mailbox)\(name.map { " in \($0)" } ?? ""). email_status lists them.")
        }
        return found
    }

    /// The account a message goes out from (the named one, or Mail's first enabled one) and its From line.
    static func sender(_ name: String?, in accounts: [MailAccount]) throws -> (account: MailAccount, line: String?) {
        guard let first = accounts.first(where: \.enabled) ?? accounts.first else { throw MailFailure.noAccounts }
        guard let name else { return (first, first.sender()) }
        let account = try account(name, in: accounts)
        let address = MailAddress(parsing: name).address.lowercased()
        return (account, account.sender(address: account.addresses.first { $0.lowercased() == address }))
    }

    static func outgoing(_ args: Arguments, sender: String?) throws -> OutgoingMail {
        func addresses(_ key: String) throws -> [MailAddress] {
            try args.strings(key).map { text in
                let address = MailAddress(parsing: text)
                guard address.isValid else { throw HostError(.invalidArguments, "\(text) isn't an email address.") }
                return address
            }
        }
        return OutgoingMail(to: try addresses("to"), cc: try addresses("cc"), bcc: try addresses("bcc"), subject: try args.optionalString("subject") ?? "",
                            body: try args.string("body"), sender: sender)
    }

    static func messageID(_ args: Arguments, _ key: String) throws -> MailMessageID {
        guard let id = MailMessageID(token: try args.string(key)) else {
            throw HostError(.invalidArguments, "\(key) isn't an email id; use one from email_search.")
        }
        return id
    }

    /// Who a reply goes to: whoever the message asks replies to go to (or its sender), and for reply-all everyone else
    /// on it, never the person's own addresses.
    static func replyRecipients(_ message: MailMessage, replyAll: Bool, own: [String]) -> [String] {
        let mine = Set(own.map { $0.lowercased() })
        let first = (message.replyTo?.isEmpty == false ? message.replyTo : nil) ?? message.from
        var seen = Set<String>()
        let everyone = [first] + (replyAll ? message.to + message.cc : [])
        let chosen = everyone.filter { text in
            let address = MailAddress(parsing: text).address.lowercased()
            return !address.isEmpty && !mine.contains(address) && seen.insert(address).inserted
        }
        return chosen.isEmpty ? [first] : chosen
    }

    // MARK: Wording

    /// For the approval: who it goes to, the subject, and how it starts.
    static func describe(to: [String], subject: String?, body: String, reply: Bool = false) -> String {
        let who = to.isEmpty ? (reply ? "Reply to the sender" : "Email") : "\(reply ? "Reply" : "Email") to \(to.prefix(3).joined(separator: ", "))\(to.count > 3 ? " and \(to.count - 3) more" : "")"
        let opening = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? body
        let preview = opening.count > 90 ? String(opening.prefix(89)) + "…" : opening
        if let subject, !subject.isEmpty { return "\(who): “\(subject)”. \(preview)" }
        return "\(who): \(preview)"
    }

    /// A date as a call gives it: 2026-11-01 (midnight here) or an ISO 8601 time.
    static func date(_ text: String) throws -> Date {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: trimmed) { return date }
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        if let date = day.date(from: trimmed) { return date }
        throw HostError(.invalidArguments, "since must be a date such as 2026-11-01 or a time such as 2026-11-01T09:00:00Z.")
    }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    static func json(_ account: MailAccount) -> JSONValue {
        var object: [String: JSONValue] = ["name": .string(account.name), "addresses": .array(account.addresses.map(JSONValue.string)),
                                           "mailboxes": .array(account.mailboxes.map { .string($0.name) })]
        if account.displayName != account.name { object["service"] = .string(account.displayName) }
        if !account.enabled { object["enabled"] = false }
        return .object(object)
    }

    static func json(_ envelope: MailEnvelope) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(envelope.id.token), "account": .string(envelope.account), "mailbox": .string(envelope.id.mailbox.name),
                                           "from": .string(envelope.from), "to": .array(envelope.to.map(JSONValue.string)),
                                           "subject": .string(envelope.subject), "unread": .bool(envelope.unread)]
        if let date = envelope.date { object["date"] = .string(iso(date)) }
        if !envelope.snippet.isEmpty { object["snippet"] = .string(envelope.snippet) }
        return .object(object)
    }

    static func json(_ message: MailMessage) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(message.id.token), "account": .string(message.account), "mailbox": .string(message.id.mailbox.name),
            "from": .string(message.from), "to": .array(message.to.map(JSONValue.string)), "subject": .string(message.subject),
            "unread": .bool(message.unread), "body": .string(message.body),
            "attachments": .array(message.attachments.map { attachment in
                var file: [String: JSONValue] = ["name": .string(attachment.name)]
                if let type = attachment.type { file["type"] = .string(type) }
                if let size = attachment.size { file["size"] = .number(Double(size)) }
                return .object(file)
            }),
        ]
        if !message.cc.isEmpty { object["cc"] = .array(message.cc.map(JSONValue.string)) }
        if let replyTo = message.replyTo, !replyTo.isEmpty, replyTo != message.from { object["reply_to"] = .string(replyTo) }
        if let date = message.date { object["date"] = .string(iso(date)) }
        if let length = message.bodyLength { object["body_cut"] = .string("The body was cut at \(message.body.count) of \(length) characters.") }
        return .object(object)
    }
}
