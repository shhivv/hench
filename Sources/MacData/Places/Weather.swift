import CoreLocation
import Foundation
import HostKit
import Security
import WeatherKit

/// The weather at a place: now, the next hours and the next days, in metric units (°C, km/h, mm), with the attribution
/// Apple requires wherever WeatherKit's data is shown.
public struct WeatherReport: Hashable, Sendable {
    public struct Now: Hashable, Sendable {
        public var date: Date
        public var condition: String
        public var temperature: Double
        public var feelsLike: Double
        /// 0 to 1.
        public var humidity: Double
        public var windSpeed: Double
        /// Where the wind blows from: "NE".
        public var windFrom: String
        public var uvIndex: Int
        public var isDaylight: Bool

        public init(date: Date, condition: String, temperature: Double, feelsLike: Double, humidity: Double, windSpeed: Double,
                    windFrom: String, uvIndex: Int, isDaylight: Bool) {
            self.date = date; self.condition = condition; self.temperature = temperature; self.feelsLike = feelsLike
            self.humidity = humidity; self.windSpeed = windSpeed; self.windFrom = windFrom; self.uvIndex = uvIndex
            self.isDaylight = isDaylight
        }
    }

    public struct Hour: Hashable, Sendable {
        public var date: Date
        public var condition: String
        public var temperature: Double
        /// 0 to 1.
        public var precipitationChance: Double
        public var precipitation: Double
        public var windSpeed: Double

        public init(date: Date, condition: String, temperature: Double, precipitationChance: Double, precipitation: Double, windSpeed: Double) {
            self.date = date; self.condition = condition; self.temperature = temperature
            self.precipitationChance = precipitationChance; self.precipitation = precipitation; self.windSpeed = windSpeed
        }
    }

    public struct Day: Hashable, Sendable {
        public var date: Date
        public var condition: String
        public var high: Double
        public var low: Double
        /// 0 to 1.
        public var precipitationChance: Double
        public var precipitation: Double
        public var sunrise: Date?
        public var sunset: Date?
        public var uvIndex: Int

        public init(date: Date, condition: String, high: Double, low: Double, precipitationChance: Double, precipitation: Double,
                    sunrise: Date? = nil, sunset: Date? = nil, uvIndex: Int = 0) {
            self.date = date; self.condition = condition; self.high = high; self.low = low
            self.precipitationChance = precipitationChance; self.precipitation = precipitation
            self.sunrise = sunrise; self.sunset = sunset; self.uvIndex = uvIndex
        }
    }

    /// A severe weather alert from a national weather service.
    public struct Alert: Hashable, Sendable {
        public var summary: String
        public var severity: String
        public var source: String
        public var detailsURL: String?

        public init(summary: String, severity: String, source: String, detailsURL: String? = nil) {
            self.summary = summary; self.severity = severity; self.source = source; self.detailsURL = detailsURL
        }
    }

    /// What has to go wherever the data is shown: the service's name and its legal page.
    public struct Attribution: Hashable, Sendable {
        public var name: String
        public var url: String

        public init(name: String, url: String) {
            self.name = name; self.url = url
        }
    }

    public var now: Now
    public var hours: [Hour]
    public var days: [Day]
    public var alerts: [Alert]
    public var attribution: Attribution

    public init(now: Now, hours: [Hour], days: [Day], alerts: [Alert] = [], attribution: Attribution) {
        self.now = now; self.hours = hours; self.days = days; self.alerts = alerts; self.attribution = attribution
    }
}

/// What Hench asks of a weather service.
public protocol WeatherProviding: Sendable {
    /// Why weather can't be had in this process, in a sentence; nil when it can.
    var missing: String? { get }
    /// The weather at `coordinate`: now, the next `hours` hours and the next `days` days (today first).
    func weather(at coordinate: Coordinate, hours: Int, days: Int) async throws -> WeatherReport
}

/// Whether this process may use WeatherKit: only an app signed with `com.apple.developer.weatherkit`, which its
/// provisioning profile grants once the App ID has WeatherKit (docs/hench-cloud.md, Setting up).
public enum WeatherEntitlement {
    public static let key = "com.apple.developer.weatherkit"
    /// Why WeatherKit can't be used here, in a sentence; nil when it can.
    public static let missing: String? = check()

    static func check() -> String? {
        guard let task = SecTaskCreateFromSelf(nil) else { return "the app's entitlements could not be read" }
        guard (SecTaskCopyValueForEntitlement(task, key as CFString, nil) as? Bool) == true else {
            return "this copy of Hench is not signed with the WeatherKit entitlement"
        }
        return nil
    }
}

/// Apple's weather, through WeatherKit.
public struct WeatherKitWeather: WeatherProviding {
    public init() {}

    public var missing: String? { WeatherEntitlement.missing }

    public func weather(at coordinate: Coordinate, hours: Int, days: Int) async throws -> WeatherReport {
        if let missing {
            throw HostError("unsupported", "Weather isn't available: \(missing). Search the web for the forecast instead.")
        }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let start = Date()
        let service = WeatherService.shared
        do {
            let (current, hourly, daily, alerts) = try await service.weather(
                for: location, including: .current,
                .hourly(startDate: start, endDate: start.addingTimeInterval(Double(max(hours, 1)) * 3600)),
                .daily(startDate: Calendar.current.startOfDay(for: start), endDate: start.addingTimeInterval(Double(max(days, 1)) * 86_400)),
                .alerts)
            let attribution = try await service.attribution
            return WeatherReport(
                now: .init(date: current.date, condition: current.condition.description, temperature: celsius(current.temperature),
                           feelsLike: celsius(current.apparentTemperature), humidity: current.humidity,
                           windSpeed: kmh(current.wind.speed), windFrom: current.wind.compassDirection.abbreviation,
                           uvIndex: current.uvIndex.value, isDaylight: current.isDaylight),
                hours: hourly.forecast.filter { $0.date > start.addingTimeInterval(-3600) }.prefix(hours).map {
                    .init(date: $0.date, condition: $0.condition.description, temperature: celsius($0.temperature),
                          precipitationChance: $0.precipitationChance, precipitation: millimetres($0.precipitationAmount),
                          windSpeed: kmh($0.wind.speed))
                },
                days: daily.forecast.prefix(days).map {
                    .init(date: $0.date, condition: $0.condition.description, high: celsius($0.highTemperature), low: celsius($0.lowTemperature),
                          precipitationChance: $0.precipitationChance, precipitation: millimetres(Self.precipitation($0)),
                          sunrise: $0.sun.sunrise, sunset: $0.sun.sunset, uvIndex: $0.uvIndex.value)
                },
                alerts: (alerts ?? []).map {
                    .init(summary: $0.summary, severity: $0.severity.description, source: $0.source, detailsURL: $0.detailsURL.absoluteString)
                },
                attribution: .init(name: attribution.serviceName, url: attribution.legalPageURL.absoluteString))
        } catch let error as HostError {
            throw error
        } catch {
            throw HostError(.targetUnavailable, "The weather couldn't be had (\((error as NSError).localizedDescription)). Try again, or search the web.")
        }
    }

    private static func precipitation(_ day: DayWeather) -> Measurement<UnitLength> {
        if #available(macOS 15.0, *) { return day.precipitationAmountByType.precipitation }
        return day.precipitationAmount
    }

    private func celsius(_ value: Measurement<UnitTemperature>) -> Double { value.converted(to: .celsius).value }
    private func kmh(_ value: Measurement<UnitSpeed>) -> Double { value.converted(to: .kilometersPerHour).value }
    private func millimetres(_ value: Measurement<UnitLength>) -> Double { value.converted(to: .millimeters).value }
}
