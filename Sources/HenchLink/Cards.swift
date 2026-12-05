import Foundation
import HostEngine
import HostKit

/// Cards: details Hench shows in the conversation as a ready-made component the phone draws (a flight, the weather, a
/// place, an event), filled in by Claude with `show_card`. Each is checked and tidied here, kept to the fields the phone
/// knows, with a summary in words for previews, notifications and phones that don't draw that kind.
public enum LinkCard {
    public static let kinds = ["flight", "weather", "place", "event"]
    /// The most cards one turn shows.
    static let mostPerTurn = 6

    /// The card for a `show_card` call, or why it can't be one.
    public static func make(_ input: JSONValue) throws -> JSONValue {
        let kind = (input["kind"]?.stringValue ?? "").lowercased()
        var card: [String: JSONValue] = ["kind": .string(kind)]
        switch kind {
        case "flight":
            // A flight they're taking has a number; one found in a search may only have its airline.
            card.copy(["number"], from: input, 16)
            card.copy(["airline", "date", "duration", "seat", "confirmation", "aircraft"], from: input, 40)
            guard card["number"] != nil || card["airline"] != nil else { throw HostError(.invalidArguments, "number or airline is needed") }
            card.copy(["price"], from: input, 24)
            card.copy(["stops"], from: input, 60)
            card.copy(["status"], from: input, 24, lowercased: true)
            card.copy(["note"], from: input, 200)
            if let delay = input["delay_minutes"]?.intValue, delay > 0 { card["delay_minutes"] = .number(Double(min(delay, 2880))) }
            for end in ["from", "to"] {
                var airport: [String: JSONValue] = [:]
                let given = input[end] ?? .null
                try airport.require("code", from: given, 4, uppercased: true, field: "\(end).code")
                airport.copy(["city", "time", "terminal", "gate", "date"], from: given, 40)
                card[end] = .object(airport)
            }
        case "weather":
            try card.require("place", from: input, 60)
            try card.require("condition", from: input, 40)
            card.copy(["now", "high", "low", "feels_like"], from: input, 12)
            card.copy(["day"], from: input, 30)
            // The weather now, or a day's forecast.
            guard card["now"] != nil || card["high"] != nil else {
                throw HostError(.invalidArguments, "now (the weather now) or high (a day's forecast) is needed")
            }
            card.copy(["note"], from: input, 200)
            let hours = (input["hourly"]?.arrayValue ?? []).prefix(8).compactMap { hour -> JSONValue? in
                var entry: [String: JSONValue] = [:]
                guard (try? entry.require("time", from: hour, 12)) != nil, (try? entry.require("temp", from: hour, 12)) != nil else { return nil }
                entry.copy(["condition"], from: hour, 40)
                return .object(entry)
            }
            if !hours.isEmpty { card["hourly"] = .array(Array(hours)) }
        case "place":
            try card.require("name", from: input, 80)
            card.copy(["category", "address", "price", "hours", "distance", "phone"], from: input, 120)
            card.copy(["note"], from: input, 200)
            if let rating = input["rating"]?.doubleValue, (0...5).contains(rating) { card["rating"] = .number((rating * 10).rounded() / 10) }
            if let reviews = input["reviews"]?.intValue, reviews >= 0 { card["reviews"] = .number(Double(reviews)) }
            card.copyLink("url", from: input)
            card.copyLink("maps_url", from: input)
        case "event":
            try card.require("title", from: input, 100)
            try card.require("date", from: input, 40)
            card.copy(["time", "location", "address"], from: input, 120)
            card.copy(["note"], from: input, 200)
            card.copyLink("url", from: input)
        default:
            throw HostError(.invalidArguments, "kind: one of \(kinds.joined(separator: ", "))")
        }
        return .object(card)
    }

    /// The card in words: what a preview, a notification or a phone that doesn't draw it shows.
    public static func summary(_ card: JSONValue) -> String {
        let field = { (key: String) in card[key]?.stringValue }
        switch field("kind") {
        case "flight":
            let end = { (key: String) -> String in
                let airport = card[key]
                let code = airport?["code"]?.stringValue ?? ""
                return airport?["city"]?.stringValue.map { "\($0) (\(code))" } ?? code
            }
            let times = [card["from"]?["time"]?.stringValue.map { "departs \($0)" }, card["to"]?["time"]?.stringValue.map { "arrives \($0)" }]
            let route = "\([field("airline"), field("number")].compactMap { $0 }.joined(separator: " ")) \(end("from")) → \(end("to"))"
            let when = ([field("date")] + times).compactMap { $0 }.joined(separator: ", ")
            return [route, when, field("status").map { $0.prefix(1).uppercased() + $0.dropFirst() }, field("stops"), field("price")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". ") + "."
        case "weather":
            let range = [field("high").map { "high \($0)" }, field("low").map { "low \($0)" }].compactMap { $0 }.joined(separator: ", ")
            let place = [field("place"), field("day")?.lowercased()].compactMap { $0 }.joined(separator: ", ")
            let condition = (field("condition") ?? "").lowercased()
            return "\(place): \(field("now").map { "\($0), \(condition)" } ?? condition)"
                + (range.isEmpty ? "." : ". \(range.prefix(1).uppercased() + range.dropFirst()).")
        case "place":
            let rating = card["rating"]?.doubleValue.map { String(format: "%.1f★", $0) }
            let facts = [rating, field("price"), field("hours")].compactMap { $0 }.joined(separator: ", ")
            return [field("name"), facts.isEmpty ? nil : facts, field("address")].compactMap { $0 }.joined(separator: ". ")
        case "event":
            let when = [field("date"), field("time")].compactMap { $0 }.joined(separator: ", ")
            return "\(field("title") ?? ""): \(when)" + (field("location").map { ", at \($0)" } ?? "") + "."
        default:
            return ""
        }
    }
}

private extension Dictionary where Key == String, Value == JSONValue {
    /// A text field it must have, trimmed and kept short.
    mutating func require(_ key: String, from input: JSONValue, _ limit: Int, uppercased: Bool = false, field: String? = nil) throws {
        let value = LinkCard.text(input[key], limit)
        guard let value else { throw HostError(.invalidArguments, "\(field ?? key) is needed") }
        self[key] = .string(uppercased ? value.uppercased() : value)
    }

    /// Text fields it may have.
    mutating func copy(_ keys: [String], from input: JSONValue, _ limit: Int, lowercased: Bool = false) {
        for key in keys {
            if let value = LinkCard.text(input[key], limit) { self[key] = .string(lowercased ? value.lowercased() : value) }
        }
    }

    /// A link it may have: a web page, or a map.
    mutating func copyLink(_ key: String, from input: JSONValue) {
        guard let text = input[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), text.count <= 2000,
              let url = URL(string: text), ["https", "http", "maps"].contains(url.scheme?.lowercased() ?? "") else { return }
        self[key] = .string(text)
    }
}

extension LinkCard {
    /// A value as short text: strings trimmed, numbers written plainly; nil if empty.
    static func text(_ value: JSONValue?, _ limit: Int) -> String? {
        let raw: String?
        switch value {
        case .string(let string): raw = string
        case .number(let number): raw = number == number.rounded() ? String(Int(number)) : String(number)
        default: raw = nil
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
    }
}

/// The Hench SDK operation `show_card`: checks a card, which the conversation then shows (LinkCoordinator turns the call
/// into a `card` event).
public enum CardOperation {
    public static let name = "show_card"

    public static func register(_ registry: OperationRegistry) {
        let airport = Schema.object([
            "code": Schema.string("IATA code, e.g. LHR"), "city": Schema.string(), "time": Schema.string("Local time, as they'd say it: 9:40 AM"),
            "date": Schema.string("Only if not the flight's date"), "terminal": Schema.string(), "gate": Schema.string(),
        ], required: ["code"])
        registry.register(OperationSpec(
            name: name, title: "Show a card in the conversation",
            description: """
            Shows details as a card in the conversation, drawn on their phone: use it whenever your reply gives a \
            flight, the weather, a place or an event, every time, also when checking again. One card per flight, place \
            or event (up to 6 a turn). Fill in what you know \
            from what you found; never invent a gate, a time or a rating. Then reply in a line or two with only what \
            matters beyond the card: don't repeat its details. Fields by kind:
            flight: a flight they're taking, or one option from a flight search (a card for each option you'd mention, \
            best first). number (BA 117) or airline or both, date (Fri 5 Dec), from and to (code, city, time, date only if \
            a different day, terminal, gate), status for a flight they're taking (scheduled, on time, delayed, boarding, \
            departed, landed, cancelled), delay_minutes, duration (7h 25m), stops (Nonstop, 1 stop · Honolulu), price as \
            the site shows it (₹80,612), seat, confirmation, aircraft, note (Cheapest, Fastest).
            weather: the weather now, or a day's forecast. place (Chennai), day for a day other than today (Tomorrow, \
            Sat 5 Dec), now (18°) for the weather now, condition (Partly cloudy), high and low (needed for a forecast), \
            feels_like, hourly (up to 8 of that day's hours: time, temp, condition), note.
            place: name, category, address, rating (0-5), reviews, price ($$), hours (Open until 10 PM), distance, \
            phone, url, maps_url, note.
            event: title, date, time, location, address, url, note.
            """,
            inputSchema: Schema.object([
                "kind": Schema.string("What the card shows", enum: LinkCard.kinds),
                "number": Schema.string("flight"), "airline": Schema.string("flight"), "date": Schema.string("flight, event"),
                "from": airport, "to": airport, "status": Schema.string("flight"), "delay_minutes": Schema.integer("flight"),
                "duration": Schema.string("flight"), "seat": Schema.string("flight"), "confirmation": Schema.string("flight"),
                "aircraft": Schema.string("flight"), "stops": Schema.string("flight: Nonstop, 1 stop · Honolulu"),
                "place": Schema.string("weather"), "now": Schema.string("weather: the weather now"),
                "day": Schema.string("weather: a forecast's day (Tomorrow, Sat 5 Dec)"), "condition": Schema.string("weather"),
                "high": Schema.string("weather"), "low": Schema.string("weather"), "feels_like": Schema.string("weather"),
                "hours": Schema.string("place: opening hours, e.g. Open until 10 PM"),
                "hourly": Schema.array(Schema.object(["time": Schema.string("3 PM"), "temp": Schema.string("19°"),
                                                      "condition": Schema.string()], required: ["time", "temp"]),
                                       description: "weather: the next hours, up to 8"),
                "name": Schema.string("place"), "category": Schema.string("place"), "address": Schema.string("place, event"),
                "rating": Schema.number("place", minimum: 0, maximum: 5), "reviews": Schema.integer("place"),
                "price": Schema.string("place ($$), flight (₹80,612)"), "distance": Schema.string("place"), "phone": Schema.string("place"),
                "url": Schema.string("place, event"), "maps_url": Schema.string("place"),
                "title": Schema.string("event"), "time": Schema.string("event"), "location": Schema.string("event"),
                "note": Schema.string("One short line the card can't say otherwise"),
            ], required: ["kind"], additional: true),
            opClass: .data, group: .data, idempotent: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: name, opClass: .data, args: [:]))
            let card = try LinkCard.make(.object(args.values))
            return OperationResult([
                "shown": true, "summary": .string(LinkCard.summary(card)),
                "next": "It's in the conversation now. Reply with only what matters beyond it, without repeating its details.",
            ], channel: ChannelUse(.data, "card"))
        }
    }
}
