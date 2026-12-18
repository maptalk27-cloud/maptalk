import Combine
import CoreLocation
import MapKit
import SwiftUI

struct MapPostPlacementArea: MapContent {
    let polygons: [MapPostPinCoverageCache.Part]
    let scheme: ColorScheme
    let editing: Bool
    var layer: MapTalkMapLayer = .standard

    private var colors: (fill: Color, edge: Color) {
        if layer == .satellite {
            return (Color(red: 0.27, green: 0.86, blue: 0.70), Color(red: 0.79, green: 1, blue: 0.90))
        }
        if scheme == .dark {
            return (Color(red: 0.20, green: 0.78, blue: 0.68), Color(red: 0.46, green: 0.87, blue: 0.76))
        }
        return (Color(red: 0.23, green: 0.70, blue: 0.55), Color(red: 0.17, green: 0.49, blue: 0.38))
    }

    var body: some MapContent {
        let satellite = layer == .satellite
        let palette = colors
        let fill = (satellite || scheme == .dark ? 0.09 : 0.12) + (editing ? 0.04 : 0)
        let edge = (satellite ? 0.78 : 0.60) + (editing ? 0.16 : 0)
        ForEach(polygons) { part in
            if satellite {
                MapPolygon(part.polygon)
                    .foregroundStyle(.clear)
                    .stroke(.black.opacity(0.48), lineWidth: 2.2)
            }
            MapPolygon(part.polygon)
                .foregroundStyle(palette.fill.opacity(fill))
                .stroke(palette.edge.opacity(edge), lineWidth: 1)
        }
    }

    // Camera gestures are disabled during pickup. Project only for the lift;
    // only the gradient below observes the moving tip.
    @ViewBuilder
    func highlight(_ drag: MapEditablePostPinDrag, using proxy: MapProxy, frame: CGRect) -> some View {
        if drag.isActive, !polygons.isEmpty {
            TraceHighlight(drag: drag, ink: colors.edge, outline: visibleOutline(proxy, frame: frame))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func visibleOutline(_ proxy: MapProxy, frame: CGRect) -> Path {
        var visible = MKMapRect.null
        for x in [frame.minX, frame.maxX] {
            for y in [frame.minY, frame.maxY] {
                guard let corner = proxy.convert(CGPoint(x: x, y: y), from: .global) else { return Path() }
                visible = visible.union(MKMapRect(origin: MKMapPoint(corner), size: .init(width: 1, height: 1)))
            }
        }
        var path = Path()
        for part in polygons where part.polygon.boundingMapRect.intersects(visible) {
            for ring in [part.polygon] + (part.polygon.interiorPolygons ?? []) where ring.pointCount > 1 {
                let points = ring.points()
                var start = true
                for i in 0...ring.pointCount {
                    let point = points[i % ring.pointCount]
                    guard let p = proxy.convert(point.coordinate, to: .global) else { start = true; continue }
                    if start { path.move(to: p) } else { path.addLine(to: p) }
                    start = false
                }
            }
        }
        return path
    }

    private struct TraceHighlight: View {
        let drag: MapEditablePostPinDrag
        let ink: Color
        let outline: Path

        var body: some View {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                let tip = drag.tip
                Canvas { context, _ in
                    context.translateBy(x: -frame.minX, y: -frame.minY)
                    context.clip(to: Path(CGRect(x: tip.x - 80, y: tip.y - 80, width: 160, height: 160)))
                    context.stroke(outline, with: .radialGradient(
                        Gradient(colors: [ink, ink.opacity(0)]), center: tip, startRadius: 10, endRadius: 80
                    ), lineWidth: 1.25)
                }
            }
        }
    }
}

/// A visit leaves a trace. The live location only grants temporary placement.
struct MapPostTraceUpdates: ViewModifier {
    static let preferenceKey = "maptalk.show-territory"
    @AppStorage(Self.preferenceKey) private var showTerritory = true
    let cache: MapPostPinCoverageCache
    let environment: AppEnvironment
    let editing: Bool
    let enabled: Bool
    private var visible: Bool { enabled && (showTerritory || editing) }

    func body(content: Content) -> some View {
        content
            .onChange(of: visible, initial: true) { _, _ in refresh() }
            .onChange(of: editing) { _, _ in refresh() }
            .onReceive(environment.myMapArchive.privateSnapshots) { _ in refresh() }
            .onReceive(environment.location.location) { _ in if editing { refresh() } }
    }

    private func refresh() {
        guard visible else { return cache.hide() }
        cache.update(library: environment.myMapArchive.postLocationLibrary,
                     origin: editing ? MapStartupLocation.usable(environment.location.location.value) : nil)
    }
}

/// Home and MyMap share the same visit geometry as the native picker.
/// Call on history/GPS changes, never from a camera or gesture callback.
@MainActor
final class MapPostPinCoverageCache: ObservableObject {
    struct Part: Identifiable {
        let id: Int
        let polygon: MKPolygon
    }

    @Published private(set) var polygons: [Part] = []
    private var key: Key?
    private var historyRevision: UUID?
    private var historyGeometry: PostLocationCoverageGeometry?

    private struct Origin: Equatable {
        let latitude: Double
        let longitude: Double
        var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    }

    private struct Key: Equatable {
        let revision: UUID
        let origin: Origin?
        let radius: CLLocationDistance
    }

    func hide() {
        key = nil
        if !polygons.isEmpty { polygons = [] }
    }

    func update(library: MapTalkPostLocationLibrary, origin: CLLocation?) {
        let radius = PostLocationPolicy.radius
        guard radius.isFinite, radius > 0 else {
            hide()
            historyRevision = nil
            historyGeometry = nil
            return
        }
        let originKey = origin.flatMap { location -> Origin? in
            let coordinate = location.coordinate
            guard Self.isValid(coordinate) else { return nil }
            return Origin(latitude: coordinate.latitude, longitude: coordinate.longitude)
        }
        let nextKey = Key(revision: library.coverage.revision, origin: originKey, radius: radius)
        guard key != nextKey else { return }
        if historyRevision != library.coverage.revision || historyGeometry == nil || key?.radius != radius {
            historyGeometry = PostLocationCoverageGeometry(
                centers: library.coverage.areas.map(\.coordinate).filter { Self.isValid($0) }, radius: radius)
            historyRevision = library.coverage.revision
        }
        key = nextKey
        guard let historyGeometry else { return }
        let union = PostLocationCoverageOverlay(history: historyGeometry,
            currentCircle: originKey.map { MKCircle(center: $0.coordinate, radius: radius).boundingMapRect })
        polygons = PostPinCoverageContours.polygons(from: union.path)
            .enumerated().map { Part(id: $0.offset, polygon: $0.element) }
    }

    private static func isValid(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude.isFinite && coordinate.longitude.isFinite && CLLocationCoordinate2DIsValid(coordinate)
    }
}

/// A narrow adapter for the picker's closed, normalized circle-union paths.
/// Map-point coordinates retain the union's date-line copies without wrapping
/// each vertex independently. Curves are flattened once to roughly five metres.
private nonisolated enum PostPinCoverageContours {
    nonisolated struct Ring {
        let points: [CGPoint]
        let bounds: CGRect
        let area: Double
    }

    static func polygons(from path: CGPath) -> [MKPolygon] {
        guard !path.isEmpty else { return [] }
        let builder = Builder()
        path.applyWithBlock { builder.append($0.pointee) }
        builder.finish()
        // Descending area makes every containing parent available before its
        // child. Nested holes are explicit MKPolygon interiors, not mint fills.
        let rings = builder.rings.sorted {
            if $0.area != $1.area { return $0.area > $1.area }
            if $0.bounds.minX != $1.bounds.minX { return $0.bounds.minX < $1.bounds.minX }
            return $0.bounds.minY < $1.bounds.minY
        }
        var parents = [Int?](repeating: nil, count: rings.count)
        var depths = [Int](repeating: 0, count: rings.count)
        for index in rings.indices {
            let probe = rings[index].points[0]
            for candidate in 0..<index where rings[candidate].bounds.contains(probe)
                && contains(probe, in: rings[candidate].points) {
                if parents[index].map({ rings[candidate].area < rings[$0].area }) ?? true {
                    parents[index] = candidate
                }
            }
            if let parent = parents[index] { depths[index] = depths[parent] + 1 }
        }
        return rings.indices.compactMap { index in
            guard depths[index].isMultiple(of: 2) else { return nil }
            let holes = rings.indices.filter { parents[$0] == index && !depths[$0].isMultiple(of: 2) }
                .map { polygon(rings[$0].points, holes: []) }
            return polygon(rings[index].points, holes: holes)
        }
    }

    private static func polygon(_ points: [CGPoint], holes: [MKPolygon]) -> MKPolygon {
        let mapPoints = points.map { MKMapPoint(x: Double($0.x), y: Double($0.y)) }
        return mapPoints.withUnsafeBufferPointer {
            MKPolygon(points: $0.baseAddress!, count: $0.count, interiorPolygons: holes)
        }
    }

    private static func contains(_ point: CGPoint, in ring: [CGPoint]) -> Bool {
        var inside = false
        var previous = ring[ring.count - 1]
        for current in ring {
            if (current.y > point.y) != (previous.y > point.y) {
                let crossingX = (previous.x - current.x) * (point.y - current.y)
                    / (previous.y - current.y) + current.x
                if point.x < crossingX { inside.toggle() }
            }
            previous = current
        }
        return inside
    }

    nonisolated final class Builder {
        var rings: [Ring] = []
        private var points: [CGPoint] = []
        private var current = CGPoint.zero

        func append(_ element: CGPathElement) {
            switch element.type {
            case .moveToPoint:
                finish()
                current = element.points[0]
                points = [current]
            case .addLineToPoint:
                current = element.points[0]
                points.append(current)
            case .addQuadCurveToPoint:
                let end = element.points[1]
                let control = element.points[0]
                // Quadratic-to-cubic conversion lets both share the same bounded flattener.
                let first = CGPoint(x: current.x + (control.x - current.x) * 2 / 3,
                                    y: current.y + (control.y - current.y) * 2 / 3)
                let second = CGPoint(x: end.x + (control.x - end.x) * 2 / 3,
                                     y: end.y + (control.y - end.y) * 2 / 3)
                flatten(current, first, second, end, tolerance: tolerance(from: current, to: end), depth: 0)
                current = end
            case .addCurveToPoint:
                let end = element.points[2]
                flatten(current, element.points[0], element.points[1], end,
                        tolerance: tolerance(from: current, to: end), depth: 0)
                current = end
            case .closeSubpath:
                finish()
            @unknown default:
                break
            }
        }

        func finish() {
            defer { points = [] }
            guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
            if points.count > 1, points.first == points.last { points.removeLast() }
            guard points.count >= 3 else { return }
            let first = points[0]
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            var twiceArea = 0.0
            for index in points.indices {
                let point = points[index]
                let next = points[(index + 1) % points.count]
                // Subtract a local origin to avoid cancellation at world-scale coordinates.
                twiceArea += Double((point.x - first.x) * (next.y - first.y)
                    - (next.x - first.x) * (point.y - first.y))
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
            let area = abs(twiceArea) / 2
            guard area.isFinite, area > 0.000_001 else { return }
            rings.append(Ring(points: points,
                bounds: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), area: area))
        }

        private func tolerance(from start: CGPoint, to end: CGPoint) -> CGFloat {
            let latitude = MKMapPoint(x: Double((start.x + end.x) / 2),
                                      y: Double((start.y + end.y) / 2)).coordinate.latitude
            let metresPerPoint = MKMetersPerMapPointAtLatitude(latitude)
            guard metresPerPoint.isFinite, metresPerPoint > 0 else { return 1 }
            return CGFloat(max(0.001, 5 / metresPerPoint))
        }

        private func flatten(_ start: CGPoint, _ first: CGPoint, _ second: CGPoint, _ end: CGPoint,
                             tolerance: CGFloat, depth: Int) {
            if depth >= 12 || max(distance(first, from: start, to: end), distance(second, from: start, to: end)) <= tolerance {
                points.append(end)
                return
            }
            let a = midpoint(start, first), b = midpoint(first, second), c = midpoint(second, end)
            let d = midpoint(a, b), e = midpoint(b, c), split = midpoint(d, e)
            flatten(start, a, d, split, tolerance: tolerance, depth: depth + 1)
            flatten(split, e, c, end, tolerance: tolerance, depth: depth + 1)
        }

        private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }

        private func distance(_ point: CGPoint, from start: CGPoint, to end: CGPoint) -> CGFloat {
            let dx = end.x - start.x, dy = end.y - start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return hypot(point.x - start.x, point.y - start.y) }
            return abs(dx * (start.y - point.y) - (start.x - point.x) * dy) / length
        }
    }
}
