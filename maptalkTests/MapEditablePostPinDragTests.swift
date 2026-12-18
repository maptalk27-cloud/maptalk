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
    func enteringOrganizeModeDoesNotPickUpAPinOrRestartItsWiggle() {
        let drag = MapEditablePostPinDrag()
        drag.startEditing()
        let started = drag.editingStartedAt
        #expect(drag.isEditingMap && !drag.isActive)
        drag.begin(record: record(), postCount: 1, finger: .init(x: 100, y: 165),
            tip: .init(x: 100, y: 200), targets: [], bounds: bounds,
            allowsTip: { _ in true })
        #expect(drag.isActive && drag.editingStartedAt == started)
    }

    @Test
    func liftingAnOpenPostDoesNotChangeWhetherTheMapIsOrganizing() {
        for wasOrganizing in [false, true] {
            let drag = MapEditablePostPinDrag()
            if wasOrganizing { drag.startEditing() }
            for end in [MapEditablePostPinDrag.Release.cancelled, .placed] {
                drag.begin(record: record(), postCount: 1, finger: .init(x: 80, y: 180),
                    tip: .init(x: 80, y: 200), targets: [], bounds: bounds,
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
        #expect(MapEditablePostPinDrag.canPickUp(pin, at: topCorner, openedCollection: nil))
        #expect(!MapEditablePostPinDrag.canPickUp(pin, at: topCorner, openedCollection: pin.locationID))
        let outside = CGPoint(x: topCorner.x, y: topCorner.y - 2)
        #expect(!MapEditablePostPinDrag.canPickUp(pin, at: outside, openedCollection: nil))
    }

    @Test
    func fingerOutsideScreenKeepsTipBoundedAndPreservesGrabOffset() {
        let drag = MapEditablePostPinDrag()
        drag.begin(record: record(), postCount: 4,
            finger: .init(x: 100, y: 60), tip: .init(x: 100, y: 100),
            targets: [], bounds: bounds, allowsTip: { _ in true })
        drag.update(finger: .init(x: 120, y: 80))
        #expect(drag.tip == CGPoint(x: 120, y: 120))
        drag.update(finger: .init(x: -500, y: 500))
        #expect(drag.tip == CGPoint(x: bounds.minX, y: bounds.maxY))
        #expect(drag.hasMoved)
        #expect(drag.postCount == 4)
        drag.update(finger: .init(x: 900, y: -500))
        #expect(drag.tip == CGPoint(x: bounds.maxX, y: bounds.minY))
    }

    @Test
    func rejectedGeographicMoveClampsToLastValidSideWithBoundedChecks() {
        let drag = MapEditablePostPinDrag()
        var eligibilityChecks = 0
        drag.begin(record: record(), postCount: 2,
            finger: .init(x: 100, y: 200), tip: .init(x: 100, y: 200),
            targets: [], bounds: bounds) { tip in
                eligibilityChecks += 1
                return tip.x <= 150
            }
        drag.update(finger: .init(x: 220, y: 200))
        #expect(drag.tip.x <= 150 && drag.tip.x >= 149.8)
        #expect(drag.tip.y == 200)
        #expect(drag.hasMoved)
        #expect(drag.target == nil)
        #expect(eligibilityChecks <= 12)
    }

    @Test
    func exactExistingTargetOutsideCoverageRemainsReusable() {
        let drag = MapEditablePostPinDrag()
        let destination = target(at: .init(x: 250, y: 200))
        drag.begin(record: record(), postCount: 3,
            finger: .init(x: 100, y: 200), tip: .init(x: 100, y: 200),
            targets: [destination], bounds: bounds, allowsTip: { $0.x <= 150 })
        drag.update(finger: .init(x: 248, y: 200))
        #expect(drag.tip == CGPoint(x: 248, y: 200))
        #expect(drag.dropTip == destination.tip)
        #expect(drag.target?.id == destination.id)
        #expect(drag.hasMoved)
    }

    @Test
    func offscreenTargetIsNotAcceptedEvenWithinSnapDistanceOfScreenEdge() {
        let drag = MapEditablePostPinDrag()
        let offscreen = target(at: .init(x: bounds.maxX + 10, y: 200))
        drag.begin(record: record(), postCount: 1,
            finger: .init(x: 100, y: 200), tip: .init(x: 100, y: 200),
            targets: [offscreen], bounds: bounds, allowsTip: { $0.x <= 150 })
        drag.update(finger: offscreen.tip)
        #expect(drag.target == nil)
        #expect(drag.tip.x <= 150 && drag.tip.x >= 149.8)
        #expect(drag.tip.y >= bounds.minY && drag.tip.y <= bounds.maxY)
    }

    @Test
    func outsideCoverageSourceStaysPutUntilAnAllowedPointIsReached() {
        let drag = MapEditablePostPinDrag()
        let original = CGPoint(x: 40, y: 200)
        drag.begin(record: record(), postCount: 2, finger: original, tip: original,
            targets: [], bounds: bounds, allowsTip: { $0.x >= 140 })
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
        drag.begin(record: held, postCount: 0, finger: start, tip: start,
            targets: [], bounds: bounds, allowsTip: { _ in true })
        #expect(drag.isActive && !drag.hasMoved)
        #expect(drag.postCount == 1)
        drag.update(finger: start)
        #expect(!drag.hasMoved)
        drag.update(finger: .init(x: 106, y: 200))
        #expect(!drag.hasMoved)
        drag.update(finger: .init(x: 170, y: 200))
        #expect(drag.hasMoved)
        drag.update(finger: start)
        #expect(!drag.hasMoved)
        #expect(drag.target == nil)
        #expect(drag.record?.id == held.id && drag.record?.locationID == held.locationID)
        #expect(drag.record?.latitude == held.latitude && drag.record?.longitude == held.longitude)
        #expect(drag.record?.createdAt == held.createdAt && drag.record?.placeName == held.placeName)
    }

    @Test
    func cancelClearsDragAndIgnoresSubsequentFingerUpdates() {
        let drag = MapEditablePostPinDrag()
        let destination = target(at: .init(x: 250, y: 200))
        var eligibilityChecks = 0
        drag.begin(record: record(), postCount: 5,
            finger: .init(x: 100, y: 200), tip: .init(x: 100, y: 200),
            targets: [destination], bounds: bounds) { _ in
                eligibilityChecks += 1
                return true
            }
        drag.update(finger: destination.tip)
        #expect(drag.target?.id == destination.id && drag.hasMoved)
        drag.cancel()
        let tipAfterCancel = drag.tip
        let checksAfterCancel = eligibilityChecks
        #expect(!drag.isActive && !drag.hasMoved)
        #expect(drag.record == nil && drag.sourceLocationID == nil && drag.target == nil)
        #expect(drag.postCount == 1)
        drag.update(finger: .init(x: 900, y: 900))
        #expect(drag.tip == tipAfterCancel)
        #expect(eligibilityChecks == checksAfterCancel)
    }

    @Test
    func notebookFollowsEveryPointButOnlyCommitsAfterTravelAndLandsOnExactTarget() {
        let drag = MapEditablePostPinDrag()
        let destination = target(at: .init(x: 210, y: 215))
        drag.begin(record: record(), postCount: 1, finger: .init(x: 100, y: 166),
            tip: .init(x: 106, y: 200), targets: [destination], bounds: bounds,
            allowsTip: { _ in true })
        drag.update(finger: .init(x: 102, y: 167))
        #expect(drag.tip == .init(x: 108, y: 201) && !drag.hasMoved)
        drag.update(finger: .init(x: 176, y: 181))
        #expect(drag.tip == .init(x: 182, y: 215))
        #expect(drag.target?.id == destination.id && drag.dropTip == destination.tip,
                "28pt off-center must accept without pulling the cover out from under the finger")
        drag.update(finger: .init(x: 197, y: 181))
        #expect(drag.tip == .init(x: 203, y: 215), "Keep showing the actual grab offset while highlighted")
        #expect(drag.dropTip == destination.tip && drag.target?.id == destination.id)
        #expect(drag.hasMoved)
        drag.update(finger: .init(x: 168, y: 181))
        #expect(drag.target?.id == destination.id, "Accept up to the original 36pt radius")
        drag.update(finger: .init(x: 167, y: 181))
        #expect(drag.target == nil && drag.dropTip == .init(x: 173, y: 215), "Leaving the radius disarms immediately")
        drag.update(finger: .init(x: 115, y: 166))
        #expect(drag.target == nil && drag.dropTip == .init(x: 121, y: 200))
    }

    @Test
    func notebookHoverBreaksTiesBetweenDeliberatelyOverlappedGroupsButDoesNotStickOutside() {
        let drag = MapEditablePostPinDrag()
        let a = target(at: .init(x: 160, y: 205), id: "left")
        let b = target(at: .init(x: 185, y: 205), id: "right")
        let start = CGPoint(x: 74, y: 205)
        drag.begin(record: record(), postCount: 4, finger: start, tip: start,
            targets: [a, b], bounds: bounds, allowsTip: { _ in true })
        drag.update(finger: .init(x: 162, y: 205))
        #expect(drag.target?.id == a.id)
        for x: CGFloat in [174, 172, 174] {
            drag.update(finger: .init(x: x, y: 205))
            #expect(drag.target?.id == a.id)
        }
        drag.update(finger: b.tip)
        #expect(drag.target?.id == b.id)
        drag.update(finger: .init(x: 240, y: 205))
        #expect(drag.target == nil && drag.dropTip == .init(x: 240, y: 205), "Brushing two edges must not merge")
    }

    @Test
    func notebookPullingAgainstTheMapEdgeDoesNotMagnetizeToAClampedTarget() {
        let drag = MapEditablePostPinDrag()
        let destination = target(at: .init(x: bounds.minX + 2, y: 205))
        let start = CGPoint(x: 100, y: 205)
        drag.begin(record: record(), postCount: 1, finger: start, tip: start,
            targets: [destination], bounds: bounds, allowsTip: { _ in true })
        drag.update(finger: destination.tip)
        #expect(drag.target?.id == destination.id)
        drag.update(finger: .init(x: bounds.minX - 40, y: 205))
        #expect(drag.target == nil && drag.dropTip == .init(x: bounds.minX, y: 205))
    }

    @Test
    func notebookCanMergeBeyondCoverageButCannotDropThereOnceTargetIsLost() {
        let drag = MapEditablePostPinDrag()
        let start = CGPoint(x: 120, y: 200), destination = target(at: .init(x: 255, y: 200))
        drag.begin(record: record(), postCount: 2, finger: start, tip: start,
            targets: [destination], bounds: bounds, allowsTip: { $0.x <= 155 })
        drag.update(finger: .init(x: 249, y: 195))
        #expect(drag.tip == .init(x: 249, y: 195) && drag.dropTip == destination.tip)
        drag.update(finger: .init(x: 208, y: 200))
        #expect(drag.target == nil && drag.dropTip.x <= 155)
    }

    @Test
    func folderDropUsesTheExposedSideMapButNotChromeOrIneligibleMap() {
        let tipBounds = CGRect(x: 42, y: 155, width: 309, height: 565)
        let exposedMap = CGRect(x: 0, y: 155, width: 393, height: 565)
        for allowed in [true, false] {
            let drag = MapEditablePostPinDrag()
            drag.folderFrame = CGRect(x: 45.5, y: 240, width: 302, height: 340)
            let start = CGPoint(x: 99, y: 290)
            drag.begin(record: record(), postCount: 1, finger: start, tip: start,
                       targets: [], bounds: tipBounds, isCardLift: true, isFolderLift: true,
                       folderDropSurface: exposedMap, allowsTip: { _ in allowed })
            for x in [CGFloat(25), 367] {
                drag.update(finger: CGPoint(x: x, y: 350))
                #expect(drag.hasExitedNotebookFolder && drag.canDrop == allowed)
                if allowed { #expect(drag.dropTip.x == (x < tipBounds.minX ? tipBounds.minX : tipBounds.maxX)) }
            }
            drag.update(finger: CGPoint(x: 25, y: 740))
            #expect(!drag.canDrop)
        }
    }

    @Test
    func folderPullUpFollowsGrabOffsetAcrossStoryRow() {
        let drag = MapEditablePostPinDrag()
        drag.folderFrame = CGRect(x: 45, y: 240, width: 302, height: 340)
        drag.begin(record: record(), postCount: 1, finger: .init(x: 100, y: 290),
                   tip: .init(x: 100, y: 320), targets: [],
                   bounds: CGRect(x: 42, y: 0, width: 309, height: 720),
                   isCardLift: true, isFolderLift: true,
                   folderDropSurface: CGRect(x: 0, y: 0, width: 393, height: 754),
                   allowsTip: { _ in true })
        drag.update(finger: .init(x: 100, y: 245))
        #expect(!drag.hasExitedNotebookFolder && !drag.canDrop)
        drag.update(finger: .init(x: 100, y: 95))
        #expect(drag.hasExitedNotebookFolder && drag.canDrop && drag.dropTip.y == 125)
        drag.update(finger: .init(x: 100, y: 65))
        #expect(drag.canDrop && drag.tip.y == 95 && drag.dropTip == drag.tip)
        drag.update(finger: .init(x: 100, y: 195))
        #expect(drag.canDrop && drag.dropTip.y == 225)
    }

    @Test
    func notebookDragOnlyTreatsTheGlassAsABoundaryWhileItIsVisible() {
        let drag = MapEditablePostPinDrag()
        let originalFrame = CGRect(x: 80, y: 130, width: 100, height: 70)
        drag.folderFrame = originalFrame
        let start = CGPoint(x: 110, y: 150)
        drag.begin(record: record(), postCount: 1, finger: start, tip: .init(x: 107, y: 177),
            targets: [], bounds: bounds, isCardLift: true, isFolderLift: true,
            travelBounds: bounds, allowsTip: { _ in true })
        drag.update(finger: .init(x: 120, y: 150))
        #expect(drag.tip == .init(x: 117, y: 177) && !drag.hasExitedNotebookFolder && !drag.canDrop)
        drag.update(finger: .init(x: 191, y: 150))
        #expect(drag.hasExitedNotebookFolder && drag.canDrop)
        drag.folderFrame = .zero
        drag.update(finger: .init(x: 180, y: 150))
        #expect(drag.hasExitedNotebookFolder)
        drag.update(finger: .init(x: 170, y: 150))
        #expect(drag.hasExitedNotebookFolder && drag.canDrop && drag.target == nil)
        drag.update(finger: start) // The old original tile is now just an ordinary point on the map.
        #expect(drag.hasExitedNotebookFolder && drag.hasMoved && drag.canDrop && drag.target == nil)
        drag.cancel()
        #expect(!drag.hasExitedNotebookFolder)
    }

    @Test
    func extractedNotebookEntryCanReturnToItsVisibleSourceWithoutAMoveCommit() {
        let drag = MapEditablePostPinDrag()
        let held = record()
        let source = MapEditablePostPinDrag.Target(id: "origin", locationID: held.locationID, tip: .init(x: 145, y: 165))
        drag.folderFrame = CGRect(x: 80, y: 130, width: 100, height: 70)
        drag.begin(record: held, postCount: 1, finger: .init(x: 110, y: 150), tip: .init(x: 110, y: 170),
            targets: [source], bounds: bounds, isCardLift: true, isFolderLift: true,
            travelBounds: bounds, allowsTip: { _ in true })
        drag.update(finger: .init(x: 200, y: 150))
        #expect(drag.hasExitedNotebookFolder && drag.canDrop)
        drag.update(finger: .init(x: 145, y: 145))
        #expect(drag.hasExitedNotebookFolder && drag.target?.locationID == held.locationID)
        #expect(!drag.canDrop, "The drag completion must return to the source instead of calling movePost")
        #expect(drag.record?.latitude == held.latitude && drag.record?.longitude == held.longitude)
    }

    private func record() -> MapEditablePostRecord {
        .init(id: UUID(), locationID: UUID(), latitude: 47.6062, longitude: -122.3321,
              placeName: "Original place", caption: "Unchanged", photos: [],
              audience: .privateOnly, createdAt: Date(timeIntervalSince1970: 100))
    }

    private func target(at tip: CGPoint, id: String = "existing-place") -> MapEditablePostPinDrag.Target {
        .init(id: id, locationID: UUID(), tip: tip)
    }
}
#endif
