import AppKit
import Foundation
import HostEngine
import HostKit
import MacScripting

/// Their texts, in Messages on the Mac (iMessage, and SMS through their iPhone): `messages_read` reads conversations
/// from Messages' own database, which needs Full Disk Access, and `messages_send` texts someone through the Messages
/// app, which needs Automation for Messages and always waits for their approval, showing who it goes to and what it
/// says. Messages is started hidden when it isn't running, so nothing comes to the front.
public enum MessagesOperations {
    public static let read = "messages_read", send = "messages_send"
    public static let names = [read, send]
    public static let bundleID = "com.apple.MobileSMS"
    static let target = PolicyTarget(bundleID: bundleID, name: "Messages")
    static let channel = ChannelUse(.data, "messages")
    /// How far back reading goes, unless asked, and at most.
    static let days = 14, mostDays = 365
    static let defaultLimit = 30, mostLimit = 200
    static let mostConversations = 20

    public static func register(_ registry: OperationRegistry, names: @escaping @Sendable () -> ContactNames,
                                database: String = FullDiskAccess.home + "/Library/Messages/chat.db",
                                runner: AppleEventRunner = AppleEventRunner(),
                                sender: (@Sendable (String, Recipient) async throws -> Void)? = nil,
                                now: @escaping @Sendable () -> Date = { Date() }) {
        registry.register(OperationSpec(
            name: read, title: "Read texts",
            description: """
            Their texts in Messages (iMessage, and SMS through their iPhone). With nothing else, their recent \
            conversations: who, when, who wrote last, unread, and the last text. with: a person's name, number or email, \
            or a group's name: that conversation's texts, oldest first. search: words to find in their texts. days: how \
            far back (default 14). Each conversation has a chat id for messages_send. Needs Full Disk Access for Hench.
            """,
            inputSchema: Schema.object([
                "with": Schema.string("A person's name, number or email, or a group's name"),
                "search": Schema.string("Words to find in their texts"),
                "days": Schema.integer("How far back, in days (default 14)", minimum: 1, maximum: mostDays),
                "limit": Schema.integer("The most texts to return (default 30)", minimum: 1, maximum: mostLimit),
            ]),
            opClass: .observe, group: .data, readOnly: true, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: read, opClass: .observe, args: args.values, target: target))
            let reader = try open(database)
            let since = now().addingTimeInterval(-Double(try args.optionalInt("days") ?? days) * 86_400)
            let limit = min(try args.optionalInt("limit") ?? defaultLimit, mostLimit)
            let book = MessagesBook(reader: reader, names: names(), since: since)
            let result: JSONValue
            if let search = try args.optionalString("search")?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
                result = ["found": .array(try book.search(search, with: try args.optionalString("with"), limit: limit))]
            } else if let with = try args.optionalString("with")?.trimmingCharacters(in: .whitespacesAndNewlines), !with.isEmpty {
                let chats = try book.conversations(matching: with)
                guard !chats.isEmpty else {
                    throw HostError(.notFound, "No conversation with \(with) in the last \(try args.optionalInt("days") ?? days) days. Try their number or email, or more days.")
                }
                result = ["conversations": .array(try chats.prefix(3).map { try book.texts(in: $0, limit: limit) })]
            } else {
                result = ["conversations": .array(try book.recent(limit: mostConversations))]
            }
            return OperationResult(result, channel: channel)
        }

        registry.register(OperationSpec(
            name: send, title: "Send a text",
            description: """
            Text someone from Messages, as them: to a phone number or email (find it with contacts_search, or \
            messages_read), or to a conversation's chat id from messages_read (for a group). It waits for their \
            approval, which shows who it goes to and the text. Keep it short, in their voice.
            """,
            inputSchema: Schema.object([
                "to": Schema.string("A phone number (with its country code when you know it) or email"),
                "chat": Schema.string("A chat id from messages_read, instead of to: for a group, or the same conversation"),
                "text": Schema.string("What to send"),
            ], required: ["text"]),
            opClass: .data, group: .data
        )) { args, context in
            let text = try args.string("text").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HostError(.invalidArguments, "Say what to send.") }
            guard text.count <= 4000 else { throw HostError(.invalidArguments, "That's too long for a text.") }
            let recipient: Recipient
            if let chat = try args.optionalString("chat")?.trimmingCharacters(in: .whitespaces), !chat.isEmpty {
                guard Recipient.validChat(chat) else { throw HostError(.invalidArguments, "That chat id isn't one messages_read gives.") }
                recipient = .chat(chat)
            } else {
                let to = try args.optionalString("to")?.trimmingCharacters(in: .whitespaces) ?? ""
                guard let handle = Recipient.parse(to) else {
                    throw HostError(.invalidArguments, "to must be a phone number or email. Look them up with contacts_search first.")
                }
                recipient = .handle(handle)
            }
            let who = recipient.describe(names())
            var request = PolicyRequest(op: send, opClass: .data, args: args.values, target: target, risks: [.send])
            request.action = "Text \(who): “\(text.count > 200 ? String(text.prefix(199)) + "…" : text)”"
            try await context.authorize(request)
            if let sender {
                try await sender(text, recipient)
            } else {
                try await sendThroughMessages(text, to: recipient, runner: runner)
            }
            return OperationResult(["sent": true, "to": .string(who), "text": .string(text)], channel: channel)
        }
    }

    /// Who a text goes to: a person's number or email, or an existing conversation.
    public enum Recipient: Equatable, Sendable {
        case handle(String)
        case chat(String)

        /// A phone number ("+61 418 320 762", "(02) 9999-0000": its digits, and + when it has one) or an email.
        static func parse(_ text: String) -> String? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("@") {
                let parts = trimmed.split(separator: "@")
                guard parts.count == 2, parts[1].contains("."), !trimmed.contains(where: { $0.isWhitespace || $0 == "\"" }) else { return nil }
                return trimmed.lowercased()
            }
            guard trimmed.allSatisfy({ $0.isNumber || " +-().".contains($0) }) else { return nil }
            let digits = trimmed.filter(\.isNumber)
            guard (5...15).contains(digits.count) else { return nil }
            return (trimmed.hasPrefix("+") ? "+" : "") + digits
        }

        /// Chat ids as Messages gives them: service;-;handle (one person) or service;+;chat… (a group).
        static func validChat(_ id: String) -> Bool {
            id.count <= 200 && id.split(separator: ";").count == 3 && !id.contains(where: { $0 == "\"" || $0 == "\\" || $0.isNewline })
        }

        func describe(_ names: ContactNames) -> String {
            switch self {
            case .handle(let handle): return names.name(handle).map { "\($0) (\(handle))" } ?? handle
            case .chat(let id):
                let handle = String(id.split(separator: ";").last ?? "")
                return id.contains(";+;") ? "the group conversation" : names.name(handle).map { "\($0) (\(handle))" } ?? handle
            }
        }
    }

    // MARK: Sending

    static func sendThroughMessages(_ text: String, to recipient: Recipient, runner: AppleEventRunner) async throws {
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                throw HostError(.notFound, "Messages isn't on this Mac")
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true
            configuration.addsToRecentItems = false
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            for _ in 0..<40 where !app.isFinishedLaunching { try? await Task.sleep(nanoseconds: 250_000_000) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        switch AutomationConsent.status(for: .bundleID(bundleID)) {
        case .granted, .unknown, .notRunning:
            break
        case .denied:
            throw HostError(.consentRequired, "They refused Hench control of Messages: they can allow it in System Settings › Privacy & Security › Automation")
        default:
            throw HostError(.consentRequired, "Hench isn't allowed to send texts from Messages yet: they can allow it in Hench's Settings on their Mac")
        }
        _ = try await runner.run(script(text, to: recipient), target: .bundleID(bundleID), timeout: 20)
    }

    /// The AppleScript that sends it: to an existing conversation, or to the person on iMessage, falling back to SMS
    /// (through their iPhone) when iMessage won't take them.
    static func script(_ text: String, to recipient: Recipient) -> String {
        let message = literal(text)
        switch recipient {
        case .chat(let id):
            return """
            tell application "Messages"
            	send \(message) to chat id \(literal(id))
            end tell
            """
        case .handle(let handle):
            return """
            tell application "Messages"
            	try
            		set theService to 1st account whose service type = iMessage
            		send \(message) to participant \(literal(handle)) of theService
            	on error errorMessage number errorNumber
            		try
            			set theService to 1st account whose service type = SMS
            		on error
            			error errorMessage number errorNumber
            		end try
            		send \(message) to participant \(literal(handle)) of theService
            	end try
            end tell
            """
        }
    }

    /// An AppleScript string expression: quoted, with line breaks joined in as `linefeed`.
    static func literal(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line in
            "\"" + line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        return lines.joined(separator: " & linefeed & ")
    }

    // MARK: Reading

    static func open(_ database: String) throws -> SQLiteReader {
        do {
            return try SQLiteReader(path: database)
        } catch SQLiteReader.Failure.missing {
            throw HostError(.notFound, "Messages hasn't been used on this Mac")
        } catch {
            throw HostError(.consentRequired, """
                Hench can't read their texts until they turn on Full Disk Access for Hench (System Settings › Privacy & \
                Security › Full Disk Access, or Hench's Settings on their Mac)
                """)
        }
    }
}

/// Messages' database as conversations: who's in each, and their texts.
struct MessagesBook {
    let reader: SQLiteReader
    let names: ContactNames
    let since: Date

    struct Chat {
        var id: Int64
        var guid: String
        var title: String
        var people: [String]
        var group: Bool
    }

    private var sinceValue: Int64 { Int64(since.timeIntervalSinceReferenceDate * 1_000_000_000) }

    private var filter: String {
        (reader.has("message", "associated_message_type") ? " AND m.associated_message_type = 0" : "")
            + (reader.has("message", "item_type") ? " AND m.item_type = 0" : "")
    }

    /// Conversations with texts since `since`, newest first.
    func chats(_ ids: [Int64]? = nil) throws -> [Chat] {
        let only = ids.map { " AND c.ROWID IN (\($0.map(String.init).joined(separator: ",")))" } ?? ""
        let rows = try reader.rows("""
            SELECT c.ROWID AS id, c.guid AS guid, c.chat_identifier AS identifier, c.display_name AS name, c.style AS style,
                   MAX(m.date) AS last
            FROM chat c JOIN chat_message_join cmj ON cmj.chat_id = c.ROWID JOIN message m ON m.ROWID = cmj.message_id
            WHERE m.date > ?\(filter)\(only) GROUP BY c.ROWID ORDER BY last DESC LIMIT 200
            """, [sinceValue])
        guard !rows.isEmpty else { return [] }
        let list = rows.compactMap { $0.int("id") }.map(String.init).joined(separator: ",")
        var members: [Int64: [String]] = [:]
        for row in try reader.rows("SELECT chj.chat_id AS chat, h.id AS handle FROM chat_handle_join chj JOIN handle h ON h.ROWID = chj.handle_id WHERE chj.chat_id IN (\(list))") {
            if let chat = row.int("chat"), let handle = row.string("handle") { members[chat, default: []].append(handle) }
        }
        return rows.compactMap { row in
            guard let id = row.int("id") else { return nil }
            let handles = members[id] ?? []
            let people = handles.map { handle in names.name(handle).map { "\($0) (\(handle))" } ?? handle }
            let named = row.string("name").flatMap { $0.isEmpty ? nil : $0 }
            let title = named ?? (handles.isEmpty ? row.string("identifier") ?? "Conversation"
                                                  : handles.map { names.name($0) ?? $0 }.joined(separator: ", "))
            return Chat(id: id, guid: row.string("guid") ?? row.string("identifier") ?? "", title: title, people: people,
                        group: row.int("style") == 43)
        }
    }

    /// The conversations `who` names: a person (by contact name, number or email) or a group (by its name).
    func conversations(matching who: String) throws -> [Chat] {
        let wanted = who.lowercased()
        let phone = ContactNames.phoneKey(who)
        return try chats().filter { chat in
            if chat.title.lowercased().contains(wanted) { return true }
            return chat.people.contains { person in
                let lower = person.lowercased()
                if lower.contains(wanted) { return true }
                if let phone, ContactNames.phoneKey(lower) == phone { return true }
                return false
            }
        }
        // One-to-one conversations before groups.
        .sorted { !$0.group && $1.group }
    }

    /// A conversation's texts since `since`, oldest first (the newest `limit`).
    func texts(in chat: Chat, limit: Int) throws -> JSONValue {
        let rows = try reader.rows("""
            SELECT m.date AS date, m.is_from_me AS mine, m.text AS text, m.attributedBody AS body, m.cache_has_attachments AS attachment,
                   m.is_read AS read, h.id AS sender
            FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE cmj.chat_id = ? AND m.date > ?\(filter) ORDER BY m.date DESC LIMIT ?
            """, [chat.id, sinceValue, limit])
        return [
            "chat": .string(chat.guid), "title": .string(chat.title), "with": .array(chat.people.map(JSONValue.string)),
            "group": .bool(chat.group), "texts": .array(rows.reversed().map { text($0, group: chat.group) }),
        ]
    }

    /// Recent conversations: who, when, who wrote last, unread texts from them, and the last text.
    func recent(limit: Int) throws -> [JSONValue] {
        let chats = Array(try chats().prefix(limit))
        return try chats.map { chat in
            let last = try reader.rows("""
                SELECT m.date AS date, m.is_from_me AS mine, m.text AS text, m.attributedBody AS body, m.cache_has_attachments AS attachment,
                       m.is_read AS read, h.id AS sender
                FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
                WHERE cmj.chat_id = ? AND m.date > ?\(filter) ORDER BY m.date DESC LIMIT 20
                """, [chat.id, sinceValue])
            let unread = last.prefix { $0.int("mine") == 0 }.filter { $0.int("read") == 0 }.count
            var json: [String: JSONValue] = [
                "chat": .string(chat.guid), "title": .string(chat.title), "group": .bool(chat.group),
                "with": .array(chat.people.map(JSONValue.string)), "unread": .number(Double(unread)),
            ]
            if let latest = last.first {
                json["last_from"] = .string(latest.int("mine") == 1 ? "you" : "them")
                json["last"] = text(latest, group: chat.group)
            }
            return .object(json)
        }
    }

    /// Texts containing `words` (all of them, any case), newest first, optionally only with someone.
    func search(_ words: String, with who: String?, limit: Int) throws -> [JSONValue] {
        let terms = words.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let chats = try who.map { try conversations(matching: $0) } ?? chats()
        guard !chats.isEmpty else { return [] }
        let byID = Dictionary(chats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = try reader.rows("""
            SELECT cmj.chat_id AS chat, m.date AS date, m.is_from_me AS mine, m.text AS text, m.attributedBody AS body,
                   m.cache_has_attachments AS attachment, m.is_read AS read, h.id AS sender
            FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.date > ?\(filter) AND cmj.chat_id IN (\(chats.map { String($0.id) }.joined(separator: ","))) ORDER BY m.date DESC LIMIT 20000
            """, [sinceValue])
        var found: [JSONValue] = []
        for row in rows {
            guard let chatID = row.int("chat"), let chat = byID[chatID], let body = MessagesCollector.text(row) else { continue }
            let lower = body.lowercased()
            guard terms.allSatisfy(lower.contains) else { continue }
            guard case .object(var json) = text(row, group: chat.group) else { continue }
            json["chat"] = .string(chat.guid)
            json["title"] = .string(chat.title)
            found.append(.object(json))
            if found.count >= limit { break }
        }
        return found
    }

    /// One text: who wrote it, when, and what it says.
    func text(_ row: SQLiteReader.Row, group: Bool) -> JSONValue {
        let mine = row.int("mine") == 1
        let from = mine ? "you" : row.string("sender").map { names.name($0) ?? $0 } ?? "them"
        var json: [String: JSONValue] = ["from": .string(from)]
        if let date = row.int("date").map(MessagesCollector.date) {
            json["at"] = .string(ISO8601DateFormatter.string(from: date, timeZone: .autoupdatingCurrent, formatOptions: [.withInternetDateTime]))
        }
        json["text"] = .string(MessagesCollector.text(row) ?? (row.int("attachment") == 1 ? "(an attachment)" : ""))
        if !mine, row.int("read") == 0 { json["unread"] = true }
        return .object(json)
    }
}
