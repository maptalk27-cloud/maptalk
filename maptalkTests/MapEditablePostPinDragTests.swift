#if DEBUG && targetEnvironment(simulator)
import CoreLocation
import Foundation
import CoreGraphics
import Testing
@testable import maptalk

@MainActor
struct MapEditablePostPinDragTests {
    private let bounds = CGRect(x: 20, y: 80, width: 260, height: 220)

    @Test
    func notebookAcknowledgesPickupBeforeCommittingAndKeepsTapTolerance() {
        var travel = MapNotebookPickupTravel()
        let origin = CGPoint(x: 72, y: 114)
        let jitter = travel.track(from: origin, to: CGPoint(x: 73, y: 115))
        #expect(!jitter)
        #expect(!travel.lifted && !travel.dragged)
        let firstMotion = travel.track(from: origin, to: CGPoint(x: 75, y: 114))
        #expect(firstMotion)
        #expect(travel.lifted && !travel.dragged, "The first 3pt move the picture without committing")
        let backAfterJitter = travel.track(from: origin, to: origin)
        #expect(!backAfterJitter && !travel.dragged)
        let far = travel.track(from: origin, to: CGPoint(x: 80, y: 114))
        #expect(!far && travel.dragged)
        let backAfterDrag = travel.track(from: origin, to: origin)
        #expect(!backAfterDrag && travel.dragged, "A completed drag cannot turn into a tap")
    }

    @Test
    func enteringOrganizeModeDoesNotPickUpAPin() {
        let drag = MapEditablePostPinDrag()
        drag.startEditing()
        #expect(drag.isEditingMap && !drag.isActive)
        drag.begin(record: record(), finger: .init(x: 100, y: 165),
            tip: .init(x: 100, y: 200), bounds: bounds,
            allowsTip: { _ in true })
        #expect(drag.isActive && drag.isEditingMap)
    }

    @Test
    func liftingAnOpenPostDoesNotChangeWhetherTheMapIsOrganizing() {
        for wasOrganizing in [false, true] {
            let drag = MapEditablePostPinDrag()
            if wasOrganizing { drag.startEditing() }
            for end in [MapEditablePostPinDrag.Release.cancelled, .placed] {
                drag.begin(record: record(), finger: .init(x: 80, y: 180),
                    tip: .init(x: 80, y: 200), bounds: bounds,
                    isCardLift: true, allowsTip: { _ in true })
                #expect(drag.isActive && drag.isEditingMap == wasOrganizing)
                drag.finish(end)
                #expect(!drag.isActive && drag.isEditingMap == wasOrganizing)
            }
        }
    }

    @Test
    func onlyVisibleNotebookMarkersCanBePickedUpAndTheWholeTileIsTouchable() {
        let pin = target(at: .init(x: 100, y: 200))
        let size = PostPlaceMapMarker.markerSize
        let topCorner = CGPoint(x: pin.tip.x - size.width / 2 + 1, y: pin.tip.y - size.height + 1)
        #expect(MapEditablePostPinDrag.canPickUp(pin, at: topCorner))
        let outside = CGPoint(x: topCorner.x, y: topCorner.y - 2)
        #expect(!MapEditablePostPinDrag.canPickUp(pin, at: outside))
    }

    @Test
    func fingerOutsideScreenKeepsTipBoundedAndPreservesGrabOffset() {
        let drag = MapEditablePostPinDrag()
        drag.begin(record: record(),
            finger: .init(x: 100, y: 60), tip: .init(x: 100, y: 100),
            bounds: bounds, allowsTip: { _ in true })
        drag.update(finger: .init(x: 120, y: 80))
        #expect(drag.tip == CGPoint(x: 120, y: 120))
        drag.update(finger: .init(x: -500, y: 500))
        #expect(drag.tip == CGPoint(x: bounds.minX, y: bounds.maxY))
        #expect(drag.hasMoved)
        drag.update(finger: .init(x: 900, y: -500))
        #expect(drag.tip == CGPoint(x: bounds.maxX, y: bounds.minY))
    }

    @Test
    func rejectedGeographicMoveClampsToLastValidSideWithBoundedChecks() {
        let drag = MapEditablePostPinDrag()
        var eligibilityChecks = 0
        drag.begin(record: record(),
            finger: .init(x: 100, y: 200), tip: .init(x: 100, y: 200),
            bounds: bounds) { tip in
                eligibilityChecks += 1
                return tip.x <= 150
            }
        drag.update(finger: .init(x: 220, y: 200))
        #expect(drag.tip.x <= 150 && drag.tip.x >= 149.8)
        #expect(drag.tip.y == 200)
        #expect(drag.hasMoved)
        #expect(eligibilityChecks <= 12)
    }

    @Test
    func outsideCoverageSourceStaysPutUntilAnAllowedPointIsReached() {
        let drag = MapEditablePostPinDrag()
        let original = CGPoint(x: 40, y: 200)
        drag.begin(record: record(), finger: original, tip: original,
            bounds: bounds, allowsTip: { $0.x >= 140 })
        drag.update(finger: .init(x: 90, y: 200))
        #expect(drag.tip == original)
        #expect(!drag.hasMoved)
        drag.update(finger: .init(x: 160, y: 200))
        #expect(drag.tip == CGPoint(x: 160, y: 200))
        #expect(drag.hasMoved)
        drag.update(finger: .init(x: 60, y: 200))
        #expect(drag.tip.x >= 140 && drag.tip.x <= 140.2)
    }

    @Test
    func holdOrReturningToStartDoesNotSetTheCommitFlagOrMutateHeldPost() {
        let drag = MapEditablePostPinDrag()
        let held = record()
        let start = CGPoint(x: 100, y: 200)
        drag.begin(record: held, finger: start, tip: start,
            bounds: bounds, allowsTip: { _ in true })
        #expect(drag.isActive && !drag.hasMoved)
        drag.update(finger: start)
        #expect(!drag.hasMoved)
        drag.update(finger: .init(x: 106, y: 200))
        #expect(!drag.hasMoved)
        drag.update(finger: .init(x: 170, y: 200))
        #expect(drag.hasMoved)
        drag.update(finger: start)
        #expect(!drag.hasMoved)
        #expect(drag.record?.id == held.id && drag.record?.locationID == held.locationID)
        #expect(drag.record?.latitude == held.latitude && drag.record?.longitude == held.longitude)
        #expect(drag.record?.createdAt == held.createdAt && drag.record?.placeName == held.placeName)
    }

    @Test
    func cancelClearsDragAndIgnoresSubsequentFingerUpdates() {
        let drag = MapEditablePostPinDrag()
        let destination = target(at: .init(x: 250, y: 200))
        var eligibilityChecks = 0
        drag.begin(record: record(),
            finger: .init(x: 100, y: 200), tip: .init(x: 100, y: 200),
            bounds: bounds) { _ in
                eligibilityChecks += 1
                return true
            }
        drag.update(finger: destination.tip)
        #expect(drag.tip == destination.tip && drag.hasMoved)
        drag.cancel()
        let tipAfterCancel = drag.tip
        let checksAfterCancel = eligibilityChecks
        #expect(!drag.isActive && !drag.hasMoved)
        #expect(drag.record == nil)
        drag.update(finger: .init(x: 900, y: 900))
        #expect(drag.tip == tipAfterCancel)
        #expect(eligibilityChecks == checksAfterCancel)
    }

    @Test
    func liftedCardFollowsFingerButOnlyDropsInsideAllowedMap() {
        let drag = MapEditablePostPinDrag()
        drag.begin(record: record(), finger: .init(x: 100, y: 360),
                   tip: .init(x: 100, y: 390), bounds: bounds, isCardLift: true,
                   travelBounds: .init(x: 0, y: 0, width: 320, height: 600),
                   allowsTip: { $0.x <= 150 })
        drag.update(finger: .init(x: 110, y: 340))
        #expect(!drag.canDrop && drag.tip.y == 370)
        drag.update(finger: .init(x: 240, y: 155))
        #expect(!drag.canDrop)
        drag.update(finger: .init(x: 122, y: 95))
        #expect(drag.canDrop && drag.tip == CGPoint(x: 122, y: 125))
        drag.update(finger: .init(x: 122, y: 345))
        #expect(!drag.canDrop)
    }

    private func record() -> MapEditablePostRecord {
        .init(id: UUID(), locationID: UUID(), latitude: 47.6062, longitude: -122.3321,
              placeName: "Original place", caption: "Unchanged", photos: [],
              audience: .privateOnly, createdAt: Date(timeIntervalSince1970: 100))
    }

    private func target(at tip: CGPoint) -> MapEditablePostPinDrag.Target {
        .init(postID: UUID(), tip: tip)
    }
}
#endif
