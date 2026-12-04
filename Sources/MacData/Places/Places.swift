import Foundation

// Places and ways to them, as Hench asks Maps (docs/hench-device.md). `MapKitPlaces` answers with MapKit; tests use a
// fake, so nothing here needs the network to be shaped and checked.

/// A point on Earth, in degrees.
public struct Coordinate: Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// Metres to `other` along the surface (haversine, on a sphere of the Earth's mean radius).
    public func distance(to other: Coordinate) -> Double {
        let radius = 6_371_000.0
        let lat1 = latitude * .pi / 180, lat2 = other.latitude * .pi / 180
        let dLat = lat2 - lat1, dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * radius * atan2(sqrt(a), sqrt(1 - a))
    }
}

/// A place Maps knows: a business, a landmark, an address.
public struct Place: Hashable, Sendable {
    public var name: String?
    public var address: String?
    public var coordinate: Coordinate
    /// What kind of place it is ("cafe", "pharmacy"), when Maps says.
    public var category: String?
    public var phone: String?
    public var url: String?
    /// The place's own time zone, when Maps knows it.
    public var timeZone: TimeZone?

    public init(name: String? = nil, address: String? = nil, coordinate: Coordinate, category: String? = nil, phone: String? = nil,
                url: String? = nil, timeZone: TimeZone? = nil) {
        self.name = name; self.address = address; self.coordinate = coordinate; self.category = category
        self.phone = phone; self.url = url; self.timeZone = timeZone
    }
}

public enum TravelMode: String, CaseIterable, Sendable {
    case driving, walking, transit, cycling
}

/// One way to get somewhere.
public struct Route: Hashable, Sendable {
    /// What the route is known by ("NH 48"), when Maps names it.
    public var name: String?
    public var travelTime: TimeInterval
    /// Metres.
    public var distance: Double
    public var departure: Date?
    public var arrival: Date?
    public var advisories: [String]
    public var hasTolls: Bool
    public var steps: [RouteStep]

    public init(name: String? = nil, travelTime: TimeInterval, distance: Double, departure: Date? = nil, arrival: Date? = nil,
                advisories: [String] = [], hasTolls: Bool = false, steps: [RouteStep] = []) {
        self.name = name; self.travelTime = travelTime; self.distance = distance; self.departure = departure
        self.arrival = arrival; self.advisories = advisories; self.hasTolls = hasTolls; self.steps = steps
    }
}

public struct RouteStep: Hashable, Sendable {
    public var instructions: String
    /// Metres.
    public var distance: Double
    public var notice: String?

    public init(instructions: String, distance: Double, notice: String? = nil) {
        self.instructions = instructions; self.distance = distance; self.notice = notice
    }
}

/// What Hench asks of Maps.
public protocol PlaceFinding: Sendable {
    /// Places matching `query` ("coffee", "Chennai airport", an address), most relevant first; near `center` when given.
    func search(_ query: String, near center: Coordinate?, limit: Int) async throws -> [Place]
    /// Ways from one place to another, best first. Transit gives one, with times: Maps only estimates it.
    func routes(from: Place, to: Place, mode: TravelMode, departing: Date?, arriving: Date?) async throws -> [Route]
}
