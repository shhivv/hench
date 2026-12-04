import Foundation

// What the person does on their Mac, read from the apps' own databases: texts (Messages), mail (Mail), notes (Notes)
// and browsing (Safari and Chromium browsers). Messages, Mail, Notes and Safari need Full Disk Access; without it they
// are skipped, and Hench says it can't see them yet. Each is quiet: a new text or page isn't logged as a change (the
// "what's going on" block shows the latest), and what falls out of the window read is forgotten.

/// Names for phone numbers and email addresses, from the person's contacts in the store.
public struct ContactNames: Sendable {
    var byKey: [String: String] = [:]

    public init(_ people: [ContextFact]) {
        for person in people {
            for email in (person.details["emails"] ?? "").split(separator: ",") {
                byKey[email.trimmingCharacters(in: .whitespaces).lowercased()] = person.title
            }
            for phone in (person.details["phones"] ?? "").split(separator: ",") {
                if let key = Self.phoneKey(String(phone)) { byKey[key] = person.title }
            }
        }
    }

    /// The last 9 digits: the same number written with or without its country code.
    static func phoneKey(_ text: String) -> String? {
        let digits = text.filter(\.isNumber)
        return digits.count >= 7 ? String(digits.suffix(9)) : nil
    }

    /// The contact's name for a number or address, if they're in Contacts.
    public func name(_ handle: String) -> String? {
        if handle.contains("@") { return byKey[handle.lowercased()] }
        return Self.phoneKey(handle).flatMap { byKey[$0] }
    }
}

/// Conversations in Messages with texts in the last 30 days: who, when, who wrote last, and the last few texts.
public struct MessagesCollector: ContextCollector {
    public let source = "messages"
    static let days = 30
    static let mostChats = 60
    static let kept = 6
    let path: String
    let names: @Sendable () -> ContactNames

    public init(path: String = FullDiskAccess.home + "/Library/Messages/chat.db", names: @escaping @Sendable () -> ContactNames) {
        self.path = path
        self.names = names
    }

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        let scope = ContextScope(kinds: [.conversation], quiet: true)
        let reader: SQLiteReader
        do { reader = try SQLiteReader(path: path) } catch SQLiteReader.Failure.missing { return (scope, []) } catch { return nil }
        // Message times are nanoseconds since 2001.
        let since = Int64(now.addingTimeInterval(-Double(Self.days) * 86_400).timeIntervalSinceReferenceDate * 1_000_000_000)
        let filter = (reader.has("message", "associated_message_type") ? " AND m.associated_message_type = 0" : "")
            + (reader.has("message", "item_type") ? " AND m.item_type = 0" : "")
        guard let messages = try? reader.rows("""
            SELECT cmj.chat_id AS chat, m.date AS date, m.is_from_me AS mine, m.text AS text, m.attributedBody AS body,
                   m.cache_has_attachments AS attachment, h.id AS sender
            FROM message m JOIN chat_message_join cmj ON cmj.message_id = m.ROWID LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE m.date > ?\(filter) ORDER BY m.date DESC LIMIT 5000
            """, [since]) else { return nil }
        var order: [Int64] = []
        var byChat: [Int64: [SQLiteReader.Row]] = [:]
        for message in messages {
            guard let chat = message.int("chat") else { continue }
            if byChat[chat] == nil {
                guard order.count < Self.mostChats else { continue }
                order.append(chat)
            }
            byChat[chat, default: []].append(message)
        }
        guard !order.isEmpty else { return (scope, []) }
        let ids = order.map(String.init).joined(separator: ",")
        let chats = Dictionary(((try? reader.rows("SELECT ROWID AS id, chat_identifier AS identifier, display_name AS name, style FROM chat WHERE ROWID IN (\(ids))")) ?? [])
            .compactMap { row in row.int("id").map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
        var members: [Int64: [String]] = [:]
        for row in (try? reader.rows("SELECT chj.chat_id AS chat, h.id AS handle FROM chat_handle_join chj JOIN handle h ON h.ROWID = chj.handle_id WHERE chj.chat_id IN (\(ids))")) ?? [] {
            if let chat = row.int("chat"), let handle = row.string("handle") { members[chat, default: []].append(handle) }
        }
        let names = names()
        let observed: [ContextObservation] = order.compactMap { chat in
            guard let texts = byChat[chat], let latest = texts.first, let info = chats[chat] else { return nil }
            let people = (members[chat] ?? []).map { names.name($0) ?? $0 }
            let group = info.int("style") == 43
            let title = info.string("name") ?? (people.isEmpty ? info.string("identifier") ?? "Conversation" : people.joined(separator: ", "))
            let recent = texts.prefix(Self.kept).reversed().map { text -> String in
                let who = text.int("mine") == 1 ? "You" : group ? (text.string("sender").map { names.name($0) ?? $0 } ?? "Them") : "Them"
                let body = Self.text(text) ?? (text.int("attachment") == 1 ? "(attachment)" : "")
                return "\(who): \(body.replacingOccurrences(of: "\n", with: " ").prefix(160))"
            }
            return ContextObservation(
                ref: info.string("identifier") ?? String(chat), kind: .conversation, title: title,
                details: ["with": people.joined(separator: ", "), "group": group ? "yes" : "",
                          "last_from": latest.int("mine") == 1 ? "you" : "them", "texts_30_days": String(texts.count),
                          "recent": recent.joined(separator: " | ")],
                start: latest.int("date").map(Self.date)
            )
        }
        return (scope, observed)
    }

    static func date(_ value: Int64) -> Date {
        // Nanoseconds since 2001; seconds before High Sierra.
        Date(timeIntervalSinceReferenceDate: value > 1_000_000_000_000 ? Double(value) / 1_000_000_000 : Double(value))
    }

    static func text(_ row: SQLiteReader.Row) -> String? {
        if let text = row.string("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text != "\u{FFFC}" { return text }
        return row.data("body").flatMap(attributedBodyText)
    }

    /// The text in a message's attributedBody (an archived NSAttributedString, which newer Messages keeps instead of
    /// `text`): the string after "NSString", length-prefixed.
    static func attributedBodyText(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard bytes.count > marker.count,
              let found = (0...(bytes.count - marker.count)).first(where: { Array(bytes[$0..<($0 + marker.count)]) == marker }) else { return nil }
        var index = found + marker.count
        let limit = min(bytes.count, index + 12)
        while index < limit, bytes[index] != 0x2B { index += 1 }
        index += 1
        guard index < bytes.count else { return nil }
        var length = Int(bytes[index])
        index += 1
        if length == 0x81 {
            guard index + 2 <= bytes.count else { return nil }
            length = Int(bytes[index]) | Int(bytes[index + 1]) << 8
            index += 2
        } else if length == 0x82 {
            guard index + 4 <= bytes.count else { return nil }
            length = Int(bytes[index]) | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2]) << 16 | Int(bytes[index + 3]) << 24
            index += 4
        }
        guard length > 0, index + length <= bytes.count else { return nil }
        let text = String(decoding: bytes[index..<(index + length)], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Mail in the inboxes and sent mailboxes of Apple Mail over the last 14 days, from Mail's own index: who, subject,
/// read or not, flagged, and the first lines.
public struct MailCollector: ContextCollector {
    public let source = "mail"
    static let days = 14
    static let most = 300
    let folder: String

    public init(folder: String = FullDiskAccess.home + "/Library/Mail") {
        self.folder = folder
    }

    /// The newest version's index (~/Library/Mail/V10/MailData/Envelope Index).
    func indexPath() -> String? {
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let newest = versions.filter { $0.hasPrefix("V") }.max { (Int($0.dropFirst()) ?? 0) < (Int($1.dropFirst()) ?? 0) }
        return newest.map { "\(folder)/\($0)/MailData/Envelope Index" }
    }

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        let scope = ContextScope(kinds: [.email], quiet: true)
        if access(folder, F_OK) != 0, errno == ENOENT { return (scope, []) }
        guard let path = indexPath() else { return nil }
        let reader: SQLiteReader
        do { reader = try SQLiteReader(path: path) } catch SQLiteReader.Failure.missing { return (scope, []) } catch { return nil }
        let summaries = reader.has("messages", "summary")
        let since = Int64(now.addingTimeInterval(-Double(Self.days) * 86_400).timeIntervalSince1970)
        guard let rows = try? reader.rows("""
            SELECT m.ROWID AS id, m.date_received AS date, m.read AS read, m.flagged AS flagged, a.address AS address,
                   a.comment AS name, s.subject AS subject, mb.url AS mailbox\(summaries ? ", su.summary AS summary" : "")
            FROM messages m LEFT JOIN addresses a ON a.ROWID = m.sender LEFT JOIN subjects s ON s.ROWID = m.subject
            LEFT JOIN mailboxes mb ON mb.ROWID = m.mailbox\(summaries ? " LEFT JOIN summaries su ON su.ROWID = m.summary" : "")
            WHERE m.date_received > ? AND m.deleted = 0 ORDER BY m.date_received DESC LIMIT 2000
            """, [since]) else { return nil }
        let kept = rows.compactMap { row -> (SQLiteReader.Row, String)? in
            guard let box = row.string("mailbox").flatMap(Self.mailbox) else { return nil }
            return (row, box)
        }.prefix(Self.most)
        let sent = kept.filter { $0.1 == "sent" }.compactMap { $0.0.int("id") }
        var recipients: [Int64: [String]] = [:]
        if !sent.isEmpty {
            let sql = "SELECT r.message AS message, a.address AS address, a.comment AS name FROM recipients r JOIN addresses a ON a.ROWID = r.address WHERE r.message IN (\(sent.map(String.init).joined(separator: ",")))"
            for row in (try? reader.rows(sql)) ?? [] {
                if let message = row.int("message"), let address = row.string("address") { recipients[message, default: []].append(row.string("name") ?? address) }
            }
        }
        let observed = kept.compactMap { row, box -> ContextObservation? in
            guard let id = row.int("id") else { return nil }
            let from = [row.string("name"), row.string("address").map { "<\($0)>" }].compactMap { $0 }.joined(separator: " ")
            return ContextObservation(
                ref: String(id), kind: .email, title: row.string("subject") ?? "(No subject)",
                details: ["from": from, "mailbox": box, "to": (recipients[id] ?? []).prefix(5).joined(separator: ", "),
                          "read": row.int("read") == 1 ? "yes" : "no", "flagged": row.int("flagged") == 1 ? "yes" : "",
                          "summary": String((row.string("summary") ?? "").replacingOccurrences(of: "\n", with: " ").prefix(240))],
                start: row.double("date").map { Date(timeIntervalSince1970: $0) }
            )
        }
        return (scope, Array(observed))
    }

    /// "inbox" or "sent" from a mailbox's URL (imap://…/INBOX, ews://…/Sent%20Items); nil for the rest.
    static func mailbox(_ url: String) -> String? {
        let last = (url.split(separator: "/").last.map(String.init) ?? "").removingPercentEncoding?.lowercased() ?? ""
        if last == "inbox" { return "inbox" }
        if last.hasPrefix("sent") { return "sent" }
        return nil
    }
}

/// Notes edited in the last 60 days: title, folder, the first lines. Read only with Full Disk Access (otherwise reading
/// Notes' data would make macOS ask about it).
public struct NotesCollector: ContextCollector {
    public let source = "notes"
    static let days = 60
    let path: String
    let allowed: @Sendable () -> Bool

    public init(path: String = FullDiskAccess.home + "/Library/Group Containers/group.com.apple.notes/NoteStore.sqlite",
                allowed: @escaping @Sendable () -> Bool = { FullDiskAccess.granted }) {
        self.path = path
        self.allowed = allowed
    }

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        let scope = ContextScope(kinds: [.note], quiet: true)
        guard allowed() else { return nil }
        let reader: SQLiteReader
        do { reader = try SQLiteReader(path: path) } catch SQLiteReader.Failure.missing { return (scope, []) } catch { return nil }
        let table = "ZICCLOUDSYNCINGOBJECT"
        guard reader.has(table, "ZTITLE1"), reader.has(table, "ZMODIFICATIONDATE1") else { return (scope, []) }
        let since = now.addingTimeInterval(-Double(Self.days) * 86_400).timeIntervalSinceReferenceDate
        let folder = reader.has(table, "ZFOLDER") && reader.has(table, "ZTITLE2")
        let deleted = reader.has(table, "ZMARKEDFORDELETION") ? " AND (n.ZMARKEDFORDELETION IS NULL OR n.ZMARKEDFORDELETION = 0)" : ""
        guard let rows = try? reader.rows("""
            SELECT n.Z_PK AS id, n.ZTITLE1 AS title, n.ZSNIPPET AS snippet, n.ZMODIFICATIONDATE1 AS modified\(folder ? ", f.ZTITLE2 AS folder" : "")
            FROM \(table) n\(folder ? " LEFT JOIN \(table) f ON f.Z_PK = n.ZFOLDER" : "")
            WHERE n.ZTITLE1 IS NOT NULL AND n.ZMODIFICATIONDATE1 > ?\(deleted) ORDER BY n.ZMODIFICATIONDATE1 DESC LIMIT 200
            """, [since]) else { return nil }
        let observed = rows.compactMap { row -> ContextObservation? in
            guard let id = row.int("id"), let title = row.string("title"), row.string("folder") != "Recently Deleted" else { return nil }
            return ContextObservation(
                ref: String(id), kind: .note, title: title,
                details: ["folder": row.string("folder") ?? "", "snippet": String((row.string("snippet") ?? "").prefix(240))],
                start: row.double("modified").map { Date(timeIntervalSinceReferenceDate: $0) }
            )
        }
        return (scope, observed)
    }
}

/// Pages visited in the last 3 days, in Safari and in Chrome, Arc, Brave, Edge, Chromium and Vivaldi (every profile):
/// title, site, when, how often. macOS guards Safari's and most browsers' data: without Full Disk Access, what it
/// guards is skipped, and when that leaves nothing, the source can't be read.
public struct BrowsingCollector: ContextCollector {
    public let source = "browsing"
    static let days = 3
    static let most = 200
    /// Chromium browsers' folders in Application Support, and their names.
    static let chromium: [(folder: String, name: String)] = [
        ("Google/Chrome", "Chrome"), ("Arc/User Data", "Arc"), ("BraveSoftware/Brave-Browser", "Brave"),
        ("Microsoft Edge", "Edge"), ("Chromium", "Chromium"), ("Vivaldi", "Vivaldi"),
    ]
    let home: String
    let report: @Sendable (String) -> Void

    /// `report` hears why a browser's history couldn't be read.
    public init(home: String = FullDiskAccess.home, report: @escaping @Sendable (String) -> Void = { _ in }) {
        self.home = home
        self.report = report
    }

    public func collect(now: Date) async -> (scope: ContextScope, observed: [ContextObservation])? {
        let cutoff = now.addingTimeInterval(-Double(Self.days) * 86_400)
        var pages: [String: (title: String, browser: String, at: Date, visits: Int)] = [:]
        var blocked: [String] = []
        func add(_ url: String, _ title: String?, _ browser: String, _ at: Date, _ visits: Int) {
            guard let clean = Self.clean(url) else { return }
            if let existing = pages[clean], existing.at >= at { return }
            pages[clean] = ((title?.isEmpty == false ? title! : Self.site(clean)), browser, at, visits)
        }
        for browser in Self.chromium {
            let root = "\(home)/Library/Application Support/\(browser.folder)"
            let profiles: [String]
            do {
                profiles = try FileManager.default.contentsOfDirectory(atPath: root)
            } catch {
                if access(root, F_OK) == 0 || errno != ENOENT {
                    blocked.append(browser.name)
                    report("can't list \(browser.name)'s profiles: \((error as NSError).localizedDescription)")
                }
                continue
            }
            for profile in profiles where profile == "Default" || profile.hasPrefix("Profile ") {
                let reader: SQLiteReader
                do {
                    reader = try SQLiteReader(path: "\(root)/\(profile)/History", copying: true)
                } catch SQLiteReader.Failure.missing {
                    continue
                } catch {
                    report("can't read \(browser.name) \(profile)'s history: \(error)")
                    continue
                }
                // Microseconds since 1601.
                let since = Int64((cutoff.timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
                let hidden = reader.has("urls", "hidden") ? " AND hidden = 0" : ""
                let rows: [SQLiteReader.Row]
                do {
                    rows = try reader.rows("SELECT url, title, visit_count, last_visit_time FROM urls WHERE last_visit_time > ?\(hidden) ORDER BY last_visit_time DESC LIMIT 400", [since])
                } catch {
                    report("can't query \(browser.name) \(profile)'s history: \(error)")
                    continue
                }
                for row in rows {
                    guard let url = row.string("url"), let time = row.double("last_visit_time") else { continue }
                    add(url, row.string("title"), browser.name, Date(timeIntervalSince1970: time / 1_000_000 - 11_644_473_600), Int(row.int("visit_count") ?? 1))
                }
            }
        }
        let safari: SQLiteReader?
        do { safari = try SQLiteReader(path: "\(home)/Library/Safari/History.db") } catch SQLiteReader.Failure.missing { safari = nil } catch {
            safari = nil
            blocked.append("Safari")
        }
        if let safari {
            let rows = (try? safari.rows("""
                SELECT i.url AS url, v.title AS title, i.visit_count AS visits, MAX(v.visit_time) AS last
                FROM history_visits v JOIN history_items i ON i.id = v.history_item WHERE v.visit_time > ?
                GROUP BY i.id ORDER BY last DESC LIMIT 400
                """, [cutoff.timeIntervalSinceReferenceDate])) ?? []
            for row in rows {
                guard let url = row.string("url"), let time = row.double("last") else { continue }
                add(url, row.string("title"), "Safari", Date(timeIntervalSinceReferenceDate: time), Int(row.int("visits") ?? 1))
            }
        }
        let observed = pages.sorted { $0.value.at > $1.value.at }.prefix(Self.most).map { url, page in
            ContextObservation(ref: url, kind: .page, title: String(page.title.prefix(160)),
                               details: ["site": Self.site(url), "browser": page.browser, "visits": String(page.visits)], start: page.at)
        }
        if observed.isEmpty, !blocked.isEmpty { return nil }
        return (ContextScope(kinds: [.page], quiet: true), Array(observed))
    }

    /// The URL without its fragment; nil for what isn't a web page they visited (not http, this Mac, sign-in redirects).
    static func clean(_ url: String) -> String? {
        guard var components = URLComponents(string: url), let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host?.lowercased(), !host.isEmpty, host != "localhost", !host.hasPrefix("127."), !host.hasSuffix(".local")
        else { return nil }
        components.fragment = nil
        let text = components.string ?? url
        return text.count > 600 ? nil : text
    }

    /// "github.com".
    static func site(_ url: String) -> String {
        let host = URLComponents(string: url)?.host?.lowercased() ?? url
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
