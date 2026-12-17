import CoreLocation
import SwiftUI

/// Reuse the map's actual POI artwork. The visual projection contains no
/// author's archive, member media or geographic coordinates.
struct MapPostInlineMarkerStack: View {
    let markers: [(id: UUID, category: POICategory)]
    let dark: Bool

    var body: some View {
        if let first = markers.first {
            let places = markers.map(Self.placeMarker)
            let cover = JourneyPost(
                id: first.id, userId: first.id, title: "", content: "",
                coordinate: kCLLocationCoordinate2DInvalid, createdAt: .distantPast,
                orderedMemberReferences: places.map { .poi($0.id) },
                reels: [], pois: places, likes: [], comments: []
            )
            JourneyAttachmentCapsule(
                journey: cover, userProvider: { _ in nil }, isCompact: true,
                isCollapsed: true, maxVisibleCount: 4, appearance: dark ? .postDark : .neutral
            )
            // Include the production capsule's leading bleed and hairline in
            // the attachment bitmap, without a full-width or 44 pt touch frame.
            .padding(.leading, 8)
            .padding(1)
            .fixedSize()
            .environment(\.colorScheme, dark ? .dark : .light)
        }
    }

    private static func placeMarker(_ marker: (id: UUID, category: POICategory)) -> RatedPOI {
        let place = POI(id: marker.id, name: "", coordinate: kCLLocationCoordinate2DInvalid,
                        category: marker.category)
        return RatedPOI(poi: place, media: [], checkIns: [], comments: [],
                        endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
                        tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
    }
}

@MainActor
enum MapPostInlineBadgeImage {
    static func make(markers: [(id: UUID, category: POICategory)], dark: Bool, scale: CGFloat) -> UIImage? {
        guard !markers.isEmpty else { return nil }
        let renderer = ImageRenderer(content: MapPostInlineMarkerStack(markers: markers, dark: dark))
        renderer.scale = max(1, scale)
        return renderer.uiImage
    }
}
