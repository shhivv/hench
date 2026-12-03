import CoreLocation
import Foundation
import HostKit
import MapKit

/// Maps on this Mac: MKLocalSearch for places, MKDirections for routes (transit only as an estimate, which is all
/// MapKit gives for it). Needs the network; no permission.
public struct MapKitPlaces: PlaceFinding {
    /// How far around a center a search looks first, in metres.
    static let searchSpan: CLLocationDistance = 10_000

    public init() {}

    public func search(_ query: String, near center: Coordinate?, limit: Int) async throws -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.pointOfInterest, .address]
        if let center {
            request.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude),
                                                latitudinalMeters: Self.searchSpan, longitudinalMeters: Self.searchSpan)
        }
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.prefix(limit).map(Self.place)
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        } catch {
            throw Self.failure(error)
        }
    }

    public func routes(from: Place, to: Place, mode: TravelMode, departing: Date?, arriving: Date?) async throws -> [Route] {
        let request = MKDirections.Request()
        request.source = Self.item(from)
        request.destination = Self.item(to)
        request.transportType = Self.transport(mode)
        if let arriving { request.arrivalDate = arriving } else if let departing { request.departureDate = departing }
        do {
            if mode == .transit {
                let eta = try await MKDirections(request: request).calculateETA()
                return [Route(travelTime: eta.expectedTravelTime, distance: eta.distance, departure: eta.expectedDepartureDate,
                              arrival: eta.expectedArrivalDate)]
            }
            request.requestsAlternateRoutes = true
            let response = try await MKDirections(request: request).calculate()
            return response.routes.map { route in
                // Driving and walking times come without a clock: leaving now (or when asked), or early enough to arrive.
                let departure = arriving.map { $0.addingTimeInterval(-route.expectedTravelTime) } ?? departing ?? Date()
                return Route(name: route.name.isEmpty ? nil : route.name, travelTime: route.expectedTravelTime, distance: route.distance,
                             departure: departure, arrival: arriving ?? departure.addingTimeInterval(route.expectedTravelTime),
                             advisories: route.advisoryNotices, hasTolls: route.hasTolls,
                             steps: route.steps.filter { !$0.instructions.isEmpty }.map {
                                 RouteStep(instructions: $0.instructions, distance: $0.distance, notice: $0.notice)
                             })
            }
        } catch let error as MKError where error.code == .directionsNotFound || error.code == .placemarkNotFound {
            throw HostError(.notFound, "Maps has no \(mode.rawValue) route between those places.")
        } catch {
            throw Self.failure(error)
        }
    }

    // MARK: MapKit's types

    static func place(_ item: MKMapItem) -> Place {
        var place = Place(name: item.name, coordinate: coordinate(item), phone: item.phoneNumber, url: item.url?.absoluteString,
                          timeZone: item.timeZone)
        place.address = address(item)
        place.category = item.pointOfInterestCategory.map(category)
        return place
    }

    static func coordinate(_ item: MKMapItem) -> Coordinate {
        if #available(macOS 26.0, *) {
            let point = item.location.coordinate
            return Coordinate(latitude: point.latitude, longitude: point.longitude)
        }
        let point = item.placemark.coordinate
        return Coordinate(latitude: point.latitude, longitude: point.longitude)
    }

    static func address(_ item: MKMapItem) -> String? {
        let text: String?
        if #available(macOS 26.0, *) {
            text = item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true) ?? item.address?.fullAddress
        } else {
            text = item.placemark.title
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    /// "MKPOICategoryCafe" reads "cafe"; "MKPOICategoryEVCharger" reads "ev charger".
    static func category(_ category: MKPointOfInterestCategory) -> String {
        let raw = category.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")
        var words: [String] = []
        var word = ""
        let characters = Array(raw)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            // A new word at a capital that follows a lowercase letter, or ends a run of capitals ("EVCharger").
            if character.isUppercase, !word.isEmpty, word.last?.isLowercase == true || next?.isLowercase == true {
                words.append(word)
                word = ""
            }
            word.append(character)
        }
        if !word.isEmpty { words.append(word) }
        return words.joined(separator: " ").lowercased()
    }

    static func item(_ place: Place) -> MKMapItem {
        let point = CLLocationCoordinate2D(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
        let item: MKMapItem
        if #available(macOS 26.0, *) {
            item = MKMapItem(location: CLLocation(latitude: point.latitude, longitude: point.longitude), address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: point))
        }
        item.name = place.name
        return item
    }

    static func transport(_ mode: TravelMode) -> MKDirectionsTransportType {
        switch mode {
        case .driving: return .automobile
        case .walking: return .walking
        case .transit: return .transit
        case .cycling: return .cycling
        }
    }

    static func failure(_ error: Error) -> HostError {
        if let error = error as? HostError { return error }
        let reason = (error as NSError).localizedDescription
        return HostError(.targetUnavailable, "Maps couldn't answer (\(reason)). Try again, or search the web.")
    }
}
