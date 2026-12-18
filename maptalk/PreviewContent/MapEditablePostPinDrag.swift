import MapKit
import Observation
import SwiftUI

/// A drag owns one Post. Moving a finger never persists or reloads data.
@MainActor @Observable
final class MapEditablePostPinDrag {
    struct Target {
        let postID: UUID
        let tip: CGPoint
    }

    private(set) var record: MapEditablePostRecord?
    private(set) var isEditingMap = false
    var deletionTarget: MapPostDeletionTarget?
    @ObservationIgnored var pressedTarget: Target?

    private(set) var isCardLift = false
    private(set) var usesWindowMapLift = false
    private(set) var canDrop = false
    private(set) var tip: CGPoint = .zero
    private(set) var hasMoved = false
    @ObservationIgnored var sheetFrame: CGRect = .zero
    @ObservationIgnored var cardLiftBegan: ((UUID, CGPoint, UIWindow) -> Void)?
    @ObservationIgnored var cardLiftChanged: ((CGPoint) -> Void)?
    @ObservationIgnored var cardLiftEnded: ((CGPoint) -> Void)?
    @ObservationIgnored var cardLiftCancelled: ((CGPoint) -> Void)?
    @ObservationIgnored let liftPreview = MapEditablePostLiftPreview()
    private var start: CGPoint = .zero
    private var originalTip: CGPoint = .zero
    private var grabOffset: CGSize = .zero
    private var bounds: CGRect = .zero
    private var travelBounds: CGRect = .zero
    private var lastAllowedTip: CGPoint?
    private var allowsTip: ((CGPoint) -> Bool)?

    var isActive: Bool { record != nil }

    func startEditing() {
        guard !isEditingMap else { return }
        isEditingMap = true
    }

    func begin(record: MapEditablePostRecord,
               finger: CGPoint, tip: CGPoint, bounds: CGRect,
               isCardLift: Bool = false, travelBounds: CGRect? = nil,
               usesWindowMapLift: Bool = false,
               allowsTip: @escaping (CGPoint) -> Bool) {
        guard !isActive, bounds.width > 0, bounds.height > 0 else { return }
        // Dragging an open Post is a one-off move, not a request to put its
        // map into organize mode. In particular a cancelled hold must leave Edit available.
        if !isCardLift { startEditing() }
        self.record = record
        self.isCardLift = isCardLift
        self.usesWindowMapLift = !isCardLift && usesWindowMapLift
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
        self.allowsTip = allowsTip
        hasMoved = false
    }

    func update(finger: CGPoint) {
        guard isActive, finger.x.isFinite, finger.y.isFinite else { return }
        defer {
            if usesWindowMapLift { liftPreview.move(to: tip) }
        }
        let movedFinger = Self.distance(finger, start) >= MapNotebookPickupTravel.dragDistance
        let proposed = CGPoint(x: finger.x + grabOffset.width, y: finger.y + grabOffset.height)
        if isCardLift && !bounds.contains(proposed) {
            tip = Self.clamp(proposed, to: travelBounds)
            canDrop = false
            hasMoved = movedFinger
            return
        }
        let screenTip = Self.clamp(proposed, to: bounds)
        // Eight points distinguish a tap/drop, not when the artwork begins
        // moving. A recognized notebook lift follows the first point of travel.
        if !movedFinger && (finger == start || !bounds.contains(originalTip)) {
            tip = originalTip
            hasMoved = false
            canDrop = !isCardLift
            return
        }
        let previousTip = lastAllowedTip ?? tip
        if allowsTip?(screenTip) == true {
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
        hasMoved = movedFinger && Self.distance(tip, originalTip) >= 1
        if canDrop { lastAllowedTip = tip }
    }

    enum Release { case cancelled, placed }

    func cancel() { finish(.cancelled) }

    func finish(_ release: Release) {
        if isCardLift || usesWindowMapLift {
            switch release {
            case .cancelled: liftPreview.hide(returningTo: originalTip)
            case .placed: liftPreview.settle(at: tip)
            }
        }
        record = nil
        isCardLift = false
        usesWindowMapLift = false
        canDrop = false
        allowsTip = nil
        lastAllowedTip = nil
        hasMoved = false
    }

    func endOrganizing() {
        cancel()
        isEditingMap = false
        deletionTarget = nil
        pressedTarget = nil
    }

    func clearCardLiftActions() {
        cardLiftBegan = nil
        cardLiftChanged = nil
        cardLiftEnded = nil
        cardLiftCancelled = nil
    }

    static func clamp(_ point: CGPoint, to bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX),
                y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    static func canPickUp(_ target: Target, at point: CGPoint) -> Bool {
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

    @ViewBuilder
    var body: some View {
        if drag.usesWindowMapLift {
            MapEditablePostDragPlacement(drag: drag, marker: nil)
        } else if let record = drag.record, !drag.isCardLift {
            MapEditablePostDragPlacement(drag: drag, marker:
                PostPlaceMapMarker(post: record.mapPost(ownerID: ownerID), count: 1, isSelected: true))
        } else {
            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Only the placement observes per-point input.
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
