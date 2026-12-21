import CoreLocation
import Foundation
import MapKit

/// A navigation shortcut, not a permission area. The 50 km grouping distance
/// never replaces or expands the independent 5 km PostLocationCoverage rule.
struct PostLocationRegion: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let mapRegion: MKCoordinateRegion
    let fallbackTitle: String
}

enum MapTalkPostLocationRegions {
    static let groupingDistance: CLLocationDistance = 50_000

    private struct Point: Hashable {
        let latitude: Double
        let longitude: Double
        var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
        var vector: [Double] {
            let lat = latitude * .pi / 180
            let lon = longitude * .pi / 180
            return [cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)]
        }
    }

    private struct Cell: Hashable {
        let x: Int
        let y: Int
        let z: Int
        init(_ point: Point) {
            let size = groupingDistance / 6_330_000
            let vector = point.vector
            x = Int(floor(vector[0] / size))
            y = Int(floor(vector[1] / size))
            z = Int(floor(vector[2] / size))
        }
        init(x: Int, y: Int, z: Int) { self.x = x; self.y = y; self.z = z }
    }

    static func make(coordinates: [CLLocationCoordinate2D]) -> [PostLocationRegion] {
        let points = Set(coordinates.compactMap { coordinate -> Point? in
            guard coordinate.latitude.isFinite, coordinate.longitude.isFinite,
                  CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            return Point(latitude: coordinate.latitude,
                         longitude: abs(coordinate.latitude) == 90 ? 0
                            : coordinate.longitude == 180 ? -180 : coordinate.longitude)
        }).sorted { $0.latitude == $1.latitude ? $0.longitude < $1.longitude : $0.latitude < $1.latitude }
        var groups: [[Point]] = []
        var buckets: [Cell: [Int]] = [:]
        for point in points {
            let cell = Cell(point)
            let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
            var nearest: Int?
            var nearestDistance = groupingDistance
            for x in (cell.x - 1)...(cell.x + 1) {
                for y in (cell.y - 1)...(cell.y + 1) {
                    for z in (cell.z - 1)...(cell.z + 1) {
                        for index in buckets[Cell(x: x, y: y, z: z)] ?? [] {
                            let anchor = groups[index][0]
                            let distance = location.distance(from: CLLocation(latitude: anchor.latitude,
                                                                              longitude: anchor.longitude))
                            if distance < nearestDistance
                                || (distance == nearestDistance && index < (nearest ?? Int.max)) {
                                nearest = index
                                nearestDistance = distance
                            }
                        }
                    }
                }
            }
            if let nearest {
                groups[nearest].append(point)
            } else {
                buckets[cell, default: []].append(groups.count)
                groups.append([point])
            }
        }
        // Anchors stay fixed: a chain of visits cannot turn an entire coast
        // into one enormous navigation region. Input order cannot alter groups.
        return groups.map { points in
            let anchor = points[0]
            let id = CityResolver.key(anchor.coordinate)
            return PostLocationRegion(id: id, coordinate: anchor.coordinate, mapRegion: viewport(points),
                                      fallbackTitle: fallbackTitle(anchor.coordinate))
        }
    }

    private static func viewport(_ points: [Point]) -> MKCoordinateRegion {
        let latitudes = points.map(\.latitude)
        let minLatitude = latitudes.min() ?? 0
        let maxLatitude = latitudes.max() ?? 0
        let latitude = (minLatitude + maxLatitude) / 2
        let longitudes = points.map { $0.longitude < 0 ? $0.longitude + 360 : $0.longitude }.sorted()
        var largestGap = -Double.infinity
        var arcStart = longitudes[0]
        for index in longitudes.indices {
            let next = index + 1 < longitudes.count ? longitudes[index + 1] : longitudes[0] + 360
            if next - longitudes[index] > largestGap {
                largestGap = next - longitudes[index]
                arcStart = next.truncatingRemainder(dividingBy: 360)
            }
        }
        let longitudeWidth = max(0, 360 - largestGap)
        let centerLongitude = (arcStart + longitudeWidth / 2 + 180).truncatingRemainder(dividingBy: 360) - 180
        let longitudePadding = 0.14 / max(0.01, cos(latitude * .pi / 180))
        return .init(center: .init(latitude: latitude, longitude: centerLongitude),
            span: .init(latitudeDelta: min(180, max(0.18, (maxLatitude - minLatitude + 0.14) * 1.15)),
                        longitudeDelta: abs(latitude) > 89.8 ? 360
                            : min(360, max(longitudePadding, (longitudeWidth + longitudePadding) * 1.15))))
    }

    private static func fallbackTitle(_ coordinate: CLLocationCoordinate2D) -> String {
        let latitude = String(format: "%.1f°%@", abs(coordinate.latitude), coordinate.latitude < 0 ? "S" : "N")
        let longitude = String(format: "%.1f°%@", abs(coordinate.longitude), coordinate.longitude < 0 ? "W" : "E")
        return "Region · \(latitude), \(longitude)"
    }
}
