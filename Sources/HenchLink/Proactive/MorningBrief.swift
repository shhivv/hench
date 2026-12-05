import Foundation
import HostEngine
import HostKit

/// The `morning_brief` operation: when they ask, the planner turns the morning brief on or off, or moves it ("send my
/// brief at 7"). The setting is Hench's (UserDefaults `MorningBrief`, `MorningBriefAt`), the same one Settings › iPhone
/// shows; the proactive engine reads it each time it looks.
public enum MorningBriefOperation {
    public static let name = "morning_brief"

    /// `suiteName`: the defaults to keep it in, for tests; nil for Hench's own.
    public static func register(_ registry: OperationRegistry, suiteName: String? = nil) {
        registry.register(OperationSpec(
            name: name, title: "Morning brief",
            description: """
            Their morning brief: each day at its time (8:00 unless they change it), Hench texts them what the day holds \
            (calendar, mail that needs them, reminders, what you're watching for them). status says whether it's on and \
            when; on and off turn it on or off; set moves it (at: a time of day, such as 7:30 or 7am). Only when they \
            ask. It needs "Text me first" on in Hench's settings on their computer.
            """,
            inputSchema: Schema.object([
                "action": Schema.string("What to do", enum: ["status", "on", "off", "set"]),
                "at": Schema.string("set: the time of day, such as 7:30, 07:30 or 7am"),
            ], required: ["action"]),
            opClass: .data, group: .data
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: args.values))
            let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
            switch try args.string("action") {
            case "status":
                break
            case "on":
                defaults.set(true, forKey: ProactiveEngine.morningBriefKey)
            case "off":
                defaults.set(false, forKey: ProactiveEngine.morningBriefKey)
            case "set":
                let text = try args.string("at")
                guard let minute = minuteOfDay(text) else {
                    throw HostError(.invalidArguments, "at must be a time of day, such as 7:30, 07:30 or 7am")
                }
                defaults.set(minute, forKey: ProactiveEngine.morningBriefAtKey)
                defaults.set(true, forKey: ProactiveEngine.morningBriefKey)
            case let other:
                throw HostError(.invalidArguments, "action \(other) is not status, on, off or set")
            }
            let brief = ProactiveEngine.morningBrief(defaults)
            let textsFirst = defaults.object(forKey: ProactiveEngine.textsFirstKey) as? Bool ?? true
            var result: [String: JSONValue] = ["on": .bool(brief.on), "at": .string(clock(brief.at)), "texts_first": .bool(textsFirst)]
            if brief.on && !textsFirst {
                result["note"] = "\"Text me first\" is off in Hench's settings on their computer, so no brief goes out until it's on."
            }
            return OperationResult(.object(result), channel: ChannelUse(.data, name))
        }
    }

    /// Minutes after midnight for a time of day: "7:30", "07:30", "19:00", "7", "7am", "7:30 pm", "noon".
    public static func minuteOfDay(_ text: String) -> Int? {
        var words = text.lowercased().replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
        if words == "noon" || words == "midday" { return 12 * 60 }
        var offset = 0
        if words.hasSuffix("am") {
            words.removeLast(2)
        } else if words.hasSuffix("pm") {
            words.removeLast(2)
            offset = 12 * 60
        }
        let parts = words.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let hour = Int(parts[0]), parts.count == 1 || parts[1].count == 2,
              let minute = parts.count == 2 ? Int(parts[1]) : 0, (0..<60).contains(minute) else { return nil }
        if offset > 0 || text.lowercased().contains("am") {
            // 12am is midnight, 12pm noon.
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12) * 60 + minute + offset
        }
        guard (0..<24).contains(hour) else { return nil }
        return hour * 60 + minute
    }

    static func clock(_ minute: Int) -> String {
        String(format: "%d:%02d", minute / 60, minute % 60)
    }
}
