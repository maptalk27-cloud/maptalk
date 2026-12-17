import Combine
import MapKit
import SwiftUI
import UIKit

// MARK: - Utilities

@MainActor
final class TimelineCityResolver: ObservableObject {
    @Published private var labels: [String: String] = [:]

    func label(for coordinate: CLLocationCoordinate2D, preferred: String? = nil) -> String {
        let key = Self.cacheKey(for: coordinate)
        if let cached = labels[key] {
            return cached
        }
        if let preferred, preferred.isEmpty == false {
            return preferred
        }
        return Self.fallbackLabel(for: coordinate)
    }

    private static func cacheKey(for coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.3f,%.3f", coordinate.latitude, coordinate.longitude)
    }

    private static func fallbackLabel(for coordinate: CLLocationCoordinate2D) -> String {
        let candidates: [(String, CLLocationCoordinate2D)] = [
            ("Xi'an, Shaanxi, China", .init(latitude: 34.341, longitude: 108.939)),
            ("Hangzhou, Zhejiang, China", .init(latitude: 30.274, longitude: 120.155)),
            ("Suzhou, Jiangsu, China", .init(latitude: 31.298, longitude: 120.583)),
            ("Seattle, Washington, USA", .init(latitude: 47.6062, longitude: -122.3321))
        ]

        let current = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var best: (String, CLLocationDistance)?
        for candidate in candidates {
            let dist = current.distance(from: CLLocation(latitude: candidate.1.latitude, longitude: candidate.1.longitude))
            if best == nil || dist < best!.1 {
                best = (candidate.0, dist)
            }
        }

        // This is only a synchronous fallback for records that have no
        // authored/repository city label. Keep it at metro scale: a broad
        // regional guess (for example Portland → Seattle) is worse than an
        // honest coordinate until reverse-geocoded metadata is available.
        if let best, best.1 < 80_000 {
            return best.0
        }
        return String(format: "Lat %.3f, Lon %.3f", coordinate.latitude, coordinate.longitude)
    }
}

struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midX = rect.midX
        let midY = rect.midY
        path.move(to: CGPoint(x: midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: midY))
        path.addLine(to: CGPoint(x: midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: midY))
        path.closeSubpath()
        return path
    }
}

func poiPreview(for rated: RatedPOI, size: CGFloat) -> some View {
    let shape = DiamondShape()
    let fillColor = (rated.poi.category.markerGradientColors.first ?? rated.poi.category.accentColor).opacity(0.9)

    return ZStack {
        fillColor
        UserMapMarker(category: rated.poi.category)
            .frame(width: size, height: size * 1.1)
    }
    .frame(width: size, height: size)
    .clipShape(shape)
    .overlay {
        shape.stroke(Color.white.opacity(0.85), lineWidth: 1)
    }
}

struct UserMapMarker: View {
    let category: POICategory

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(markerGradient)
                .frame(width: 20, height: 20)
                .rotationEffect(.degrees(45))
                .shadow(color: markerGlow.opacity(0.45), radius: 6, y: 2)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.white.opacity(0.4), lineWidth: 0.8)
                .frame(width: 20, height: 20)
                .rotationEffect(.degrees(45))
            Image(systemName: category.symbolName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    private var markerGradient: LinearGradient {
        LinearGradient(
            colors: category.markerGradientColors,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var markerGlow: Color {
        category.markerGradientColors.last ?? category.accentColor
    }
}

struct POIMapThumbnail: View {
    let category: POICategory
    var size: CGFloat = 34
    var isUnseen: Bool = false

    var body: some View {
        ZStack {
            StoryStatusDiamondRing(
                size: size,
                isUnseen: isUnseen,
                cornerRadius: cornerRadius,
                unreadLineWidth: size <= 28 ? 1.7 : 2.1,
                seenLineWidth: 1,
                unreadShadowRadius: isUnseen ? 4 : 0
            )

            RoundedDiamond(cornerRadius: max(cornerRadius - 1, 3))
                .fill(markerGradient)
                .frame(width: innerSize, height: innerSize)
                .shadow(color: markerGlow.opacity(0.32), radius: 4, y: 2)

            RoundedDiamond(cornerRadius: max(cornerRadius - 1, 3))
                .stroke(Color.white.opacity(0.26), lineWidth: 0.9)
                .frame(width: innerSize, height: innerSize)

            Image(systemName: category.symbolName)
                .font(.system(size: max(innerSize * 0.38, 9), weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: size, height: size)
    }

    private var innerSize: CGFloat {
        max(size - 8, 16)
    }

    private var cornerRadius: CGFloat {
        max(size * 0.18, 4)
    }

    private var markerGradient: LinearGradient {
        LinearGradient(
            colors: category.markerGradientColors,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var markerGlow: Color {
        category.markerGradientColors.last ?? Theme.neonPrimary
    }
}

struct RealMapThumbnail: View {
    let real: RealPost
    let user: User?
    var size: CGFloat = 40
    var isSelected: Bool = false
    var isUnseen: Bool = false
    var fitsStatusInsideFrame: Bool = false

    private var mediaURL: URL? {
        for attachment in real.attachments {
            switch attachment.kind {
            case let .photo(url):
                return url
            case let .video(_, poster):
                if let poster { return poster }
            case .emoji:
                continue
            }
        }
        return nil
    }

    private var emoji: String? {
        real.attachments.compactMap { attachment in
            if case let .emoji(emoji) = attachment.kind {
                return emoji
            }
            return nil
        }.first
    }

    var body: some View {
        ZStack {
            StoryStatusCircleRing(
                diameter: ringSize,
                isUnseen: isUnseen,
                unreadLineWidth: 2.2,
                seenLineWidth: 1.25,
                unreadShadowRadius: 4
            )

            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.45))
                    .overlay {
                        Circle().stroke(Color.white.opacity(0.2), lineWidth: 1)
                    }

                if let url = mediaURL {
                    MapImage(url: url, thumbnailSize: CGSize(width: contentSize, height: contentSize)) { phase in
                        switch phase {
                        case let .success(image):
                            image.resizable().scaledToFill()
                        case .empty:
                            avatarImage
                                .overlay {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                        case .failure:
                            avatarImage
                        @unknown default:
                            avatarImage
                        }
                    }
                    .clipShape(Circle())
                } else if let emoji {
                    emojiFallback(emoji)
                } else {
                    avatarImage
                }
            }
            .frame(width: contentSize, height: contentSize)
        }
        .frame(width: frameSize, height: frameSize)
        .shadow(color: shadowColor, radius: isUnseen ? 8 : 5, y: 3)
    }

    @ViewBuilder
    private var avatarImage: some View {
        if let avatar = user?.avatarURL {
            MapImage(url: avatar, thumbnailSize: CGSize(width: contentSize, height: contentSize)) { phase in
                switch phase {
                case let .success(image):
                    image.resizable().scaledToFill()
                case .empty:
                    avatarFallback
                        .overlay {
                            ProgressView()
                                .controlSize(.mini)
                        }
                case .failure:
                    avatarFallback
                @unknown default:
                    avatarFallback
                }
            }
            .clipShape(Circle())
        } else {
            avatarFallback
        }
    }

    private var avatarFallback: some View {
        Text(initials)
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.gray.opacity(0.4))
            .clipShape(Circle())
    }

    private func emojiFallback(_ emoji: String) -> some View {
        Text(emoji)
            .font(.system(size: markerSize * 0.42))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.neonPrimary.opacity(0.16))
            .clipShape(Circle())
    }

    private var initials: String {
        guard let handle = user?.handle else { return "PO" }
        return String(handle.prefix(2)).uppercased()
    }

    private var markerSize: CGFloat {
        isSelected ? size + 6 : size
    }

    private var ringSize: CGFloat {
        fitsStatusInsideFrame ? markerSize : markerSize + 8
    }

    private var contentSize: CGFloat {
        fitsStatusInsideFrame ? max(markerSize - 8, 16) : markerSize
    }

    private var frameSize: CGFloat {
        fitsStatusInsideFrame ? markerSize : ringSize + 8
    }

    private var shadowColor: Color {
        if isUnseen {
            return Theme.unreadRingColor.opacity(0.32)
        }
        return Color.black.opacity(0.35)
    }
}

struct RoundedCorners: Shape {
    let corners: UIRectCorner
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let path = UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(path.cgPath)
    }
}

enum UserMapAnnotationZoomHelper {
    static let detailRevealMeters: CLLocationDistance = 500_0000
    static let oldReelRevealMeters: CLLocationDistance = 80_000

    static func isClose(distance: CLLocationDistance?) -> Bool {
        guard let distance else { return false }
        return distance <= detailRevealMeters
    }

    static func isClose(region: MKCoordinateRegion) -> Bool {
        maxSpanMeters(for: region) <= detailRevealMeters
    }

    static func isClose(
        distance: CLLocationDistance?,
        region: MKCoordinateRegion,
        threshold: CLLocationDistance
    ) -> Bool {
        let span = maxSpanMeters(for: region)
        let reference = distance ?? span
        return reference <= threshold
    }

    static func spanMeters(for region: MKCoordinateRegion) -> CLLocationDistance {
        maxSpanMeters(for: region)
    }

    static func nextDetailState(
        current: Bool,
        distance: CLLocationDistance?,
        region: MKCoordinateRegion
    ) -> Bool {
        let span = maxSpanMeters(for: region)
        let reference = distance ?? span
        return reference <= detailRevealMeters
    }

    private static func maxSpanMeters(for region: MKCoordinateRegion) -> CLLocationDistance {
        let center = region.center
        let halfLat = region.span.latitudeDelta / 2
        let halfLon = region.span.longitudeDelta / 2

        let west = CLLocation(latitude: center.latitude, longitude: center.longitude - halfLon)
        let east = CLLocation(latitude: center.latitude, longitude: center.longitude + halfLon)
        let horizontal = west.distance(from: east)

        let north = CLLocation(latitude: center.latitude + halfLat, longitude: center.longitude)
        let south = CLLocation(latitude: center.latitude - halfLat, longitude: center.longitude)
        let vertical = north.distance(from: south)

        return max(horizontal, vertical)
    }
}

extension View {
    @ViewBuilder
    func applyBackgroundInteractionIfAvailable() -> some View {
        if #available(iOS 17.0, *) {
            presentationBackgroundInteraction(.enabled)
        } else {
            self
        }
    }
}
