import Foundation
import HostEngine
import HostKit

/// The Hench SDK operations that run on the person's iPhone (docs/hench-device.md): `iphone_timer`, `iphone_alarm`,
/// `iphone_location` and `iphone_open`. Each checks its arguments here, asks the phone through `PhoneActions`, and
/// returns what the phone answers. Only the Hench app offers them, since it holds the link to the phones.
public enum PhoneOperations {
    public static let timer = "iphone_timer"
    public static let alarm = "iphone_alarm"
    public static let location = "iphone_location"
    public static let open = "iphone_open"
    public static let names = [timer, alarm, location, open]

    /// The longest timer, a day.
    static let longestTimer = 86_400

    public static func register(_ registry: OperationRegistry, actions: PhoneActions, now: @escaping @Sendable () -> Date = { Date() },
                                timeZone: TimeZone = .autoupdatingCurrent) {
        let channel = ChannelUse(.data, "iphone")

        registry.register(OperationSpec(
            name: timer, title: "A timer on their iPhone",
            description: """
            Timers on their iPhone, which ring there even when it's locked. set: seconds (and a label, such as "Pasta"); \
            list: the timers running; cancel: an id from set or list. Needs their iPhone reachable: if it isn't, say so.
            """,
            inputSchema: Schema.object([
                "action": Schema.string("What to do", enum: ["set", "list", "cancel"]),
                "seconds": Schema.integer("set: how long", minimum: 1, maximum: longestTimer),
                "label": Schema.string("set: what it's for, shown when it rings"),
                "id": Schema.string("cancel: which one"),
            ], required: ["action"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: timer, opClass: .data, args: args.values))
            var forwarded: [String: JSONValue] = ["action": .string(try choice(args))]
            switch forwarded["action"]?.stringValue {
            case "set":
                guard let seconds = try args.optionalInt("seconds"), (1...longestTimer).contains(seconds) else {
                    throw HostError.invalidArguments("set needs seconds, from 1 to \(longestTimer)")
                }
                forwarded["seconds"] = .number(Double(seconds))
                if let label = try label(args) { forwarded["label"] = .string(label) }
            case "cancel":
                forwarded["id"] = .string(try id(args))
            default:
                break
            }
            return OperationResult(try await actions.perform(timer, args: .object(forwarded)), channel: channel)
        }

        registry.register(OperationSpec(
            name: alarm, title: "An alarm on their iPhone",
            description: """
            Alarms on their iPhone. set: at, the local time it rings (2026-12-04T07:00, or 07:00 for the next one), and \
            repeats, the weekdays it rings again (1 Sunday to 7 Saturday; [2,3,4,5,6] for weekdays), and a label; list: \
            the alarms set; cancel: an id from set or list. Needs their iPhone reachable: if it isn't, say so.
            """,
            inputSchema: Schema.object([
                "action": Schema.string("What to do", enum: ["set", "list", "cancel"]),
                "at": Schema.string("set: when it rings, local time"),
                "repeats": Schema.array(Schema.integer(minimum: 1, maximum: 7), description: "set: weekdays it repeats, 1 Sunday to 7 Saturday"),
                "label": Schema.string("set: what it's for"),
                "id": Schema.string("cancel: which one"),
            ], required: ["action"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: alarm, opClass: .data, args: args.values))
            var forwarded: [String: JSONValue] = ["action": .string(try choice(args))]
            switch forwarded["action"]?.stringValue {
            case "set":
                let repeats = try weekdays(args)
                guard let text = try args.optionalString("at") else {
                    throw HostError.invalidArguments("set needs at, a local time: 2026-12-04T07:00, or 07:00 for the next one")
                }
                forwarded["at"] = .string(try AlarmTime.local(text, now: now(), timeZone: timeZone, repeating: !repeats.isEmpty))
                if !repeats.isEmpty { forwarded["repeats"] = .array(repeats.map { .number(Double($0)) }) }
                if let label = try label(args) { forwarded["label"] = .string(label) }
            case "cancel":
                forwarded["id"] = .string(try id(args))
            default:
                break
            }
            return OperationResult(try await actions.perform(alarm, args: .object(forwarded)), channel: channel)
        }

        registry.register(OperationSpec(
            name: location, title: "Where their iPhone is",
            description: """
            Where they are now, from their iPhone: latitude, longitude, accuracy_m, at, and place (the area's name). Use \
            it when "here", "near me" or "how long to get home" needs it, then maps_search, maps_directions or weather \
            with the coordinates.
            """,
            inputSchema: Schema.object([:]),
            opClass: .data, group: .data, readOnly: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: location, opClass: .data, args: args.values))
            return OperationResult(try await actions.perform(location, args: [:]), channel: channel)
        }

        registry.register(OperationSpec(
            name: open, title: "Open something on their iPhone",
            description: """
            Opens a link on their iPhone, while Hench is open there: directions in Maps (a maps_url from maps_directions, \
            or maps://?daddr=…), a website, an app's link, or a shortcut (shortcuts://run-shortcut?name=…, which asks \
            them first: it may do anything).
            """,
            inputSchema: Schema.object(["url": Schema.string("What to open")], required: ["url"]),
            opClass: .data, group: .data, openWorld: true
        )) { args, context in
            let text = try args.string("url").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
                throw HostError.invalidArguments("url must be a link with a scheme: https://…, maps://…, shortcuts://…")
            }
            guard !["file", "javascript", "data"].contains(scheme) else {
                throw HostError.invalidArguments("\(scheme): links can't be opened on their iPhone")
            }
            if let shortcut = shortcut(url) {
                // A shortcut runs whatever it holds, which policy can't see: the person approves it first.
                var request = PolicyRequest(op: open, opClass: .script, args: ["url": .string(text)], target: PolicyTarget(name: "Shortcuts"),
                                            risks: RiskCategory.of(label: shortcut))
                request.opaque = true
                request.action = shortcut.isEmpty ? "Runs a shortcut on your iPhone" : "Runs the shortcut “\(shortcut)” on your iPhone"
                try await context.authorize(request)
            } else {
                try await context.authorize(PolicyRequest(op: open, opClass: .data, args: ["url": .string(text)]))
            }
            return OperationResult(try await actions.perform(open, args: ["url": .string(text)]), channel: channel)
        }
    }

    // MARK: Arguments

    static func choice(_ args: Arguments) throws -> String {
        let action = try args.string("action")
        guard ["set", "list", "cancel"].contains(action) else { throw HostError.invalidArguments("action is set, list or cancel") }
        return action
    }

    static func id(_ args: Arguments) throws -> String {
        guard let id = try args.optionalString("id")?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            throw HostError.invalidArguments("cancel needs id, from set or list")
        }
        return id
    }

    static func label(_ args: Arguments) throws -> String? {
        guard let label = try args.optionalString("label")?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return String(label.prefix(100))
    }

    /// The weekdays an alarm repeats, 1 (Sunday) to 7, in order, once each.
    static func weekdays(_ args: Arguments) throws -> [Int] {
        guard let value = args["repeats"] else { return [] }
        let items = value.arrayValue ?? [value]
        let days = items.compactMap(\.intValue)
        guard days.count == items.count, days.allSatisfy({ (1...7).contains($0) }) else {
            throw HostError.invalidArguments("repeats is a list of weekdays, 1 (Sunday) to 7 (Saturday)")
        }
        return Array(Set(days)).sorted()
    }

    /// The shortcut a link runs (its name, or "" when it names none); nil for any other link.
    static func shortcut(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "shortcuts" || scheme == "workflow" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first { $0.name == "name" }?.value ?? ""
    }
}

/// An alarm's time as the phone takes it: local wall-clock time, `yyyy-MM-ddTHH:mm:ss`, with no offset.
enum AlarmTime {
    /// From an ISO 8601 time (local unless it has an offset, which is read in this Mac's time zone) or a bare "07:00",
    /// the next 07:00. A time that has passed is refused unless the alarm repeats (only its time of day counts then).
    static func local(_ text: String, now: Date, timeZone: TimeZone, repeating: Bool) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date: Date
        if let clock = clock(trimmed), let today = calendar.date(bySettingHour: clock.hour, minute: clock.minute, second: 0, of: now) {
            date = today > now ? today : calendar.date(byAdding: .day, value: 1, to: today) ?? today
        } else if trimmed.contains("T") || trimmed.contains(" "), let parsed = FollowUpTime.absolute(trimmed, timeZone: timeZone) {
            guard repeating || parsed > now.addingTimeInterval(-60) else {
                throw HostError.invalidArguments("That time has passed (\(FollowUpTime.phrase(parsed, now: now, timeZone: timeZone))). Give one still to come.")
            }
            date = parsed
        } else {
            throw HostError.invalidArguments("at must be a local time: 2026-12-04T07:00, or 07:00 for the next one")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date)
    }

    /// "7:00", "07:00", "19:30".
    static func clock(_ text: String) -> (hour: Int, minute: Int)? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, parts[1].count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }
}
