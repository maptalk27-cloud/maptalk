import MapKit
import Observation
import SwiftUI

/// A held map pin owns every Post at its location. Screen-space targets are captured once
/// while the map is stationary; moving a finger never persists or reloads data.
@MainActor @Observable
final class MapEditablePostPinDrag {
    struct Target {
        let id: String
        let locationID: UUID
        let tip: CGPoint
    }

    private(set) var record: MapEditablePostRecord?
    private(set) var isEditingMap = false
    var deletionTarget: MapPostDeletionTarget?
    var openFolderID: UUID?
    var folderPage = 0
    var folderAnchor: CGPoint?
    @ObservationIgnored var pressedTarget: Target?

    func closeFolder() {
        openFolderID = nil
        folderPage = 0
        folderAnchor = nil
        folderFrame = .zero
        notebookTitleFrame = .zero
    }
    private(set) var editingStartedAt = Date()
    private(set) var postCount = 1
    private(set) var isCardLift = false
    private(set) var usesWindowMapLift = false
    private(set) var isFolderLift = false
    private(set) var hasExitedNotebookFolder = false
    private(set) var remainingCover: MapEditablePostRecord?
    private(set) var canDrop = false
    private(set) var target: Target?
    private(set) var tip: CGPoint = .zero
    private(set) var hasMoved = false
    @ObservationIgnored var sheetFrame: CGRect = .zero
    @ObservationIgnored var folderFrame: CGRect = .zero
    @ObservationIgnored var notebookTitleFrame: CGRect = .zero
    @ObservationIgnored var projectPlace: ((CLLocationCoordinate2D) -> CGPoint?)?
    @ObservationIgnored var folderLiftBegan: ((UUID, CGPoint, UIWindow, CGRect) -> Void)?
    @ObservationIgnored var cardLiftBegan: ((UUID, CGPoint, UIWindow) -> Void)?
    @ObservationIgnored var cardLiftChanged: ((CGPoint) -> Void)?
    @ObservationIgnored var cardLiftEnded: ((CGPoint) -> Void)?
    @ObservationIgnored var cardLiftCancelled: ((CGPoint) -> Void)?
    @ObservationIgnored let liftPreview = MapEditablePostLiftPreview()
    private var start: CGPoint = .zero
    private var originalTip: CGPoint = .zero
    private var grabOffset: CGSize = .zero
    private var targets: [Target] = []
    private var bounds: CGRect = .zero
    private var travelBounds: CGRect = .zero
    private var lastAllowedTip: CGPoint?
    private var allowsTip: ((CGPoint) -> Bool)?
    @ObservationIgnored private var sourceFolderFrame = CGRect.zero
    @ObservationIgnored private var folderDropSurface = CGRect.zero

    var isActive: Bool { record != nil }
    var sourceLocationID: UUID? { record?.locationID }
    /// Only the landing position snaps. Rendering always follows the grab offset.
    var dropTip: CGPoint { target?.tip ?? tip }

    func startEditing() {
        guard !isEditingMap else { return }
        editingStartedAt = Date()
        isEditingMap = true
    }

    func begin(record: MapEditablePostRecord, postCount: Int,
               finger: CGPoint, tip: CGPoint, targets: [Target], bounds: CGRect,
               isCardLift: Bool = false, remainingCover: MapEditablePostRecord? = nil,
               isFolderLift: Bool = false,
               travelBounds: CGRect? = nil, folderDropSurface: CGRect = .zero,
               usesWindowMapLift: Bool = false,
               allowsTip: @escaping (CGPoint) -> Bool) {
        guard !isActive, bounds.width > 0, bounds.height > 0 else { return }
        // Dragging an open Post is a one-off move, not a request to put its
        // map into organize mode. In particular a cancelled hold must leave Edit available.
        if !isCardLift || isFolderLift { startEditing() }
        self.record = record
        self.postCount = max(1, postCount)
        self.isCardLift = isCardLift
        self.usesWindowMapLift = !isCardLift && usesWindowMapLift
        self.isFolderLift = isFolderLift
        sourceFolderFrame = isFolderLift ? folderFrame : .zero
        self.folderDropSurface = isFolderLift ? folderDropSurface : .zero
        hasExitedNotebookFolder = false
        self.remainingCover = remainingCover
        canDrop = !isCardLift
        // Lift exactly where the existing pin is. Screen constraints start
        // with actual movement, never teleport a near-edge pin on long press.
        self.tip = tip
        originalTip = tip
        start = finger
        grabOffset = CGSize(width: tip.x - finger.x, height: tip.y - finger.y)
        self.bounds = bounds
        self.travelBounds = travelBounds ?? bounds
        lastAllowedTip = !isCardLift && bounds.contains(tip) && allowsTip(tip) ? tip : nil
        self.targets = targets.filter { bounds.contains($0.tip) }
        self.allowsTip = allowsTip
        target = nil
        hasMoved = false
    }

    func update(finger: CGPoint) {
        guard isActive, finger.x.isFinite, finger.y.isFinite else { return }
        defer {
            if usesWindowMapLift { liftPreview.move(to: tip) }
            if usesWindowMapLift || isCardLift {
                liftPreview.showDestinationBeneathCover(target != nil && canDrop)
            }
        }
        let movedFinger = hasExitedNotebookFolder || Self.distance(finger, start) >= MapNotebookPickupTravel.dragDistance
        let proposed = CGPoint(x: finger.x + grabOffset.width, y: finger.y + grabOffset.height)
        if isFolderLift && !hasExitedNotebookFolder {
            // Until the finger crosses the glass edge this is only a pickup.
            // Once the glass is gone its previous rectangle is just map.
            if !sourceFolderFrame.isEmpty && sourceFolderFrame.insetBy(dx: -4, dy: -4).contains(finger) {
                tip = Self.clamp(proposed, to: travelBounds)
                target = nil
                canDrop = false
                hasMoved = movedFinger
            return
            }
            hasExitedNotebookFolder = true
        }
        // An extracted card must travel out of its sheet first. This is a
        // preview, not a new map coordinate; releasing here returns it intact.
        // The exposed side gutter may be narrower than the thumbnail's inset.
        // A finger on visible map can drop there; keep the pin itself on-screen.
        // The header, tab bar and geographic eligibility rules are unchanged.
        let sideDrop = hasExitedNotebookFolder && folderDropSurface.contains(finger)
            && (bounds.minY..<bounds.maxY).contains(proposed.y)
            && (proposed.x < bounds.minX || proposed.x >= bounds.maxX)
        if isCardLift && !bounds.contains(proposed) && !sideDrop {
            tip = Self.clamp(proposed, to: travelBounds)
            target = nil
            canDrop = false
            hasMoved = movedFinger
                return
        }
        let screenTip = Self.clamp(proposed, to: bounds)
        // Eight points distinguish a tap/drop, not when the artwork begins
        // moving. A recognized notebook lift follows the first point of travel.
        if !movedFinger && (finger == start || !bounds.contains(originalTip)) {
            tip = originalTip
            target = nil
            hasMoved = false
            canDrop = !isCardLift
            return
        }
        // Compare matching pin tips, not raw finger coordinates: grabbing the
        // top versus bottom of a thumbnail must have the same drop behavior.
        // A drag against the edge must not merge merely because the map
        // clamps the projected landing point onto a nearby folder.
        let accepted = movedFinger ? mergeTarget(near: proposed) : nil
        let previousTip = lastAllowedTip ?? tip
        if let accepted {
            // Existing owned places remain reusable, even outside today's GPS
            // coverage. The whole group lands at that exact existing pin.
            tip = screenTip
            // Dropping an extracted tile on its own visible pin returns it
            // intact. Never reassign its coordinates or enqueue a sync.
            canDrop = !(isFolderLift && accepted.locationID == sourceLocationID)
        } else if allowsTip?(screenTip) == true {
            tip = screenTip
            canDrop = true
        } else if bounds.contains(previousTip), lastAllowedTip != nil || allowsTip?(previousTip) == true {
            // Reuse the cached geographic index. Only a rejected move needs a
            // short boundary search; no polygon rebuilding during gestures.
            var inside = previousTip
            var outside = screenTip
            for _ in 0..<10 {
                let middle = CGPoint(x: (inside.x + outside.x) / 2, y: (inside.y + outside.y) / 2)
                if allowsTip?(middle) == true { inside = middle }
                else { outside = middle }
            }
            tip = inside
            canDrop = true
        } else if isCardLift {
            // Until a valid map area is reached, keep the lifted preview
            // following the finger without allowing an invalid placement.
            tip = screenTip
            canDrop = false
        } else {
            tip = lastAllowedTip ?? originalTip
            canDrop = false
        }
        // A legacy pin outside current coverage stays put until dragged into
        // an allowed area or an existing location; it never grants a new disk.
        hasMoved = hasExitedNotebookFolder || (movedFinger && Self.distance(tip, originalTip) >= 1)
        if target?.id != accepted?.id { target = accepted }
        if canDrop && accepted == nil { lastAllowedTip = tip }
    }

    private func mergeTarget(near point: CGPoint) -> Target? {
        // All notebook tiles use the same cover-to-pin offset, so comparing
        // their tips is exactly comparing their visual cover centers; the
        // finger's original grab offset is already included in `point`.
        // Use the original map-pin acceptance radius for notebook covers too.
        // Two 60pt covers can brush edges without arming a merge; the held
        // cover stays under the finger regardless of whether the target accepts.
        let enter: CGFloat = 36
        var nearest: Target?
        var bestSquared = enter * enter
        for candidate in targets {
            let dx = point.x - candidate.tip.x, dy = point.y - candidate.tip.y
            let squared = dx * dx + dy * dy
            if squared < bestSquared || (squared == bestSquared && nearest == nil) {
                bestSquared = squared
                nearest = candidate
            }
        }
        // Break a near tie between two overlapping centers without extending
        // the merge zone. Leaving the center clears both highlight and drop.
        if let nearest, let current = target, current.id != nearest.id {
            let distance = Self.distance(point, current.tip)
            if distance <= enter && distance <= sqrt(bestSquared) + 3 { return current }
        }
        return nearest
    }

    enum Release {
        case cancelled, placed
        case merged(into: CGRect)
    }

    func cancel() { finish(.cancelled) }

    func finish(_ release: Release) {
        if isCardLift || usesWindowMapLift {
            switch release {
            case .cancelled: liftPreview.hide(returningTo: originalTip)
            case let .merged(rect): liftPreview.merge(into: rect)
            case .placed: liftPreview.settle(at: dropTip)
            }
        }
        record = nil
        postCount = 1
        isCardLift = false
        usesWindowMapLift = false
        isFolderLift = false
        sourceFolderFrame = .zero
        folderDropSurface = .zero
        hasExitedNotebookFolder = false
        remainingCover = nil
        canDrop = false
        target = nil
        targets = []
        allowsTip = nil
        lastAllowedTip = nil
        hasMoved = false
    }

    func endOrganizing() {
        cancel()
        isEditingMap = false
        deletionTarget = nil
        pressedTarget = nil
        closeFolder()
    }

    func clearCardLiftActions() {
        cardLiftBegan = nil
        cardLiftChanged = nil
        cardLiftEnded = nil
        cardLiftCancelled = nil
        folderLiftBegan = nil
        projectPlace = nil
    }

    static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    static func canPickUp(_ target: Target, at point: CGPoint, openedCollection: UUID?) -> Bool {
        if let openedCollection, target.locationID == openedCollection { return false }
        let size = PostPlaceMapMarker.markerSize
        return CGRect(origin: CGPoint(x: target.tip.x - size.width / 2, y: target.tip.y - size.height),
                      size: size).contains(point)
    }

    static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }
}

/// Observe the real native sheet edge, not a guessed compact fraction. The
/// measurement is non-published and never participates in the sheet's layout.
struct MapEditablePostSheetFrameReader: UIViewRepresentable {
    let onChange: (CGRect) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.onChange = onChange }

    final class Probe: UIView {
        var onChange: ((CGRect) -> Void)?
        override func layoutSubviews() { super.layoutSubviews(); report() }
        override func didMoveToWindow() { super.didMoveToWindow(); report() }
        private func report() {
            guard let window, bounds.width > 0, bounds.height > 0 else { return }
            onChange?(convert(bounds, to: window))
        }
    }
}

/// Only this lightweight view observes per-frame finger movement. The map,
/// photo editor and location library do not rebuild on every drag tick.
struct MapEditablePostDragOverlay: View {
    let drag: MapEditablePostPinDrag
    let ownerID: UUID
    let places: [MapEditablePostMapSnapshot.Place]

    @ViewBuilder
    var body: some View {
        if drag.usesWindowMapLift {
            MapEditablePostDragPlacement(drag: drag, marker: nil)
        } else if let record = drag.record, !drag.isCardLift {
            let place = places.first { $0.id == record.locationID }
            let artwork = drag.postCount > 1 ? (place?.folderFront() ?? record) : record
            MapEditablePostDragPlacement(drag: drag, marker:
                PostPlaceMapMarker(post: artwork.mapPost(ownerID: ownerID), count: drag.postCount,
                                   isSelected: true, firstMediaOnly: drag.postCount > 1))
        } else {
            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// The placement alone observes per-point input. A page of photos or a group
/// mosaic is projected once at pickup, not rebuilt on every pan event.
private struct MapEditablePostDragPlacement: View {
    let drag: MapEditablePostPinDrag
    // The native window owns the tile from pickup through landing. Draw only
    // the map drop point beneath it; older map presentations still draw both.
    let marker: PostPlaceMapMarker?

    var body: some View {
        GeometryReader { geometry in
            let origin = geometry.frame(in: .global).origin
            let tip = CGPoint(x: drag.tip.x - origin.x, y: drag.tip.y - origin.y)
            Circle().fill(Color.mint)
                .frame(width: 8, height: 8)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .position(tip)
            if let marker {
                marker
                    .shadow(color: .black.opacity(0.2), radius: 9, y: 6)
                    .position(x: tip.x, y: tip.y - PostPlaceMapMarker.markerSize.height / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}
