import Foundation
import HostEngine
import HostKit

/// Something Hench said it would come back to, at a time: a reminder they asked for, or a check of Hench's own.
public struct FollowUp: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// They asked to be reminded: it goes out at its time, in quiet hours too, and with "Text me first" off.
        case reminder
        /// Hench's own idea ("I'll check back tomorrow"): it waits out quiet hours, and needs "Text me first".
        case check
    }

    public var id: String
    public var at: Date
    /// What it is for, in a line Hench understands when it comes due.
    public var about: String
    public var kind: Kind
    public var createdAt: Date

    public init(id: String, at: Date, about: String, kind: Kind, createdAt: Date) {
        self.id = id; self.at = at; self.about = about; self.kind = kind; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, at, about, kind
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

    public func schedule(at: Date, about: String, kind: FollowUp.Kind, now: Date = Date()) throws -> FollowUp {
        guard items.count < Self.limit else {
            throw HostError(.invalidArguments, "There are already \(Self.limit) follow-ups waiting. Cancel some first.")
        }
        let item = FollowUp(id: "f-" + UUID().uuidString.lowercased().prefix(8), at: at, about: about, kind: kind, createdAt: now)
        items.append(item)
        save()
        return item
    }

    /// Cancels one; nil when there is none with that id.
    @discardableResult
    public func cancel(_ id: String) -> FollowUp? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: index)
        save()
        return item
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

    public static func register(_ registry: OperationRegistry, store: FollowUpStore, now: @escaping @Sendable () -> Date = { Date() },
                                timeZone: TimeZone = .autoupdatingCurrent) {
        registry.register(OperationSpec(
            name: name, title: "Follow up",
            description: """
            Come back to something later: at its time, Hench texts them. schedule a reminder when they ask to be reminded \
            (kind reminder, the default), or a check when you tell them you'll check back on something (kind check: your \
            own idea, so it waits out the night). at: an ISO 8601 time, local unless it has an offset \
            (2026-12-05T09:00), or a time from now ("in 2 hours", "30 minutes", "3 days"). about: what it's for, in a \
            line you'll understand then, with names and details. list shows what's waiting; cancel takes an id from \
            schedule or list.
            """,
            inputSchema: Schema.object([
                "action": Schema.string("What to do", enum: ["schedule", "list", "cancel"]),
                "at": Schema.string("schedule: when, as an ISO 8601 time or a time from now"),
                "about": Schema.string("schedule: what it's for"),
                "kind": Schema.string("schedule: reminder when they asked, check when it's your idea", enum: ["reminder", "check"]),
                "id": Schema.string("cancel: which one"),
            ], required: ["action"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            let current = now()
            let channel = ChannelUse(.data, "follow_up")
            func json(_ item: FollowUp) -> JSONValue {
                ["id": .string(item.id), "at": .string(FollowUpTime.iso(item.at, timeZone: timeZone)),
                 "when": .string(FollowUpTime.phrase(item.at, now: current, timeZone: timeZone)), "about": .string(item.about),
                 "kind": .string(item.kind.rawValue)]
            }
            switch try args.string("action") {
            case "schedule":
                let text = try args.string("at")
                guard var at = FollowUpTime.parse(text, now: current, timeZone: timeZone) else {
                    throw HostError(.invalidArguments, "at must be an ISO 8601 time (2026-12-05T09:00) or a time from now (in 2 hours)")
                }
                if at < current.addingTimeInterval(-60) {
                    throw HostError(.invalidArguments, "That time has passed (\(FollowUpTime.phrase(at, now: current, timeZone: timeZone))). Give one still to come.")
                }
                guard at.timeIntervalSince(current) <= furthest else {
                    throw HostError(.invalidArguments, "That's more than a year away. Save it to memory instead.")
                }
                at = max(at, current)
                let about = try args.string("about").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !about.isEmpty else { throw HostError(.invalidArguments, "Say what it's for in about.") }
                guard let kind = FollowUp.Kind(rawValue: try args.optionalString("kind") ?? "reminder") else {
                    throw HostError(.invalidArguments, "kind is reminder or check")
                }
                let item = try await store.schedule(at: at, about: String(about.prefix(500)), kind: kind, now: current)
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
