import Combine
import MapKit
import SwiftUI

/// Owned without observation by the map screen. Only the small pointer subscribes,
/// so native camera ticks do not invalidate the map's annotations or story feed.
@MainActor
final class MapFriendPointerCamera: ObservableObject {
    @Published private(set) var camera: MapCamera?
    /// Captured in MapReader's native callback scope; MapProxy conversion from
    /// a detached child body can be unavailable even while the map is rendered.
    private(set) var projectedPoint: CGPoint?
    private(set) var region: MKCoordinateRegion?
    private var lastPublication = Date.distantPast
    private var lastObservedCamera: MapCamera?
    private var lastMotionUptime: TimeInterval

    init(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastMotionUptime = uptime
    }

    func timeUntilStill(for interval: TimeInterval,
                        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        max(0, interval - max(0, uptime - lastMotionUptime))
    }

    func hasBeenStill(for interval: TimeInterval,
                      at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        timeUntilStill(for: interval, at: uptime) == 0
    }

    /// `force` is for the settled camera callback; no delayed work or timer is kept.
    func observe(_ camera: MapCamera, projectedPoint: CGPoint? = nil,
                 region: MKCoordinateRegion? = nil, now: Date = .now,
                 uptime: TimeInterval = ProcessInfo.processInfo.systemUptime, force: Bool = false) {
        observe(camera, region: region, now: now, uptime: uptime, force: force) { projectedPoint }
    }

    /// Keep projection in the MapReader callback scope, but evaluate it only
    /// when this snapshot passes the existing publication throttle. A hidden
    /// pointer still tracks motion and camera snapshots without projecting.
    func observe(_ camera: MapCamera, region: MKCoordinateRegion? = nil, now: Date = .now,
                 uptime: TimeInterval = ProcessInfo.processInfo.systemUptime, force: Bool = false,
                 projectsPointer: Bool = true, projection: () -> CGPoint?) {
        // Projection-only refreshes and duplicate native callbacks are not map
        // motion. Track every observed pose, including ones throttled below.
        if lastObservedCamera != camera {
            lastMotionUptime = uptime
            lastObservedCamera = camera
        }
        let elapsed = now.timeIntervalSince(lastPublication)
        guard force || self.camera == nil || elapsed >= 0.05 || elapsed < 0 else { return }
        lastPublication = now
        self.projectedPoint = projectsPointer ? projection() : nil
        self.region = region
        self.camera = camera
    }
}

/// The canvas and exclusions belong to the overlay's GeometryReader. Its global
/// frame explicitly bridges MapProxy projection into overlay coordinates, avoiding
/// the different `.local` origins of the MapReader and this child view.
struct MapFriendRecommendationPointer: View {
    let user: User
    let targetCoordinate: CLLocationCoordinate2D
    @ObservedObject var cameraStore: MapFriendPointerCamera
    let canvasSize: CGSize
    let canvasFrame: CGRect
    let topExclusion: CGFloat
    let bottomExclusion: CGFloat
    let onTap: () -> Void

    var body: some View {
        let globalPoint = cameraStore.projectedPoint
        let projectedPoint = globalPoint.map {
            CGPoint(x: $0.x - canvasFrame.minX, y: $0.y - canvasFrame.minY)
        }
        ZStack {
            if !isVisibleWithoutProjection, let placement = MapFriendPointerGeometry.placement(
                projectedPoint: projectedPoint,
                targetCoordinate: targetCoordinate,
                camera: cameraStore.camera,
                canvasSize: canvasSize,
                topExclusion: topExclusion,
                bottomExclusion: bottomExclusion
            ) {
                Button(action: onTap) {
                    avatar
                        .overlay {
                            MapFriendPointerTip()
                                .fill(Color(red: 0.08, green: 0.27, blue: 0.23))
                                .overlay {
                                    MapFriendPointerTip()
                                        .stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                                }
                                .frame(width: 11, height: 13)
                                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                                .rotationEffect(.radians(placement.angle))
                                .offset(x: cos(placement.angle) * 27,
                                        y: sin(placement.angle) * 27)
                                .allowsHitTesting(false)
                        }
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(user.handle)'s post")
                .accessibilityHint("Moves the map to this post")
                .accessibilityIdentifier("maptalk.friend-pointer")
                .position(placement.point)
            }
        }
        // Empty layout space has no fill or full-canvas contentShape: only the
        // 48-point avatar button intercepts map gestures.
        .frame(width: canvasSize.width, height: canvasSize.height)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    // A native camera transition may temporarily withhold projection. Never
    // put a second bearing-only avatar over a destination already on the map.
    private var isVisibleWithoutProjection: Bool {
        guard cameraStore.projectedPoint == nil, let region = cameraStore.region else { return false }
        return abs(targetCoordinate.latitude - region.center.latitude) <= region.span.latitudeDelta / 2
            && abs((targetCoordinate.longitude - region.center.longitude).remainder(dividingBy: 360))
                <= region.span.longitudeDelta / 2
    }

    private var avatar: some View {
        MapImage(url: user.avatarURL, thumbnailSize: CGSize(width: 42, height: 42)) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFill()
            } else {
                Text(String(user.handle.prefix(2)).uppercased())
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.16, green: 0.24, blue: 0.23))
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.white.opacity(0.96), lineWidth: 2) }
        .shadow(color: .black.opacity(0.24), radius: 6, y: 2)
        .accessibilityHidden(true)
    }
}

/// A filled, outlined tip stays legible over both pale roads and dark satellite
/// imagery; the previous mint chevron disappeared into the map's green areas.
private struct MapFriendPointerTip: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.closeSubpath()
        }
    }
}

/// Kept separate from rendering for deterministic edge/heading regression tests.
enum MapFriendPointerGeometry {
    struct Placement {
        let point: CGPoint
        /// Clockwise from screen-right; also the outward chevron's rotation.
        let angle: Double
    }

    static func placement(
        projectedPoint: CGPoint?,
        targetCoordinate: CLLocationCoordinate2D,
        camera: MapCamera?,
        canvasSize: CGSize,
        topExclusion: CGFloat,
        bottomExclusion: CGFloat
    ) -> Placement? {
        guard CLLocationCoordinate2DIsValid(targetCoordinate),
              canvasSize.width.isFinite, canvasSize.height.isFinite,
              topExclusion.isFinite, bottomExclusion.isFinite,
              canvasSize.width > 0, canvasSize.height > 0 else { return nil }

        let top = min(canvasSize.height, max(0, topExclusion))
        let bottom = min(canvasSize.height, max(0, bottomExclusion))
        let usableHeight = canvasSize.height - top - bottom
        // Validate the raw height first: CGRect.height standardizes a negative
        // size, which would otherwise invent map space behind overlapping chrome.
        guard canvasSize.width > 68, usableHeight > 68 else { return nil }
        let usable = CGRect(x: 0, y: top, width: canvasSize.width,
                            height: usableHeight)
        // 34 points accommodates the avatar, touch circle and small arrow.
        let edge = usable.insetBy(dx: 34, dy: 34)
        let origin = CGPoint(x: edge.midX, y: edge.midY)

        let direction: CGVector
        if let point = projectedPoint, point.x.isFinite, point.y.isFinite {
            // The original map marker is already visible, including the space
            // between the safe pointer inset and the actual usable map edge.
            if usable.contains(point) { return nil }
            if let projectedDirection = normalized(x: point.x - origin.x,
                                                   y: point.y - origin.y) {
                direction = projectedDirection
            } else if let fallback = bearingDirection(to: targetCoordinate, camera: camera) {
                direction = fallback
            } else {
                return nil
            }
        } else if let fallback = bearingDirection(to: targetCoordinate, camera: camera) {
            // MapKit can decline to project far-away/behind-globe coordinates.
            direction = fallback
        } else {
            return nil
        }

        let xScale = abs(direction.dx) > 0.000_001
            ? edge.width / 2 / abs(direction.dx) : CGFloat.infinity
        let yScale = abs(direction.dy) > 0.000_001
            ? edge.height / 2 / abs(direction.dy) : CGFloat.infinity
        let scale = min(xScale, yScale)
        guard scale.isFinite else { return nil }
        let point = CGPoint(x: origin.x + direction.dx * scale,
                            y: origin.y + direction.dy * scale)
        return Placement(point: point,
                         angle: atan2(Double(direction.dy), Double(direction.dx)))
    }

    private static func normalized(x: CGFloat, y: CGFloat) -> CGVector? {
        guard x.isFinite, y.isFinite else { return nil }
        let magnitude = hypot(x, y)
        guard magnitude.isFinite, magnitude > 0.000_001 else { return nil }
        return CGVector(dx: x / magnitude, dy: y / magnitude)
    }

    private static func bearingDirection(
        to target: CLLocationCoordinate2D, camera: MapCamera?
    ) -> CGVector? {
        guard let camera, CLLocationCoordinate2DIsValid(camera.centerCoordinate) else { return nil }
        let radians = Double.pi / 180
        let latitude = camera.centerCoordinate.latitude * radians
        let targetLatitude = target.latitude * radians
        // Wrap before taking the bearing so crossing +/-180 follows the short
        // direction rather than flipping to the opposite screen edge.
        let longitudeDelta = (target.longitude - camera.centerCoordinate.longitude)
            .remainder(dividingBy: 360) * radians
        let east = sin(longitudeDelta) * cos(targetLatitude)
        let north = cos(latitude) * sin(targetLatitude)
            - sin(latitude) * cos(targetLatitude) * cos(longitudeDelta)
        guard hypot(east, north) > 0.000_000_001 else { return nil }
        let heading = camera.heading.isFinite ? camera.heading * radians : 0
        let screenBearing = atan2(east, north) - heading
        return normalized(x: CGFloat(sin(screenBearing)), y: CGFloat(-cos(screenBearing)))
    }
}
