import CoreLocation
import Foundation

nonisolated enum MapDirectionsProvider: String, CaseIterable, Identifiable, Sendable {
    case appleMaps
    case googleMaps

    static let preferenceKey = "mapflick.directions.provider"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appleMaps: "Apple Maps"
        case .googleMaps: "Google Maps"
        }
    }
}

/// The selected place's name and coordinate, never a post caption or the viewer's location.
nonisolated struct MapDirectionsDestination: Equatable, Sendable {
    let name: String
    let latitude: Double
    let longitude: Double

    init?(name: String, coordinate: CLLocationCoordinate2D) {
        guard coordinate.latitude.isFinite,
              coordinate.longitude.isFinite,
              (-90.0...90.0).contains(coordinate.latitude),
              (-180.0...180.0).contains(coordinate.longitude) else {
            return nil
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = trimmedName.isEmpty ? "Selected location" : trimmedName
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }

    /// Request guidance to the POI pin, not a search for its name. Omit the
    /// origin so the map app uses its own live location, not a cached MapFlick fix.
    func url(for provider: MapDirectionsProvider) -> URL {
        // Double's String conversion is locale-independent and preserves precision.
        let coordinate = String(latitude) + "," + String(longitude)
        var components = URLComponents()
        components.scheme = "https"
        switch provider {
        case .appleMaps:
            components.host = "maps.apple.com"
            components.path = "/directions"
            components.queryItems = [
                URLQueryItem(name: "destination", value: coordinate),
                URLQueryItem(name: "mode", value: "driving"),
                URLQueryItem(name: "start", value: "0")
            ]
        case .googleMaps:
            components.host = "www.google.com"
            components.path = "/maps/dir/"
            components.queryItems = [
                URLQueryItem(name: "api", value: "1"),
                URLQueryItem(name: "destination", value: coordinate),
                URLQueryItem(name: "travelmode", value: "driving"),
                URLQueryItem(name: "dir_action", value: "navigate")
            ]
        }
        // Encode the coordinate separator as required by Google Maps URLs.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
            .replacingOccurrences(of: ",", with: "%2C")
        return components.url!
    }
}
