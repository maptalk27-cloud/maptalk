import MapKit
import SwiftUI

/// One gesture pipeline for the home notebook and the owner's map. Callers
/// supply their own store, editing permissions, and map coordinate space.
@MainActor
struct MapPostOrganizer {
    typealias Target = MapEditablePostPinDrag.Target
    let drag: MapEditablePostPinDrag
    let ownerID: UUID
    var usesPlaceNames = false

    static func targets(_ snapshot: MapEditablePostMapSnapshot, using mapProxy: MapProxy, hiding hidden: Set<UUID>) -> [Target] {
        snapshot.records.compactMap { post in
            guard !hidden.contains(post.id), let tip = mapProxy.convert(post.coordinate, to: .global) else { return nil }
            return Target(postID: post.id, tip: tip)
        }
    }

    private static let notebookPictureToTip = PostPlaceMapMarker.markerSize.height - PostPlaceMapMarker.photoRect.midY

    /// Existing pins own holds before empty-map creation. No second long-press
    /// recognizer competes with annotations, the blue dot, or normal map pans.
    static func hit(at point: CGPoint, in targets: [Target]) -> Target? {
        let centerOffset = notebookPictureToTip
        return targets.filter { MapEditablePostPinDrag.canPickUp($0, at: point) }
            .min { lhs, rhs in
                MapEditablePostPinDrag.distance(point, CGPoint(x: lhs.tip.x, y: lhs.tip.y - centerOffset))
                    < MapEditablePostPinDrag.distance(point, CGPoint(x: rhs.tip.x, y: rhs.tip.y - centerOffset))
            }
    }

    func liftPin(_ record: MapEditablePostRecord,
                 at point: CGPoint, hit: Target, tipBounds: CGRect,
                 window: UIWindow?, windowOffset: CGSize, using mapProxy: MapProxy,
                 allows: @escaping (CLLocationCoordinate2D) -> Bool) {
        drag.begin(record: record,
            finger: point, tip: hit.tip, bounds: tipBounds,
            usesWindowMapLift: window != nil) { tip in
                guard let coordinate = mapProxy.convert(tip, from: .global) else { return false }
                return allows(coordinate)
            }
        if drag.usesWindowMapLift, let window {
            drag.liftPreview.show(record: record.mapPinArtwork(usingPlaceName: usesPlaceNames),
                ownerID: ownerID,
                at: hit.tip, in: window, windowOffset: windowOffset)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
