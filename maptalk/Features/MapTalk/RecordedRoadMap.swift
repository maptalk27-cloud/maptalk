import MapKit
import SwiftUI

struct RecordedRoadLayer: MapContent {
    let roads: [RecordedRoad]
    let selectedID: UUID?
    var offersAccessiblePlayback = false
    var play: (UUID) -> Void = { _ in }
#if DEBUG && targetEnvironment(simulator)
    private static let exposesTestCoordinates = ProcessInfo.processInfo.arguments.contains("--road-memory-uitest")
#endif
    var body: some MapContent {
        ForEach(roads, id: \.id) { road in
            let selected = selectedID == road.id
            let tint = selected ? Color(red: 0.05, green: 0.46, blue: 0.43)
                                : Color(red: 0.13, green: 0.53, blue: 0.64)
            // One continuous, stationary ink stroke. Its soft surround keeps
            // it legible over both road labels and dark satellite imagery.
            if selected {
                MapPolyline(coordinates: road.coordinates)
                    .stroke(tint.opacity(0.17), style: .init(lineWidth: 11, lineCap: .round, lineJoin: .round))
            }
            MapPolyline(coordinates: road.coordinates)
                .stroke(.white.opacity(0.90), style: .init(lineWidth: selected ? 7 : 6, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: road.coordinates)
                .stroke(tint, style: .init(lineWidth: selected ? 5 : 3, lineCap: .round, lineJoin: .round))
            if !road.coordinates.isEmpty {
                let midpoint = road.coordinates[road.coordinates.count / 2]
                // Sighted users tap the stroke itself. Keep the same action
                // discoverable by VoiceOver without drawing a playback badge.
                if offersAccessiblePlayback, !selected {
                    Annotation("Recorded road", coordinate: midpoint) {
                        Button { play(road.id) } label: {
                            Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play recorded road")
                    }.annotationTitles(.hidden)
                }
#if DEBUG && targetEnvironment(simulator)
                if Self.exposesTestCoordinates {
                    Annotation("", coordinate: midpoint) {
                        Color.clear.frame(width: 2, height: 2)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Road midpoint")
                            .accessibilityIdentifier("road-memory.probe.\(road.id)")
                    }.annotationTitles(.hidden)
                }
#endif
            }
        }
    }
}

enum RecordedRoadGeometry {
    /// This is a hit test *after* a single tap, never a view over the map or a pan handler.
    static func tapped(_ point: CGPoint, in roads: [RecordedRoad],
                       project: (CLLocationCoordinate2D) -> CGPoint?) -> UUID? {
        var nearest = CGFloat(19 * 19)
        var id: UUID?
        for road in roads {
            var previous: CGPoint?
            for coordinate in road.coordinates {
                let current = project(coordinate)
                defer { previous = current }
                guard let a = previous, let b = current else { continue }
                let dx = b.x - a.x, dy = b.y - a.y
                let f = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / max(0.001, dx * dx + dy * dy)))
                let x = point.x - (a.x + dx * f), y = point.y - (a.y + dy * f)
                let d = x * x + y * y
                if d < nearest { nearest = d; id = road.id }
            }
        }
        return id
    }
}
