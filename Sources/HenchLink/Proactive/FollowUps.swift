import Foundation
import HostEngine
import HostKit

/// Something Hench said it would come back to, at a time: a reminder they asked for, a check of Hench's own, or
/// something they asked it to keep an eye on.
public struct FollowUp: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// They asked to be reminded: it goes out at its time, in quiet hours too, and with "Text me first" off.
        case reminder
        /// Hench's own idea ("I'll check back tomorrow"): it waits out quiet hours, and needs "Text me first".
        case check
        /// They asked Hench to watch for something ("tell me when the price drops", "if Sam hasn't replied by Friday"):
        /// checked every `every` until it has happened (the check ends it) or `until` passes, the last check telling
        /// them how it stands. It waits out quiet hours, and goes on with "Text me first" off, since they asked. With
        /// `then`, what they asked Hench to do when it's time: the check answers `[do]` and Hench does it.
        case watch
        /// Work they asked for at a time ("send Kim the report at 9 tomorrow"): at its time Hench does `about` in the
        /// main thread, as if they had just asked, risky steps still waiting for their approval.
        case task
    }

    public var id: String
    public var at: Date
    /// What it is for, in a line Hench understands when it comes due.
    public var about: String
    public var kind: Kind
    public var createdAt: Date
    /// A watch: how long between checks, when it ends (its last check is then), and what to do when it's time.
    public var every: TimeInterval?
    public var until: Date?
    public var then: String?
    /// Work: what Hench tells them when it starts, if not "Doing what you asked: …".
    public var announcement: String?

    public init(id: String, at: Date, about: String, kind: Kind, createdAt: Date, every: TimeInterval? = nil, until: Date? = nil,
                then: String? = nil) {
        self.id = id; self.at = at; self.about = about; self.kind = kind; self.createdAt = createdAt
        self.every = every; self.until = until; self.then = then
    }

    /// A watch's last check: it ends after this one.
    public var isLastCheck: Bool {
        kind == .watch && until.map { at >= $0 } ?? true
    }

    enum CodingKeys: String, CodingKey {
        case id, at, about, kind, every, until, then, announcement
        case createdAt = "created_at"
    }
}

/// The follow-ups waiting, kept as JSON in Hench's support folder so they outlive a restart. The `follow_up` operation
/// writes them; the proactive engine sends each when it comes due, and removes it.
public actor FollowUpStore {
    public static var defaultFile: URL { HostPaths.supportDirectory.appendingPathComponent("follow-ups.json") }
    /// The most waiting at once.
    static let limit = 100

    public nonisolated let file: URL
    private var items: [FollowUp]

    public init(file: URL = FollowUpStore.defaultFile) {
        self.file = file
        items = readPrivately([FollowUp].self, from: file) ?? []
    }

    /// Everything waiting, soonest first.
    public func all() -> [FollowUp] {
        items.sorted { $0.at < $1.at }
    }

    /// Those due by `now`, soonest first.
    public func due(_ now: Date) -> [FollowUp] {
        all().filter { $0.at <= now }
    }

    public func schedule(at: Date, about: String, kind: FollowUp.Kind, now: Date = Date(), every: TimeInterval? = nil,
                         until: Date? = nil, then: String? = nil) throws -> FollowUp {
        guard items.count < Self.limit else {
            throw HostError(.invalidArguments, "There are already \(Self.limit) follow-ups waiting. Cancel some first.")
        }
        let watch = kind == .watch
        let item = FollowUp(id: "f-" + UUID().uuidString.lowercased().prefix(8), at: at, about: about, kind: kind, createdAt: now,
                            every: watch ? every : nil, until: watch ? until : nil, then: watch ? then : nil)
        items.append(item)
        save()
        return item
    }

    /// After a turn about these: a watch still waiting (its check didn't end it) is checked again `every` from `now`,
    /// and last at its `until`; the rest are done and removed, a watch after its last check too.
    func advance(_ ids: Set<String>, now: Date) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items = items.compactMap { item in
            guard ids.contains(item.id) else { return item }
            guard item.kind == .watch, !item.isLastCheck, let every = item.every, let until = item.until else { return nil }
            var next = item
            next.at = min(now.addingTimeInterval(every), until)
            return next
        }
        save()
    }

    /// Cancels one; nil when there is none with that id.
    @discardableResult
    public func cancel(_ id: String) -> FollowUp? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: index)
        save()
        return item
    }

    /// Saves a changed follow-up in place of the one with its id.
    func replace(_ item: FollowUp) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
        save()
    }

    func remove(_ ids: Set<String>) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    private func save() {
        try? writePrivately(items, to: file, readable: true)
    }
}

/// Times as the planner gives them, and as steps and turns say them.
public enum FollowUpTime {
    /// An ISO 8601 time ("2026-12-05T09:00", local unless it carries an offset; a date alone is 9:00 that morning), or a
    /// time from now: "in 2 hours", "30 minutes", "3 days", "a week", "2h", "90m".
    public static func parse(_ text: String, now: Date, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return absolute(trimmed, timeZone: timeZone) ?? relative(trimmed.lowercased(), now: now)
    }

    static func absolute(_ text: String, timeZone: TimeZone) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            local.dateFormat = format
            if let date = local.date(from: text) { return date }
        }
        local.dateFormat = "yyyy-MM-dd"
        guard let day = local.date(from: text) else { return nil }
        return calendar(timeZone).date(bySettingHour: 9, minute: 0, second: 0, of: day)
    }

    /// How long between a watch's checks: "2 hours", "every 2 hours", "1 day", "hourly", "daily", "weekly", "90m".
    public static func interval(_ text: String) -> TimeInterval? {
        var words = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if words.hasPrefix("every ") { words.removeFirst(6) }
        switch words {
        case "hourly", "hour": return 3600
        case "daily", "day": return 86_400
        case "weekly", "week": return 7 * 86_400
        default:
            let start = Date(timeIntervalSinceReferenceDate: 0)
            return relative(words, now: start).map { $0.timeIntervalSince(start) }
        }
    }

    /// An interval as a person says it: "30 minutes", "2 hours", "1 day", "1.5 hours".
    public static func span(_ seconds: TimeInterval) -> String {
        func amount(_ value: Double, _ unit: String) -> String {
            let number = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
            return "\(number) \(unit)\(value == 1 ? "" : "s")"
        }
        if seconds >= 86_400, seconds.truncatingRemainder(dividingBy: 86_400) == 0 { return amount(seconds / 86_400, "day") }
        if seconds >= 3600, seconds.truncatingRemainder(dividingBy: 1800) == 0 { return amount(seconds / 3600, "hour") }
        return amount((seconds / 60).rounded(), "minute")
    }

    static func relative(_ text: String, now: Date) -> Date? {
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.first == "in" { words.removeFirst() }
        if words.last == "from" || words.last == "later" { words.removeLast() }
        // "2h", "90m": the number and its unit in one word.
        if words.count == 1, let split = words[0].firstIndex(where: \.isLetter), split != words[0].startIndex {
            words = [String(words[0][..<split]), String(words[0][split...])]
        }
        guard words.count == 2 else { return nil }
        let amount: Double
        if words[0] == "a" || words[0] == "an" {
            amount = 1
        } else if let number = Double(words[0]), number > 0 {
            amount = number
        } else {
            return nil
        }
        let unit: Double
        switch words[1] {
        case "m", "min", "mins", "minute", "minutes": unit = 60
        case "h", "hr", "hrs", "hour", "hours": unit = 3600
        case "d", "day", "days": unit = 86_400
        case "w", "wk", "wks", "week", "weeks": unit = 7 * 86_400
        default: return nil
        }
        return now.addingTimeInterval(amount * unit)
    }

    /// How a person says when: "15:30" (today), "tomorrow 9:00", "Friday 9:00", "yesterday 14:00", "12 Dec 9:00".
    public static func phrase(_ date: Date, now: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let calendar = calendar(timeZone)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "H:mm"
        let time = formatter.string(from: date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return time
        case 1: return "tomorrow \(time)"
        case -1: return "yesterday \(time)"
        case -6...6:
            formatter.dateFormat = "EEEE"
            return "\(formatter.string(from: date)) \(time)"
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            formatter.dateFormat = sameYear ? "d MMM" : "d MMM yyyy"
            return "\(formatter.string(from: date)) \(time)"
        }
    }

    /// The time with its offset, as the planner reads it back.
    static func iso(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

/// The `follow_up` operation: the planner schedules, lists and cancels follow-ups. Only the Hench app offers it,
/// since the app sends them.
public enum FollowUpOperation {
    public static let name = "follow_up"
    /// How far ahead a follow-up may be.
    static let furthest: TimeInterval = 366 * 86_400
    /// A watch: the least and most time between checks (each is a turn of Claude's), how long it lasts unless they say,
    /// and the longest it may.
    static let watchEvery: ClosedRange<TimeInterval> = 1800...(7 * 86_400)
    static let watchLasts: TimeInterval = 14 * 86_400
    static let watchLongest: TimeInterval = 90 * 86_400

    public static func register(_ registry: OperationRegistry, store: FollowUpStore, now: @escaping @Sendable () -> Date = { Date() },
                                timeZone: TimeZone = .autoupdatingCurrent) {
        registry.register(OperationSpec(
            name: name, title: "Follow up",
            description: """
            Come back to something later: at its time, Hench texts them. schedule a reminder when they ask to be reminded \
            (kind reminder, the default), or a check when you tell them you'll check back on something (kind check: your \
            own idea, so it waits out the night). When they ask you to do something later ("send Kim the report at 9 \
            tomorrow"), schedule a task (kind task): at its time you do `about` on their computer, as if they had just \
            asked. When they ask you to keep an eye on something until it happens ("tell me when the price drops under \
            $300", "when my package ships", "if Sam hasn't replied by Friday, nudge him"), schedule a watch (kind \
            watch): you check it every `every` ("2 hours", "1 day"; at least 30 minutes) until it happens or `until` \
            (default two weeks; at most 90 days), and the last check tells them how it stands. If they asked you to do \
            something when it happens (or when the time comes), say what in `then` ("email Sam a short, friendly \
            nudge about the invoice"), and you'll do it then. at: an ISO 8601 time, local unless it has an offset \
            (2026-12-05T09:00), or a time from now ("in 2 hours", "30 minutes", "3 days"); for a watch, its first check \
            (default: `every` from now). about: what it's for, in a line you'll understand then, with names, links, \
            prices and details. list shows what's waiting; cancel takes an id from schedule or list, and ends a watch.
            """,
            inputSchema: Schema.object([
                "action": Schema.string("What to do", enum: ["schedule", "list", "cancel"]),
                "at": Schema.string("schedule: when, as an ISO 8601 time or a time from now; a watch's first check"),
                "about": Schema.string("schedule: what it's for"),
                "kind": Schema.string("""
                    schedule: reminder when they asked to be reminded, check when it's your idea, task to do something at a time, \
                    watch to keep checking until it happens
                    """, enum: ["reminder", "check", "task", "watch"]),
                "then": Schema.string("schedule a watch: what they asked you to do when it happens or its time comes"),
                "every": Schema.string("schedule a watch: how often to check, such as \"2 hours\" or \"1 day\""),
                "until": Schema.string("schedule a watch: when it ends, as an ISO 8601 time or a time from now (default 14 days)"),
                "id": Schema.string("cancel: which one"),
            ], required: ["action"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            let current = now()
            let channel = ChannelUse(.data, "follow_up")
            func json(_ item: FollowUp) -> JSONValue {
                var json: [String: JSONValue] = [
                    "id": .string(item.id), "at": .string(FollowUpTime.iso(item.at, timeZone: timeZone)),
                    "when": .string(FollowUpTime.phrase(item.at, now: current, timeZone: timeZone)), "about": .string(item.about),
                    "kind": .string(item.kind.rawValue),
                ]
                if let every = item.every { json["every"] = .string(FollowUpTime.span(every)) }
                if let then = item.then { json["then"] = .string(then) }
                if let until = item.until {
                    json["until"] = .string(FollowUpTime.iso(until, timeZone: timeZone))
                    json["until_when"] = .string(FollowUpTime.phrase(until, now: current, timeZone: timeZone))
                }
                return .object(json)
            }
            switch try args.string("action") {
            case "schedule":
                guard let kind = FollowUp.Kind(rawValue: try args.optionalString("kind") ?? "reminder") else {
                    throw HostError(.invalidArguments, "kind is reminder, check, task or watch")
                }
                var every: TimeInterval?, until: Date?
                if kind == .watch {
                    guard let text = try args.optionalString("every"), let span = FollowUpTime.interval(text) else {
                        throw HostError(.invalidArguments, "A watch needs every: how often to check, such as \"2 hours\" or \"1 day\"")
                    }
                    guard watchEvery.contains(span) else {
                        throw HostError(.invalidArguments, span < watchEvery.lowerBound
                            ? "Check a watch at most every 30 minutes: each check is a turn of yours."
                            : "Check a watch at least once a week.")
                    }
                    every = span
                    if let text = try args.optionalString("until") {
                        guard let end = FollowUpTime.parse(text, now: current, timeZone: timeZone) else {
                            throw HostError(.invalidArguments, "until must be an ISO 8601 time (2026-12-11T09:00) or a time from now (in 3 days)")
                        }
                        guard end > current else { throw HostError(.invalidArguments, "until has passed. Give a time still to come.") }
                        guard end.timeIntervalSince(current) <= watchLongest else {
                            throw HostError(.invalidArguments, "A watch lasts at most 90 days.")
                        }
                        until = end
                    } else {
                        until = current.addingTimeInterval(watchLasts)
                    }
                }
                let text = try args.optionalString("at") ?? (kind == .watch ? "" : try args.string("at"))
                let parsed = text.isEmpty ? every.map { current.addingTimeInterval($0) } : FollowUpTime.parse(text, now: current, timeZone: timeZone)
                guard var at = parsed else {
                    throw HostError(.invalidArguments, "at must be an ISO 8601 time (2026-12-05T09:00) or a time from now (in 2 hours)")
                }
                if let end = until { at = min(at, end) }
                if at < current.addingTimeInterval(-60) {
                    throw HostError(.invalidArguments, "That time has passed (\(FollowUpTime.phrase(at, now: current, timeZone: timeZone))). Give one still to come.")
                }
                guard at.timeIntervalSince(current) <= furthest else {
                    throw HostError(.invalidArguments, "That's more than a year away. Save it to memory instead.")
                }
                at = max(at, current)
                let about = try args.string("about").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !about.isEmpty else { throw HostError(.invalidArguments, "Say what it's for in about.") }
                let then = try args.optionalString("then")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let item = try await store.schedule(at: at, about: String(about.prefix(500)), kind: kind, now: current, every: every,
                                                    until: until, then: then.flatMap { $0.isEmpty ? nil : String($0.prefix(500)) })
                return OperationResult(["scheduled": json(item)], channel: channel)
            case "list":
                return OperationResult(["follow_ups": .array(await store.all().map(json))], channel: channel)
            case "cancel":
                let id = try args.string("id")
                guard let item = await store.cancel(id) else {
                    throw HostError(.notFound, "No follow-up \(id) is waiting. follow_up list shows those that are.")
                }
                return OperationResult(["cancelled": json(item)], channel: channel)
            case let other:
                throw HostError(.invalidArguments, "action \(other) is not schedule, list or cancel")
            }
        }
    }
}
