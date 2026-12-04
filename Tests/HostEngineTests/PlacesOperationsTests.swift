import Foundation
import HostKit
import MacData
import XCTest
@testable import HostEngine

/// Stands in for Maps: answers searches from a table and routes as told, and remembers what it was asked.
private final class FakeMaps: PlaceFinding, @unchecked Sendable {
    private let lock = NSLock()
    var places: [String: [Place]] = [:]
    var routes: [Route] = []
    private(set) var searches: [(query: String, center: Coordinate?, limit: Int)] = []
    private(set) var asked: [(from: Place, to: Place, mode: TravelMode, departing: Date?, arriving: Date?)] = []

    func search(_ query: String, near center: Coordinate?, limit: Int) async throws -> [Place] {
        lock.withLock {
            searches.append((query, center, limit))
            return Array((places[query] ?? []).prefix(limit))
        }
    }

    func routes(from: Place, to: Place, mode: TravelMode, departing: Date?, arriving: Date?) async throws -> [Route] {
        lock.withLock {
            asked.append((from, to, mode, departing, arriving))
            return routes
        }
    }
}

/// Stands in for WeatherKit.
private final class FakeWeather: WeatherProviding, @unchecked Sendable {
    var missing: String?
    var report: WeatherReport
    private(set) var asked: [(Coordinate, Int, Int)] = []

    init(missing: String? = nil, report: WeatherReport) {
        self.missing = missing
        self.report = report
    }

    func weather(at coordinate: Coordinate, hours: Int, days: Int) async throws -> WeatherReport {
        asked.append((coordinate, hours, days))
        return report
    }
}

/// maps_search, maps_directions and weather, shaped from Maps and the weather as fakes give them: no network.
final class PlacesOperationsTests: XCTestCase {
    private var maps: FakeMaps!
    private var weather: FakeWeather!
    private var registry: OperationRegistry!
    private let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    /// Thursday 3 December 2026, 14:00 in Chennai.
    private let now = Date(timeIntervalSince1970: 1_796_286_600)

    private let home = Coordinate(latitude: 13.0418, longitude: 80.2341)
    private lazy var cafe = Place(name: "Blue Tokai", address: "12 Khader Nawaz Khan Rd, Chennai", coordinate: Coordinate(latitude: 13.0600, longitude: 80.2500),
                                  category: "cafe", phone: "+91 44 0000 0000", url: "https://bluetokai.com")
    private lazy var chennai = Place(name: "Chennai", address: "Chennai, Tamil Nadu, India", coordinate: Coordinate(latitude: 13.0827, longitude: 80.2707),
                                     timeZone: kolkata)
    private lazy var airport = Place(name: "Chennai International Airport", coordinate: Coordinate(latitude: 12.9941, longitude: 80.1709))

    override func setUp() {
        maps = FakeMaps()
        weather = FakeWeather(report: report())
        register(locale: Locale(identifier: "en_IN"))
    }

    private func register(locale: Locale) {
        registry = OperationRegistry()
        let now = self.now
        PlacesOperations.register(registry, maps: maps, weather: weather, locale: locale, timeZone: kolkata, now: { now })
    }

    private func report() -> WeatherReport {
        let hour: TimeInterval = 3600
        return WeatherReport(
            now: .init(date: now, condition: "Partly Cloudy", temperature: 29.4, feelsLike: 33.2, humidity: 0.71, windSpeed: 12.3, windFrom: "NE",
                       uvIndex: 6, isDaylight: true),
            hours: [.init(date: now.addingTimeInterval(hour), condition: "Rain", temperature: 27.6, precipitationChance: 0.62, precipitation: 3.24,
                          windSpeed: 18)],
            days: [
                .init(date: now.addingTimeInterval(-8 * hour), condition: "Rain", high: 30.6, low: 24.2, precipitationChance: 0.8, precipitation: 12.04,
                      sunrise: now.addingTimeInterval(-7.75 * hour), sunset: now.addingTimeInterval(3.75 * hour), uvIndex: 7),
                .init(date: now.addingTimeInterval(16 * hour), condition: "Cloudy", high: 31, low: 25, precipitationChance: 0.2, precipitation: 0),
                .init(date: now.addingTimeInterval(40 * hour), condition: "Clear", high: 32, low: 25, precipitationChance: 0, precipitation: 0),
            ],
            alerts: [.init(summary: "Heavy rain warning", severity: "severe", source: "IMD", detailsURL: "https://example.com/alert")],
            attribution: .init(name: "Apple Weather", url: "https://developer.apple.com/weatherkit/data-source-attribution/"))
    }

    private var context: OperationContext {
        OperationContext(caller: Caller(.local, name: "mcp:test"), scope: "session-s", ledger: NoLedger(),
                         policy: PolicyEngine(config: HostConfig()) { _ in nil }, approvals: nil, approvalTimeout: 5, asksForRisks: false)
    }

    private func run(_ name: String, _ args: [String: JSONValue]) async throws -> JSONValue {
        let operation = try XCTUnwrap(registry.operation(named: name))
        return try await operation.handler(Arguments(args), context).structured
    }

    private func code(_ name: String, _ args: [String: JSONValue]) async -> String? {
        do {
            _ = try await run(name, args)
            return nil
        } catch {
            return HostError.from(error).code.rawValue
        }
    }

    // MARK: Tests

    func testTheOperationsReadAndReachBeyondTheMac() throws {
        for name in ["maps_search", "maps_directions", "weather"] {
            let spec = try XCTUnwrap(registry.operation(named: name)?.spec, name)
            XCTAssertTrue(spec.readOnly, name)
            XCTAssertTrue(spec.openWorld, name)
            XCTAssertEqual(spec.opClass, .data, name)
        }
        XCTAssertEqual(registry.operation(named: "maps_search")?.spec.inputSchema["required"], ["query"])
        XCTAssertEqual(registry.operation(named: "maps_directions")?.spec.inputSchema["properties"]?["mode"]?["enum"],
                       ["driving", "walking", "transit", "cycling"])
        let host = ActionHost(options: .init(supportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID())"),
                                             loadSettings: false, startKillSwitch: false, persistTasks: false))
        HostSetup.install(on: host)
        for name in ["maps_search", "maps_directions", "weather"] { XCTAssertNotNil(host.operations.operation(named: name), "\(name) is installed") }
    }

    func testSearchNearCoordinatesGivesCompactPlacesWithDistanceAndALinkToMaps() async throws {
        maps.places["coffee"] = [cafe, cafe, cafe]
        let result = try await run("maps_search", ["query": "coffee", "latitude": .number(home.latitude), "longitude": .number(home.longitude), "limit": 2])
        XCTAssertEqual(maps.searches.first?.center, home)
        XCTAssertEqual(maps.searches.first?.limit, 2)
        let places = try XCTUnwrap(result["places"]?.arrayValue)
        XCTAssertEqual(places.count, 2)
        let first = places[0]
        XCTAssertEqual(first["name"], "Blue Tokai")
        XCTAssertEqual(first["address"], "12 Khader Nawaz Khan Rd, Chennai")
        XCTAssertEqual(first["category"], "cafe")
        XCTAssertEqual(first["website"], "https://bluetokai.com")
        XCTAssertEqual(first["latitude"], 13.06)
        XCTAssertEqual(first["distance_m"]?.doubleValue ?? 0, 2700, accuracy: 100)
        XCTAssertEqual(first["distance"], "2.7 km")
        XCTAssertEqual(first["maps_url"], "https://maps.apple.com/?q=Blue%20Tokai&ll=13.06,80.25")
        XCTAssertNil(result["near"], "no place was named")
    }

    func testSearchNearANamedPlaceFindsThePlaceFirst() async throws {
        maps.places["Chennai"] = [chennai]
        maps.places["coffee"] = [cafe]
        let result = try await run("maps_search", ["query": "coffee", "near": "Chennai"])
        XCTAssertEqual(maps.searches.map(\.query), ["Chennai", "coffee"])
        XCTAssertEqual(maps.searches.last?.center, chennai.coordinate)
        XCTAssertEqual(result["near"]?["name"], "Chennai")
        XCTAssertNil(result["near"]?["maps_url"])
        XCTAssertNotNil(result["places"]?[0]?["distance"])

        let unknown = await code("maps_search", ["query": "coffee", "near": "Atlantis"])
        XCTAssertEqual(unknown, "not_found")
        let half = await code("maps_search", ["query": "coffee", "latitude": 13])
        XCTAssertEqual(half, "invalid_arguments", "both coordinates or neither")
        let offEarth = await code("maps_search", ["query": "coffee", "latitude": 113, "longitude": 80])
        XCTAssertEqual(offEarth, "invalid_arguments")
        let empty = await code("maps_search", ["query": "  "])
        XCTAssertEqual(empty, "invalid_arguments")
    }

    func testDirectionsFromWhereTheyAreGiveTimesDistanceAndMapsDirections() async throws {
        maps.places["the airport"] = [airport]
        maps.routes = [
            Route(name: "GST Road", travelTime: 31 * 60 + 20, distance: 14_480, departure: now, arrival: now.addingTimeInterval(31 * 60 + 20),
                  advisories: ["Road work"], hasTolls: true, steps: [RouteStep(instructions: "Turn left onto GST Road", distance: 420)]),
            Route(travelTime: 40 * 60, distance: 16_200, departure: now, arrival: now.addingTimeInterval(36 * 3600)),
        ]
        let result = try await run("maps_directions", ["from_latitude": .number(home.latitude), "from_longitude": .number(home.longitude),
                                                       "to": "the airport"])
        XCTAssertEqual(maps.searches.first?.center, home, "the airport nearest them")
        XCTAssertEqual(maps.asked.first?.mode, .driving)
        XCTAssertEqual(result["mode"], "driving")
        XCTAssertEqual(result["to"]?["name"], "Chennai International Airport")
        XCTAssertEqual(result["from"]?["latitude"], .number(home.latitude))
        let routes = try XCTUnwrap(result["routes"]?.arrayValue)
        XCTAssertEqual(routes[0]["name"], "GST Road")
        XCTAssertEqual(routes[0]["travel_time_min"], 31)
        XCTAssertEqual(routes[0]["distance"], "14 km")
        XCTAssertEqual(routes[0]["leave_at"], "14:00")
        XCTAssertEqual(routes[0]["arrive_at"], "14:31")
        XCTAssertEqual(routes[0]["advisories"], ["Road work"])
        XCTAssertEqual(routes[0]["tolls"], true)
        XCTAssertNil(routes[0]["steps"], "turns only when asked")
        XCTAssertNil(routes[1]["tolls"])
        XCTAssertEqual(routes[1]["arrive_at"], "Sat 02:00")
        XCTAssertEqual(result["maps_url"], "https://maps.apple.com/?saddr=13.0418,80.2341&daddr=12.9941,80.1709&dirflg=d")

        let transit = try await run("maps_directions", ["from": "the airport", "to_latitude": .number(home.latitude), "to_longitude": .number(home.longitude),
                                                        "mode": "transit", "arrive_by": "2026-12-03T18:00:00+05:30", "steps": true])
        XCTAssertEqual(maps.asked.last?.mode, .transit)
        XCTAssertEqual(maps.asked.last?.arriving, ISO8601DateFormatter().date(from: "2026-12-03T18:00:00+05:30"))
        XCTAssertEqual(transit["maps_url"]?.stringValue?.hasSuffix("&dirflg=r"), true)
        XCTAssertEqual(transit["routes"]?[0]?["steps"], [["do": "Turn left onto GST Road", "distance": "420 m"]])

        let nowhere = await code("maps_directions", ["to": "the airport"])
        XCTAssertEqual(nowhere, "invalid_arguments", "from is needed: the Mac doesn't know where they are")
        let badMode = await code("maps_directions", ["from": "the airport", "to": "the airport", "mode": "teleport"])
        XCTAssertEqual(badMode, "invalid_arguments")
        maps.routes = []
        let none = await code("maps_directions", ["from": "the airport", "to": "the airport", "mode": "walking"])
        XCTAssertEqual(none, "not_found")
    }

    func testWeatherForANamedPlaceIsInItsTimeZoneAndCarriesTheAttribution() async throws {
        maps.places["Chennai"] = [chennai]
        let result = try await run("weather", ["place": "Chennai", "hours": 6, "days": 3])
        XCTAssertEqual(weather.asked.first?.0, chennai.coordinate)
        XCTAssertEqual(weather.asked.first?.1, 6)
        XCTAssertEqual(weather.asked.first?.2, 3)
        XCTAssertEqual(result["place"]?["name"], "Chennai")
        XCTAssertEqual(result["time_zone"], "Asia/Kolkata")
        XCTAssertEqual(result["units"], ["temperature": "°C", "wind": "km/h", "precipitation": "mm"])
        let now = try XCTUnwrap(result["now"])
        XCTAssertEqual(now["condition"], "Partly Cloudy")
        XCTAssertEqual(now["temperature"], 29)
        XCTAssertEqual(now["feels_like"], 33)
        XCTAssertEqual(now["humidity_percent"], 71)
        XCTAssertEqual(now["wind"], 12)
        XCTAssertEqual(now["wind_from"], "NE")
        XCTAssertEqual(now["at"], "14:00")
        XCTAssertEqual(result["hours"], [["time": "15:00", "condition": "Rain", "temperature": 28, "precipitation_chance": 62, "precipitation": 3.2,
                                          "wind": 18]])
        let days = try XCTUnwrap(result["days"]?.arrayValue)
        XCTAssertEqual(days.map { $0["day"] }, ["today", "tomorrow", "Saturday"])
        XCTAssertEqual(days[0]["date"], "2026-12-03")
        XCTAssertEqual(days[0]["high"], 31)
        XCTAssertEqual(days[0]["low"], 24)
        XCTAssertEqual(days[0]["precipitation"], 12)
        XCTAssertEqual(days[0]["sunrise"], "06:15")
        XCTAssertEqual(days[0]["sunset"], "17:45")
        XCTAssertNil(days[1]["sunrise"])
        XCTAssertEqual(result["alerts"], [["summary": "Heavy rain warning", "severity": "severe", "source": "IMD", "details_url": "https://example.com/alert"]])
        XCTAssertEqual(result["attribution"], ["text": "Apple Weather", "url": "https://developer.apple.com/weatherkit/data-source-attribution/"])
    }

    func testWeatherInTheirUnitsAndAtCoordinates() async throws {
        register(locale: Locale(identifier: "en_US"))
        let result = try await run("weather", ["latitude": .number(home.latitude), "longitude": .number(home.longitude)])
        XCTAssertTrue(maps.searches.isEmpty, "coordinates need no geocoding")
        XCTAssertEqual(weather.asked.first?.1, 12, "twelve hours unless asked")
        XCTAssertEqual(weather.asked.first?.2, 7, "a week unless asked")
        XCTAssertEqual(result["units"], ["temperature": "°F", "wind": "mph", "precipitation": "in"])
        XCTAssertEqual(result["now"]?["temperature"], 85)
        XCTAssertEqual(result["now"]?["wind"], 8)
        XCTAssertEqual(result["hours"]?[0]?["precipitation"], 0.13)
        XCTAssertEqual(result["time_zone"], "Asia/Kolkata", "the Mac's own, for coordinates")
        XCTAssertNil(result["place"]?["name"])
        let nowhere = await code("weather", [:])
        XCTAssertEqual(nowhere, "invalid_arguments")
    }

    func testWithoutWeatherKitTheWeatherSaysSoAndSuggestsTheWeb() async throws {
        weather.missing = "this copy of Hench is not signed with the WeatherKit entitlement"
        maps.places["Chennai"] = [chennai]
        do {
            _ = try await run("weather", ["place": "Chennai"])
            XCTFail("weather without WeatherKit")
        } catch {
            let failure = HostError.from(error)
            XCTAssertEqual(failure.code.rawValue, "unsupported")
            XCTAssertTrue(failure.message.contains("Search the web"), failure.message)
        }
        XCTAssertTrue(maps.searches.isEmpty, "nothing was looked up first")
        XCTAssertTrue(weather.asked.isEmpty)
    }

    func testTheRealWeatherIsOffInAProcessWithoutTheEntitlement() async {
        // A test process is not signed for WeatherKit: the real provider refuses before it touches the network.
        XCTAssertNotNil(WeatherEntitlement.missing)
        do {
            _ = try await WeatherKitWeather().weather(at: home, hours: 1, days: 1)
            XCTFail("WeatherKit without its entitlement")
        } catch {
            XCTAssertEqual(HostError.from(error).code.rawValue, "unsupported")
        }
    }

    func testDistancesReadInTheirUnits() {
        let metric = PlacesOperations.Units(Locale(identifier: "en_IN"))
        XCTAssertEqual(metric.distance(84), "80 m")
        XCTAssertEqual(metric.distance(2_740), "2.7 km")
        XCTAssertEqual(metric.distance(14_480), "14 km")
        let us = PlacesOperations.Units(Locale(identifier: "en_US"))
        XCTAssertEqual(us.distance(60), "200 ft")
        XCTAssertEqual(us.distance(2_740), "1.7 mi")
        XCTAssertEqual(us.distance(40_000), "25 mi")
        let uk = PlacesOperations.Units(Locale(identifier: "en_GB"))
        XCTAssertEqual(uk.temperatureUnit, "°C")
        XCTAssertEqual(uk.speedUnit, "mph")
        XCTAssertEqual(PlacesOperations.mapsURL([URLQueryItem(name: "q", value: "Ben & Jerry's + Co")]),
                       "https://maps.apple.com/?q=Ben%20%26%20Jerry's%20%2B%20Co")
    }
}
