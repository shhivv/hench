import Foundation
import HostEngine
import HostKit

/// `recall`: searches what Hench has seen on the Mac (the context store): people, events, reminders, files and apps,
/// each with where it came from, when it was last confirmed, and whether it's still so.
public enum RecallOperation {
    public static let name = "recall"

    public static func register(_ registry: OperationRegistry, store: ContextStore, now: @escaping @Sendable () -> Date = { Date() }) {
        registry.register(OperationSpec(
            name: name, title: "Recall what's on their Mac",
            description: """
            Searches what Hench keeps from their Mac and keeps current: everyone in Contacts (with birthdays, relations, \
            where they live; their own card: kind person, query me), their calendar from a week ago to a month ahead, open reminders, \
            and the files and apps they've used lately. Faster than the calendar, contacts or file tools, and finds a \
            person by nickname, company, email or city. query: words that must all appear (a name, a place, a company, \
            words of a title); kind narrows it; from and to (ISO 8601 days or times) keep things in that time; \
            include_old also finds events that are over and things since deleted or done (status says which). \
            changed_since (ISO 8601, or "2 days") lists what was added, changed or removed since then. Each result \
            says when it was last confirmed: trust it over older memory, and fix memory that it contradicts.
            """,
            inputSchema: Schema.object([
                "query": Schema.string("Words that must all appear"),
                "kind": Schema.string("Only this kind", enum: ContextKind.allCases.map(\.rawValue)),
                "from": Schema.string("Only things at or after this (ISO 8601)"),
                "to": Schema.string("Only things before this (ISO 8601)"),
                "include_old": Schema.boolean("Also what's over, done or deleted"),
                "changed_since": Schema.string("List changes since this (ISO 8601, or a time ago: 2 days, 6 hours)"),
                "limit": Schema.integer("At most this many (20 if not given, at most 100)"),
            ]),
            opClass: .data, group: .data, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            let current = now()
            let kind = try args.optionalString("kind").map { raw -> ContextKind in
                guard let kind = ContextKind(rawValue: raw) else { throw HostError.invalidArguments("kind is one of \(ContextKind.allCases.map(\.rawValue).joined(separator: ", "))") }
                return kind
            }
            let from = try args.optionalString("from").map { try date($0, "from") }
            let to = try args.optionalString("to").map { try date($0, "to") }
            let query = try args.optionalString("query")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let includeOld = try args.bool("include_old")
            let limit = min(max(try args.optionalInt("limit") ?? 20, 1), 100)
            var result: [String: JSONValue] = [:]

            if let since = try args.optionalString("changed_since") {
                guard let start = FollowUpTime.parse(since, now: current).map({ $0 > current ? current.addingTimeInterval(current.timeIntervalSince($0)) : $0 })
                        ?? ContextDates.parse(since) else {
                    throw HostError.invalidArguments("changed_since must be an ISO 8601 time or a time ago (2 days)")
                }
                let changes = store.changes(since: start).filter { kind == nil || $0.kind == kind }
                result["changes"] = .array(changes.suffix(limit).map(json))
                if query.isEmpty, kind == nil, from == nil, to == nil { return OperationResult(.object(result), channel: ChannelUse(.data, "context")) }
            }

            var facts = query.isEmpty ? store.all() : store.search(query, kinds: kind.map { [$0] }, now: current, limit: 10_000)
            facts = facts.filter { fact in
                if let kind, fact.kind != kind { return false }
                if !includeOld, fact.status != .current { return false }
                if from != nil || to != nil {
                    guard let start = fact.start else { return false }
                    if let from, (fact.end ?? start) < from { return false }
                    if let to, start >= to { return false }
                }
                return true
            }
            if query.isEmpty {
                guard kind != nil || from != nil || to != nil else {
                    throw HostError.invalidArguments("Give a query, a kind, a time (from, to) or changed_since")
                }
                facts.sort { ($0.start ?? .distantFuture, $0.title) < ($1.start ?? .distantFuture, $1.title) }
            }
            result["found"] = .number(Double(facts.count))
            result["results"] = .array(facts.prefix(limit).map { json($0, now: current) })
            if facts.isEmpty {
                let sources = store.sourceStatus()
                result["note"] = .string(sources.isEmpty ? "Nothing is stored yet: Hench reads the Mac in its first minutes."
                    : "Nothing matched. Stored: " + sources.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count)" }.joined(separator: ", "))
            }
            return OperationResult(.object(result), channel: ChannelUse(.data, "context"))
        }
    }

    static func date(_ text: String, _ key: String) throws -> Date {
        guard let date = ContextDates.parse(text) else { throw HostError.invalidArguments("\(key) must be an ISO 8601 day or time") }
        return date
    }

    static func local(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false, timeZone: .current))
    }

    static func json(_ fact: ContextFact, now: Date) -> JSONValue {
        var object: [String: JSONValue] = [
            "id": .string(fact.id), "kind": .string(fact.kind.rawValue), "title": .string(fact.title),
            "status": .string(fact.status.rawValue), "source": .string(fact.source),
            "last_confirmed": .string(ago(fact.lastConfirmed, now: now)),
        ]
        if let start = fact.start { object[fact.kind == .event ? "start" : fact.kind == .reminder ? "due" : "last_used"] = .string(local(start)) }
        if let end = fact.end { object["end"] = .string(local(end)) }
        if fact.changedAt > fact.firstSeen { object["changed"] = .string(ago(fact.changedAt, now: now)) }
        if fact.status != .current, let since = fact.statusSince { object["since"] = .string(ago(since, now: now)) }
        if fact.kind == .document || fact.kind == .app { object["path"] = .string(fact.ref) }
        for (key, value) in fact.details { object[key] = .string(value) }
        return .object(object)
    }

    /// "just now", "4 min ago", "3 h ago", "2 days ago".
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(seconds / 60)) min ago"
        case ..<172_800: return "\(Int(seconds / 3600)) h ago"
        default: return "\(Int(seconds / 86_400)) days ago"
        }
    }

    static func json(_ change: ContextChange) -> JSONValue {
        var object: [String: JSONValue] = [
            "at": .string(local(change.at)), "what": .string(change.what.rawValue), "kind": .string(change.kind.rawValue),
            "title": .string(change.title), "id": .string(change.id),
        ]
        if let start = change.start { object["start"] = .string(local(start)) }
        if let before = change.before { object["before"] = .string(before) }
        return .object(object)
    }
}
