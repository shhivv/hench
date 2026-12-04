import Foundation
import HostKit
import MacData

/// Maps and the weather (docs/hench-device.md), looked up on this Mac for anywhere: `maps_search`, `maps_directions`
/// and `weather`. A place is a name (geocoded by Maps) or coordinates, such as the person's own from their iPhone.
/// Results are compact, in the person's units, with a link the iPhone opens in Maps.
enum PlacesOperations {
    static func register(_ registry: OperationRegistry, maps: PlaceFinding = MapKitPlaces(), weather: WeatherProviding = WeatherKitWeather(),
                         locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent,
                         now: @escaping @Sendable () -> Date = { Date() }) {
        let units = Units(locale)
        let channel = ChannelUse(.data, "mapkit")

        registry.register(OperationSpec(
            name: "maps_search", title: "Find places",
            description: """
            Find places with Maps: a kind of place ("coffee", "pharmacy") or one by name or address, near a place \
            (near) or near coordinates (latitude and longitude: their location from iphone_location, for "near me"). \
            Gives each one's name, address, coordinates, distance from there, and a maps_url their iPhone opens in Maps.
            """,
            inputSchema: Schema.object([
                "query": Schema.string("What to find: a kind of place, a name or an address"),
                "near": Schema.string("A place to search around, by name"),
                "latitude": Schema.number("Search around these coordinates", minimum: -90, maximum: 90),
                "longitude": Schema.number(minimum: -180, maximum: 180),
                "limit": Schema.integer("How many, 1 to 10 (5)", minimum: 1, maximum: 10),
            ], required: ["query"]),
            opClass: .data, group: .data, readOnly: true, openWorld: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "maps_search", opClass: .data, args: args.values))
            let query = try nonEmpty(args, "query")
            let limit = max(1, min(try args.optionalInt("limit") ?? 5, 10))
            var center = try coordinate(args, "latitude", "longitude")
            var near: Place?
            if center == nil, let name = try args.optionalString("near") {
                near = try await resolve(name, maps: maps, near: nil)
                center = near?.coordinate
            }
            let places = try await maps.search(query, near: center, limit: limit)
            var result: [String: JSONValue] = ["places": .array(places.map { placeJSON($0, from: center, units: units) })]
            if let near { result["near"] = placeJSON(near, from: nil, units: units, link: false) }
            return OperationResult(.object(result), channel: channel)
        }

        registry.register(OperationSpec(
            name: "maps_directions", title: "Get directions",
            description: """
            How long it takes to get somewhere, and how far, with Maps: by car (driving, the default), walking, transit or \
            cycling, leaving now, at depart_at, or to arrive by arrive_by (ISO 8601). from and to are places by name, or \
            coordinates (from_latitude and from_longitude: their location from iphone_location, for "how long to get \
            home"). Gives the routes, best first, and a maps_url their iPhone opens as directions in Maps. Transit is \
            an estimate where Maps has it. steps: true adds the turns.
            """,
            inputSchema: Schema.object([
                "to": Schema.string("Where to, by name or address"),
                "to_latitude": Schema.number(minimum: -90, maximum: 90),
                "to_longitude": Schema.number(minimum: -180, maximum: 180),
                "from": Schema.string("Where from, by name or address"),
                "from_latitude": Schema.number(minimum: -90, maximum: 90),
                "from_longitude": Schema.number(minimum: -180, maximum: 180),
                "mode": Schema.string("How they travel (driving)", enum: TravelMode.allCases.map(\.rawValue)),
                "depart_at": Schema.string("ISO 8601: leaving then instead of now"),
                "arrive_by": Schema.string("ISO 8601: arriving by then"),
                "steps": Schema.boolean("Include the turns"),
            ]),
            opClass: .data, group: .data, readOnly: true, openWorld: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "maps_directions", opClass: .data, args: args.values))
            guard let mode = TravelMode(rawValue: try args.optionalString("mode") ?? "driving") else {
                throw HostError.invalidArguments("mode is driving, walking, transit or cycling")
            }
            let departing = try args.optionalString("depart_at").map { try Support.date($0, key: "depart_at") }
            let arriving = try args.optionalString("arrive_by").map { try Support.date($0, key: "arrive_by") }
            let from: Place
            if let point = try coordinate(args, "from_latitude", "from_longitude") {
                from = Place(coordinate: point)
            } else if let name = try args.optionalString("from") {
                from = try await resolve(name, maps: maps, near: nil)
            } else {
                throw HostError.invalidArguments("Say where from: from, a place, or their location from iphone_location as from_latitude and from_longitude")
            }
            let to: Place
            if let point = try coordinate(args, "to_latitude", "to_longitude") {
                to = Place(coordinate: point)
            } else if let name = try args.optionalString("to") {
                // The nearest one with that name: "the airport" from where they are.
                to = try await resolve(name, maps: maps, near: from.coordinate)
            } else {
                throw HostError.invalidArguments("Say where to: to, or to_latitude and to_longitude")
            }
            let routes = try await maps.routes(from: from, to: to, mode: mode, departing: departing, arriving: arriving)
            guard !routes.isEmpty else { throw HostError(.notFound, "Maps has no \(mode.rawValue) route between those places.") }
            let zone = from.timeZone ?? timeZone
            let steps = try args.bool("steps")
            let current = now()
            return OperationResult([
                "from": placeJSON(from, from: nil, units: units, link: false),
                "to": placeJSON(to, from: nil, units: units, link: false),
                "mode": .string(mode.rawValue),
                "routes": .array(routes.prefix(3).map { routeJSON($0, units: units, timeZone: zone, now: current, steps: steps) }),
                "maps_url": .string(directionsURL(from: from, to: to, mode: mode)),
            ], channel: channel)
        }

        registry.register(OperationSpec(
            name: "weather", title: "The weather",
            description: """
            The weather for a place (by name) or coordinates (their location from iphone_location, for "here"): now, \
            the next hours and the next days, in their units, with severe weather alerts. When you tell them the \
            weather, end with its attribution (the text and the link), as Apple requires.
            """,
            inputSchema: Schema.object([
                "place": Schema.string("Where, by name"),
                "latitude": Schema.number(minimum: -90, maximum: 90),
                "longitude": Schema.number(minimum: -180, maximum: 180),
                "hours": Schema.integer("How many hours ahead, 0 to 24 (12)", minimum: 0, maximum: 24),
                "days": Schema.integer("How many days, today first, 0 to 10 (7)", minimum: 0, maximum: 10),
            ]),
            opClass: .data, group: .data, readOnly: true, openWorld: true
        )) { args, context in
            try await context.authorize(PolicyRequest(op: "weather", opClass: .data, args: args.values))
            if let missing = weather.missing {
                throw HostError("unsupported", "Weather isn't available: \(missing). Search the web for the forecast instead.")
            }
            let hours = max(0, min(try args.optionalInt("hours") ?? 12, 24))
            let days = max(0, min(try args.optionalInt("days") ?? 7, 10))
            var place: Place
            if let point = try coordinate(args, "latitude", "longitude") {
                place = Place(coordinate: point)
            } else if let name = try args.optionalString("place") {
                place = try await resolve(name, maps: maps, near: nil)
            } else {
                throw HostError.invalidArguments("Say where: place, or latitude and longitude (their location from iphone_location)")
            }
            let report = try await weather.weather(at: place.coordinate, hours: hours, days: days)
            place.timeZone = place.timeZone ?? timeZone
            return OperationResult(weatherJSON(report, place: place, units: units, now: now()), channel: ChannelUse(.data, "weatherkit"))
        }
    }

    // MARK: Places

    static func nonEmpty(_ args: Arguments, _ key: String) throws -> String {
        let text = try args.string(key).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw HostError.invalidArguments("\(key) is empty") }
        return text
    }

    /// Coordinates from two arguments, when both are given.
    static func coordinate(_ args: Arguments, _ latitude: String, _ longitude: String) throws -> Coordinate? {
        let lat = try args.optionalDouble(latitude), lon = try args.optionalDouble(longitude)
        guard let lat, let lon else {
            if lat != nil || lon != nil { throw HostError.invalidArguments("Give both \(latitude) and \(longitude)") }
            return nil
        }
        let point = Coordinate(latitude: lat, longitude: lon)
        guard point.isValid else { throw HostError.invalidArguments("\(latitude) and \(longitude) aren't a place on Earth") }
        return point
    }

    /// The place Maps finds first for a name, nearest `near` when given.
    static func resolve(_ name: String, maps: PlaceFinding, near: Coordinate?) async throws -> Place {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw HostError.invalidArguments("The place's name is empty") }
        guard let place = try await maps.search(trimmed, near: near, limit: 1).first else {
            throw HostError(.notFound, "Maps doesn't know “\(trimmed)”. Try a fuller name or an address.")
        }
        return place
    }

    static func placeJSON(_ place: Place, from origin: Coordinate?, units: Units, link: Bool = true) -> JSONValue {
        var json: [String: JSONValue] = [
            "latitude": .number(rounded(place.coordinate.latitude, 5)), "longitude": .number(rounded(place.coordinate.longitude, 5)),
        ]
        if let name = place.name { json["name"] = .string(name) }
        if let address = place.address, address != place.name { json["address"] = .string(address) }
        if let category = place.category { json["category"] = .string(category) }
        if let phone = place.phone { json["phone"] = .string(phone) }
        if let url = place.url { json["website"] = .string(url) }
        if let origin {
            let metres = origin.distance(to: place.coordinate)
            json["distance_m"] = .number(metres.rounded())
            json["distance"] = .string(units.distance(metres))
        }
        if link { json["maps_url"] = .string(placeURL(place)) }
        return .object(json)
    }

    // MARK: Routes

    static func routeJSON(_ route: Route, units: Units, timeZone: TimeZone, now: Date, steps: Bool) -> JSONValue {
        var json: [String: JSONValue] = [
            "travel_time_min": .number(max(1, (route.travelTime / 60).rounded())),
            "distance_m": .number(route.distance.rounded()),
            "distance": .string(units.distance(route.distance)),
        ]
        if let name = route.name { json["name"] = .string(name) }
        if let departure = route.departure { json["leave_at"] = .string(clock(departure, timeZone: timeZone, now: now)) }
        if let arrival = route.arrival { json["arrive_at"] = .string(clock(arrival, timeZone: timeZone, now: now)) }
        if !route.advisories.isEmpty { json["advisories"] = .array(route.advisories.map(JSONValue.string)) }
        if route.hasTolls { json["tolls"] = true }
        if steps, !route.steps.isEmpty {
            json["steps"] = .array(route.steps.prefix(40).map { step in
                var item: [String: JSONValue] = ["do": .string(step.instructions), "distance": .string(units.distance(step.distance))]
                if let notice = step.notice { item["notice"] = .string(notice) }
                return .object(item)
            })
        }
        return .object(json)
    }

    // MARK: The weather

    static func weatherJSON(_ report: WeatherReport, place: Place, units: Units, now: Date) -> JSONValue {
        let zone = place.timeZone ?? .autoupdatingCurrent
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = calendar.startOfDay(for: now)
        var result: [String: JSONValue] = [
            "place": placeJSON(place, from: nil, units: units, link: false),
            "time_zone": .string(zone.identifier),
            "units": ["temperature": .string(units.temperatureUnit), "wind": .string(units.speedUnit), "precipitation": .string(units.rainUnit)],
            "now": [
                "condition": .string(report.now.condition), "temperature": .number(units.temperature(report.now.temperature)),
                "feels_like": .number(units.temperature(report.now.feelsLike)), "humidity_percent": .number((report.now.humidity * 100).rounded()),
                "wind": .number(units.speed(report.now.windSpeed)), "wind_from": .string(report.now.windFrom),
                "uv_index": .number(Double(report.now.uvIndex)), "daylight": .bool(report.now.isDaylight),
                "at": .string(time(report.now.date, timeZone: zone)),
            ],
            "hours": .array(report.hours.map { hour in
                [
                    "time": .string(time(hour.date, timeZone: zone)), "condition": .string(hour.condition),
                    "temperature": .number(units.temperature(hour.temperature)),
                    "precipitation_chance": .number((hour.precipitationChance * 100).rounded()),
                    "precipitation": .number(units.rain(hour.precipitation)), "wind": .number(units.speed(hour.windSpeed)),
                ]
            }),
            "days": .array(report.days.map { day in
                let offset = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: day.date)).day ?? 0
                var json: [String: JSONValue] = [
                    "date": .string(dayString(day.date, timeZone: zone)), "day": .string(dayName(day.date, offset: offset, timeZone: zone)),
                    "condition": .string(day.condition), "high": .number(units.temperature(day.high)), "low": .number(units.temperature(day.low)),
                    "precipitation_chance": .number((day.precipitationChance * 100).rounded()), "precipitation": .number(units.rain(day.precipitation)),
                    "uv_index": .number(Double(day.uvIndex)),
                ]
                if let sunrise = day.sunrise { json["sunrise"] = .string(time(sunrise, timeZone: zone)) }
                if let sunset = day.sunset { json["sunset"] = .string(time(sunset, timeZone: zone)) }
                return .object(json)
            }),
            "attribution": ["text": .string(report.attribution.name), "url": .string(report.attribution.url)],
        ]
        if !report.alerts.isEmpty {
            result["alerts"] = .array(report.alerts.map { alert in
                var json: [String: JSONValue] = ["summary": .string(alert.summary), "severity": .string(alert.severity), "source": .string(alert.source)]
                if let url = alert.detailsURL { json["details_url"] = .string(url) }
                return .object(json)
            })
        }
        return .object(result)
    }

    // MARK: Links their iPhone opens in Maps

    /// A pin at the place, named.
    static func placeURL(_ place: Place) -> String {
        var items = [URLQueryItem(name: "ll", value: "\(rounded(place.coordinate.latitude, 6)),\(rounded(place.coordinate.longitude, 6))")]
        if let name = place.name ?? place.address { items.insert(URLQueryItem(name: "q", value: name), at: 0) }
        return mapsURL(items)
    }

    /// Directions from one place to the other, in Maps' own mode (cycling has no flag: Maps picks).
    static func directionsURL(from: Place, to: Place, mode: TravelMode) -> String {
        func point(_ place: Place) -> String { "\(rounded(place.coordinate.latitude, 6)),\(rounded(place.coordinate.longitude, 6))" }
        var items = [URLQueryItem(name: "saddr", value: point(from)), URLQueryItem(name: "daddr", value: point(to))]
        let flags: [TravelMode: String] = [.driving: "d", .walking: "w", .transit: "r"]
        if let flag = flags[mode] { items.append(URLQueryItem(name: "dirflg", value: flag)) }
        return mapsURL(items)
    }

    static func mapsURL(_ items: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "maps.apple.com"
        components.path = "/"
        components.queryItems = items
        // `+` and `&` inside a name must not read as a space or a new field.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url?.absoluteString ?? "https://maps.apple.com/"
    }

    // MARK: Wording

    static func rounded(_ value: Double, _ places: Int) -> Double {
        let scale = pow(10, Double(places))
        return (value * scale).rounded() / scale
    }

    static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    static func time(_ date: Date, timeZone: TimeZone) -> String { formatter("HH:mm", timeZone).string(from: date) }

    static func dayString(_ date: Date, timeZone: TimeZone) -> String { formatter("yyyy-MM-dd", timeZone).string(from: date) }

    /// "today", "tomorrow", else the weekday.
    static func dayName(_ date: Date, offset: Int, timeZone: TimeZone) -> String {
        switch offset {
        case 0: return "today"
        case 1: return "tomorrow"
        default: return formatter("EEEE", timeZone).string(from: date)
        }
    }

    /// "15:30" today, "tomorrow 07:10", else "Fri 15:30".
    static func clock(_ date: Date, timeZone: TimeZone, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let time = time(date, timeZone: timeZone)
        switch days {
        case 0: return time
        case 1: return "tomorrow \(time)"
        default: return "\(formatter("EEE", timeZone).string(from: date)) \(time)"
        }
    }

    /// The person's units, from the Mac's region: metric, the US's, or the UK's (miles, °C).
    struct Units: Sendable {
        var fahrenheit: Bool
        var miles: Bool
        var inches: Bool

        init(_ locale: Locale) {
            let system = locale.measurementSystem
            fahrenheit = system == .us
            miles = system == .us || system == .uk
            inches = system == .us
        }

        var temperatureUnit: String { fahrenheit ? "°F" : "°C" }
        var speedUnit: String { miles ? "mph" : "km/h" }
        var rainUnit: String { inches ? "in" : "mm" }

        func temperature(_ celsius: Double) -> Double { (fahrenheit ? celsius * 9 / 5 + 32 : celsius).rounded() }
        func speed(_ kmh: Double) -> Double { (miles ? kmh / 1.609344 : kmh).rounded() }
        func rain(_ millimetres: Double) -> Double { inches ? PlacesOperations.rounded(millimetres / 25.4, 2) : PlacesOperations.rounded(millimetres, 1) }

        /// "850 m", "12.3 km", "0.4 mi", "12 mi".
        func distance(_ metres: Double) -> String {
            if miles {
                let value = metres / 1609.344
                if value < 0.1 { return "\(Int((metres * 3.28084 / 10).rounded() * 10)) ft" }
                return value < 10 ? "\(PlacesOperations.rounded(value, 1)) mi" : "\(Int(value.rounded())) mi"
            }
            if metres < 1000 { return "\(Int((metres / 10).rounded() * 10)) m" }
            let km = metres / 1000
            return km < 10 ? "\(PlacesOperations.rounded(km, 1)) km" : "\(Int(km.rounded())) km"
        }
    }
}
