import MapKit
import SwiftUI

/// One gesture pipeline for the home notebook and the owner's map. Callers
/// supply their own store, editing permissions, and map coordinate space.
@MainActor
struct MapPostOrganizer {
    typealias Target = MapEditablePostPinDrag.Target
    let drag: MapEditablePostPinDrag
    let store: MapEditablePostPreviewStore
    let ownerID: UUID
    var usesPlaceNames = false

    static func targets(_ snapshot: MapEditablePostMapSnapshot, using mapProxy: MapProxy) -> [Target] {
        snapshot.places.compactMap { place -> MapEditablePostPinDrag.Target? in
            guard let tip = mapProxy.convert(place.cover.coordinate, to: .global) else { return nil }
            return .init(id: place.id.uuidString, locationID: place.id, tip: tip)
        }
    }

    private static let notebookPictureToTip = PostPlaceMapMarker.markerSize.height - PostPlaceMapMarker.photoRect.midY

    /// Existing pins own holds before empty-map creation. No second long-press
    /// recognizer competes with annotations, the blue dot, or normal map pans.
    static func hit(at point: CGPoint, in targets: [Target], openedCollection: UUID?) -> Target? {
        let centerOffset = notebookPictureToTip
        return targets.filter { MapEditablePostPinDrag.canPickUp($0, at: point, openedCollection: openedCollection) }
            .min { lhs, rhs in
                MapEditablePostPinDrag.distance(point, CGPoint(x: lhs.tip.x, y: lhs.tip.y - centerOffset))
                    < MapEditablePostPinDrag.distance(point, CGPoint(x: rhs.tip.x, y: rhs.tip.y - centerOffset))
            }
    }

    func liftPin(_ record: MapEditablePostRecord, place: MapEditablePostMapSnapshot.Place?,
                 at point: CGPoint, hit: Target, targets: [Target], tipBounds: CGRect,
                 window: UIWindow?, windowOffset: CGSize, using mapProxy: MapProxy,
                 allows: @escaping (CLLocationCoordinate2D) -> Bool) {
        let count = place?.count ?? 1
        drag.begin(record: record, postCount: count,
            finger: point, tip: hit.tip, targets: targets.filter { $0.id != hit.id }, bounds: tipBounds,
            usesWindowMapLift: window != nil) { tip in
                guard let coordinate = mapProxy.convert(tip, from: .global) else { return false }
                return allows(coordinate)
            }
        if drag.usesWindowMapLift, let window {
            let front = count > 1 ? place?.folderFront() : nil
            drag.liftPreview.show(record: front ?? record.mapPinArtwork(usingPlaceName: usesPlaceNames),
                ownerID: ownerID,
                at: hit.tip, in: window, windowOffset: windowOffset, postCount: count)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func liftFromFolder(_ record: MapEditablePostRecord, remainder: MapEditablePostRecord?,
                        at point: CGPoint, in window: UIWindow, sourceFrame: CGRect,
                        targets projectedTargets: [Target],
                        bounds: CGRect, canvasFrame: CGRect, using mapProxy: MapProxy,
                        allows: @escaping (CLLocationCoordinate2D) -> Bool) {
        // The tile doesn't recenter under the initial press. Keep the user's
        // actual grab point, even when the finger lands on a corner or caption.
        let size = PostPlaceMapMarker.markerSize
        let tip = !sourceFrame.isEmpty
            ? CGPoint(x: sourceFrame.midX, y: sourceFrame.minY + MapNotebookTile.coverSide / 2 + Self.notebookPictureToTip)
            : CGPoint(x: point.x, y: point.y + size.height / 2)
        var targets = projectedTargets
        // Older grouped records may have slightly different coordinates. The
        // cancellation target must be where the remaining cover is actually drawn.
        if let remainder, let point = mapProxy.convert(remainder.coordinate, to: .global),
           let index = targets.firstIndex(where: { $0.locationID == record.locationID }) {
            let source = targets[index]
            targets[index] = .init(id: source.id, locationID: source.locationID, tip: point)
        }
        drag.begin(record: record, postCount: 1, finger: point, tip: tip,
            targets: targets, bounds: bounds,
            isCardLift: true, remainingCover: remainder?.mapPinArtwork(usingPlaceName: usesPlaceNames), isFolderLift: true,
            travelBounds: window.bounds.insetBy(dx: 42, dy: 42),
            folderDropSurface: CGRect(x: canvasFrame.minX, y: bounds.minY, width: canvasFrame.width, height: bounds.height)) { point in
                guard let coordinate = mapProxy.convert(point, from: .global) else { return false }
                return allows(coordinate)
            }
        drag.liftPreview.show(record: record.mapPinArtwork(usingPlaceName: usesPlaceNames),
                             ownerID: ownerID, at: tip, in: window)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Keep a group intact on pin drag; only a lifted grid tile leaves it.
    func commit(_ source: MapEditablePostRecord, to coordinate: CLLocationCoordinate2D,
                joining destinationID: UUID?, using mapProxy: MapProxy) -> MapEditablePostPinDrag.Release {
        let dropPoint = drag.dropTip
        var release = MapEditablePostPinDrag.Release.cancelled
        if drag.isCardLift {
            store.movePost(source.id, to: coordinate, joining: destinationID)
        } else {
            store.movePlace(source.locationID, to: coordinate, joining: destinationID)
        }
        let moved = store.records.first { $0.id == source.id }
        let committed = moved.map { $0.locationID != source.locationID || $0.latitude != source.latitude
            || $0.longitude != source.longitude } ?? false
        if committed {
            release = .placed
            if let destinationID, moved?.locationID == destinationID,
               destinationID != source.locationID,
               let group = store.mapObservation.snapshot.places.first(where: { $0.id == destinationID }),
               group.count > 1 {
                let tip = mapProxy.convert(group.cover.coordinate, to: .global) ?? dropPoint
                release = .merged(into: PostPlaceMapMarker.photoRect(at: tip))
            }
        }
        return release
    }
}
