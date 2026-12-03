import Foundation
import HostKit

/// The person's email (Gmail, through Composio): find, read, draft, send and reply. Sending and replying carry the
/// send risk, so they wait for the person's approval (on their phone, with the recipient and subject) unless the
/// caller allowed sending.
enum EmailOperations {
    static let gmail = PolicyTarget(name: "Gmail")

    static func register(_ registry: OperationRegistry, client: @escaping @Sendable () -> ComposioClient?) {
        func connected() throws -> ComposioClient {
            guard let client = client() else {
                throw HostError(.consentRequired, "Email isn't set up in Aero on this Mac yet. To set it up, the person runs Aero.app/Contents/MacOS/Aero composio-key set on the Mac with a Composio API key, then connects Gmail.")
            }
            return client
        }
        let recipients = Schema.array(Schema.string(), description: "Email addresses")

        registry.register(OperationSpec(
            name: "email_status", title: "Check email",
            description: "Whether the person's Gmail is connected, and its address. Call it before other email tools when unsure.",
            inputSchema: Schema.object([:]), opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_status", opClass: .data, args: args.values, target: gmail))
            let client = try connected()
            let status = try await client.connectionStatus(toolkit: "gmail")
            var result: [String: JSONValue] = ["connected": .bool(status == "ACTIVE"), "status": status.map(JSONValue.string) ?? "NONE"]
            if status == "ACTIVE", let profile = try? await client.execute("GMAIL_GET_PROFILE", [:]) {
                result["address"] = profile["emailAddress"] ?? profile["response_data"]?["emailAddress"] ?? .null
            } else if status != "ACTIVE" {
                result["next"] = "Call email_connect and send them the link."
            }
            return OperationResult(.object(result), channel: ChannelUse(.data, "composio"))
        }

        registry.register(OperationSpec(
            name: "email_connect", title: "Connect email",
            description: "A link where the person connects their Gmail (Google's own sign-in, through Composio). Send them the link in your reply; after they say they're done, check email_status.",
            inputSchema: Schema.object([:]), opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_connect", opClass: .data, args: args.values, target: gmail))
            let link = try await connected().connectLink(toolkit: "gmail")
            return OperationResult(["link": .string(link)], channel: ChannelUse(.data, "composio"))
        }

        registry.register(OperationSpec(
            name: "email_search", title: "Find email",
            description: "The person's email messages matching a Gmail search (from:, to:, subject:, is:unread, newer_than:2d, label:, has:attachment…; empty for the newest), newest first, with sender, subject, date, a preview and ids for email_read and email_reply.",
            inputSchema: Schema.object([
                "query": Schema.string("Gmail search syntax"),
                "max_results": Schema.integer("How many (default 10)", minimum: 1, maximum: 50),
                "page_token": Schema.string("From the last result, for the next page"),
            ]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_search", opClass: .data, args: args.values, target: gmail))
            var arguments: [String: JSONValue] = ["query": .string(try args.optionalString("query") ?? ""),
                                                  "max_results": .number(Double(try args.optionalInt("max_results") ?? 10))]
            if let page = try args.optionalString("page_token") { arguments["page_token"] = .string(page) }
            let data = try await connected().execute("GMAIL_FETCH_EMAILS", arguments)
            return OperationResult(compact(data, textLimit: 1500), channel: ChannelUse(.data, "composio"))
        }

        registry.register(OperationSpec(
            name: "email_read", title: "Read email",
            description: "One message in full (message_id), or a whole conversation (thread_id), from email_search.",
            inputSchema: Schema.object(["message_id": Schema.string(), "thread_id": Schema.string()]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_read", opClass: .data, args: args.values, target: gmail))
            let data: JSONValue
            if let thread = try args.optionalString("thread_id") {
                data = try await connected().execute("GMAIL_FETCH_MESSAGE_BY_THREAD_ID", ["thread_id": .string(thread)])
            } else if let message = try args.optionalString("message_id") {
                data = try await connected().execute("GMAIL_FETCH_MESSAGE_BY_MESSAGE_ID", ["message_id": .string(message)])
            } else {
                throw HostError(.invalidArguments, "Give message_id or thread_id.")
            }
            return OperationResult(compact(data, textLimit: 20000), channel: ChannelUse(.data, "composio"))
        }

        registry.register(OperationSpec(
            name: "email_draft", title: "Draft an email",
            description: "Save a draft in the person's Gmail, written as them (thread_id makes it a reply in that conversation). Nothing is sent: they can look it over and send it themselves.",
            inputSchema: Schema.object(["to": recipients, "cc": recipients, "bcc": recipients, "subject": Schema.string(), "body": Schema.string("Plain text"),
                                        "thread_id": Schema.string()], required: ["body"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "email_draft", opClass: .data, args: args.values, target: gmail))
            var arguments = try message(args, body: "body")
            if let thread = try args.optionalString("thread_id") { arguments["thread_id"] = .string(thread) }
            let data = try await connected().execute("GMAIL_CREATE_EMAIL_DRAFT", arguments)
            return OperationResult(compact(data, textLimit: 500), channel: ChannelUse(.data, "composio"))
        }

        registry.register(OperationSpec(
            name: "email_send", title: "Send an email",
            description: "Send an email from the person's Gmail, written as them. It waits for their approval, which shows the recipients and subject.",
            inputSchema: Schema.object(["to": Schema.array(Schema.string(), description: "Email addresses", minItems: 1), "cc": recipients, "bcc": recipients,
                                        "subject": Schema.string(), "body": Schema.string("Plain text")], required: ["to", "subject", "body"]),
            opClass: .data, group: .data
        )) { args, context in
            let to = try args.strings("to")
            guard !to.isEmpty else { throw HostError(.invalidArguments, "Say who it goes to.") }
            var request = PolicyRequest(op: "email_send", opClass: .data, args: args.values, target: gmail, risks: [.send])
            request.action = describe(to: to + (try args.strings("cc")), subject: try args.optionalString("subject"), body: try args.string("body"))
            try await context.authorize(request)
            let data = try await connected().execute("GMAIL_SEND_EMAIL", try message(args, body: "body"))
            return OperationResult(compact(data, textLimit: 500), channel: ChannelUse(.data, "composio"))
        }

        registry.register(OperationSpec(
            name: "email_reply", title: "Reply to an email",
            description: "Reply in a conversation (thread_id from email_search), from the person's Gmail, written as them. to defaults to the sender. It waits for their approval, which shows who it goes to.",
            inputSchema: Schema.object(["thread_id": Schema.string(), "body": Schema.string("Plain text"), "to": recipients, "cc": recipients, "bcc": recipients],
                                       required: ["thread_id", "body"]),
            opClass: .data, group: .data
        )) { args, context in
            let to = try args.strings("to")
            var request = PolicyRequest(op: "email_reply", opClass: .data, args: args.values, target: gmail, risks: [.send])
            request.action = describe(to: to + (try args.strings("cc")), subject: nil, body: try args.string("body"), reply: true)
            try await context.authorize(request)
            var arguments = try message(args, body: "message_body")
            arguments["subject"] = nil
            arguments["thread_id"] = .string(try args.string("thread_id"))
            let data = try await connected().execute("GMAIL_REPLY_TO_THREAD", arguments)
            return OperationResult(compact(data, textLimit: 500), channel: ChannelUse(.data, "composio"))
        }
    }

    /// The message fields as Composio's Gmail tools take them: the first recipient, the others, cc and bcc.
    static func message(_ args: Arguments, body: String) throws -> [String: JSONValue] {
        var arguments: [String: JSONValue] = [body: .string(try args.string("body")), "is_html": false]
        let to = try args.strings("to")
        if let first = to.first { arguments["recipient_email"] = .string(first) }
        if to.count > 1 { arguments["extra_recipients"] = .array(to.dropFirst().map(JSONValue.string)) }
        for key in ["cc", "bcc"] {
            let addresses = try args.strings(key)
            if !addresses.isEmpty { arguments[key] = .array(addresses.map(JSONValue.string)) }
        }
        if let subject = try args.optionalString("subject") { arguments["subject"] = .string(subject) }
        return arguments
    }

    /// For the approval: who it goes to, the subject, and how it starts.
    static func describe(to: [String], subject: String?, body: String, reply: Bool = false) -> String {
        let who = to.isEmpty ? (reply ? "Reply to the sender" : "Email") : "\(reply ? "Reply" : "Email") to \(to.prefix(3).joined(separator: ", "))\(to.count > 3 ? " and \(to.count - 3) more" : "")"
        let opening = body.split(whereSeparator: \.isNewline).first.map(String.init) ?? body
        let preview = opening.count > 90 ? String(opening.prefix(89)) + "…" : opening
        if let subject, !subject.isEmpty { return "\(who): “\(subject)”. \(preview)" }
        return "\(who): \(preview)"
    }

    /// Composio's answer, small enough for a planner: no raw MIME parts, and long text cut.
    static func compact(_ value: JSONValue, textLimit: Int) -> JSONValue {
        switch value {
        case .object(let object):
            var kept: [String: JSONValue] = [:]
            for (key, item) in object where !["payload", "raw", "sizeEstimate", "historyId"].contains(key) {
                kept[key] = compact(item, textLimit: textLimit)
            }
            return .object(kept)
        case .array(let items):
            return .array(items.map { compact($0, textLimit: textLimit) })
        case .string(let text) where text.count > textLimit:
            return .string(String(text.prefix(textLimit)) + "…(cut; \(text.count) characters in all)")
        default:
            return value
        }
    }
}
