import MapKit
import SwiftUI
import UIKit

/// A minus is a control, not a lift or a tap on the map behind it.
@MainActor
private func isMapPostRemoveTouch(_ touchedView: UIView?) -> Bool {
    var ancestor = touchedView
    while let view = ancestor {
        if let control = view as? UIControl,
           control.accessibilityIdentifier?.hasPrefix("maptalk.organizer.delete.") == true { return true }
        if view is MKMapView { break }
        ancestor = view.superview
    }
    return false
}

/// Attach to the Map itself, before its overlay controls. The callback point is
/// in SwiftUI's global space (not UIKit's window). Convert in the MapReader scope
/// with `mapProxy.convert(point, from: .global)`; the caller owns the enabled gate.
@MainActor
struct MapPostCreationLongPress: UIGestureRecognizerRepresentable {
    static let sustainedDuration: TimeInterval = 0.45
    var isEnabled = true
    /// The owner also sets Map.interactionModes to [] while moving a Post.
    /// Empty-map holds leave this false and retain ordinary map interaction.
    var isDragging = false
    var minimumPressDuration: TimeInterval = Self.sustainedDuration
    /// Optional pre-recognition hit test in the same SwiftUI global space as
    /// the phase callbacks. A rejected point leaves native map gestures alone.
    var shouldBeginAtPoint: ((CGPoint) -> Bool)? = nil
    /// Reject native overlays before the map hold can claim their long presses.
    /// Unlike map callbacks, these hit-test points are UIWindow-local.
    var excludesWindowPoint: ((CGPoint) -> Bool)? = nil
    /// A held notebook pin can enter organizing without lifting its artwork.
    /// A returned action handles release in place; movement starts the actual lift.
    typealias StationaryRelease = () -> Void
    var preparePinHold: ((CGPoint) -> StationaryRelease?)? = nil
    var onChanged: ((CGPoint) -> Void)? = nil
    var onEnded: ((CGPoint) -> Void)? = nil
    var onCancelled: ((CGPoint) -> Void)? = nil
    /// Global remains authoritative for map projection; the optional window
    /// and translation only place a lifted tile over that same map.
    let onBegan: (CGPoint, UIWindow?, CGSize) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(isEnabled: isEnabled, isDragging: isDragging,
                    converter: converter, shouldBeginAtPoint: shouldBeginAtPoint,
                    excludesWindowPoint: excludesWindowPoint,
                    onCancelled: onCancelled)
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = ReleaseTrackingHold()
        recognizer.minimumPressDuration = minimumPressDuration
        recognizer.allowableMovement = 10
        recognizer.numberOfTouchesRequired = 1
        recognizer.numberOfTapsRequired = 0
        // Once a hold wins, the underlying annotation/control must not also tap.
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        (recognizer as? ReleaseTrackingHold)?.nextDuration = minimumPressDuration
        context.coordinator.isEnabled = isEnabled
        context.coordinator.isDragging = isDragging
        context.coordinator.converter = context.converter
        context.coordinator.shouldBeginAtPoint = shouldBeginAtPoint
        context.coordinator.excludesWindowPoint = excludesWindowPoint
        context.coordinator.onCancelled = onCancelled
        if recognizer.state != .began, recognizer.state != .changed,
           recognizer.minimumPressDuration != minimumPressDuration {
            recognizer.minimumPressDuration = minimumPressDuration
        }
        if !isEnabled {
            // Disabling may synchronously deliver UIKit's cancellation while
            // SwiftUI is updating. Clear ownership now and notify next turn.
            context.coordinator.cancel(deferred: true)
        }
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        switch recognizer.state {
        case .began:
            guard isEnabled, recognizer.numberOfTouches == 1, !coordinator.hasBegun else { return }
            let point = context.converter.location(in: .global)
            guard point.x.isFinite, point.y.isFinite else { return }
            coordinator.hasBegun = true
            coordinator.lastPoint = point
            let window = recognizer.view?.window
            let local = window.map { recognizer.location(in: $0) } ?? point
            coordinator.pressPoint = point
            coordinator.pickup = MapNotebookPickupTravel()
            coordinator.windowOffset = CGSize(width: local.x - point.x, height: local.y - point.y)
            coordinator.stationaryRelease = preparePinHold?(point)
            if coordinator.stationaryRelease == nil { onBegan(point, window, coordinator.windowOffset) }
        case .changed:
            guard coordinator.hasBegun else { return }
            guard isEnabled, recognizer.numberOfTouches == 1 else {
                coordinator.cancel()
                return
            }
            let point = context.converter.location(in: .global)
            guard point.x.isFinite, point.y.isFinite else { return }
            coordinator.lastPoint = point
            if coordinator.stationaryRelease != nil {
                if coordinator.pickup.track(from: coordinator.pressPoint, to: point) {
                    onBegan(coordinator.pressPoint, recognizer.view?.window, coordinator.windowOffset)
                }
                guard coordinator.pickup.lifted else { return }
                if coordinator.pickup.dragged { coordinator.stationaryRelease = nil }
            }
            onChanged?(point)
        case .ended:
            guard coordinator.hasBegun else { return }
            guard isEnabled else {
                coordinator.cancel()
                return
            }
            // UIKit may already report zero touches; use the actual release as
            // captured before UIKit cleared it, with the original space offset.
            if let local = (recognizer as? ReleaseTrackingHold)?.releaseInWindow {
                let point = CGPoint(x: local.x - coordinator.windowOffset.width,
                                    y: local.y - coordinator.windowOffset.height)
                if point.x.isFinite, point.y.isFinite { coordinator.lastPoint = point }
            } else if recognizer.numberOfTouches > 0 {
                let point = context.converter.location(in: .global)
                if point.x.isFinite, point.y.isFinite { coordinator.lastPoint = point }
            }
            let point = coordinator.lastPoint
            coordinator.hasBegun = false
            coordinator.lastPoint = nil
            if let stationary = coordinator.stationaryRelease {
                coordinator.stationaryRelease = nil
                guard let point else { stationary(); return }
                let wasLifted = coordinator.pickup.lifted
                let startsHere = coordinator.pickup.track(from: coordinator.pressPoint, to: point)
                guard coordinator.pickup.dragged else {
                    // Small tap jitter can lift the picture but must never move the record.
                    if wasLifted { onCancelled?(point) }
                    stationary()
                    return
                }
                if startsHere { onBegan(coordinator.pressPoint, recognizer.view?.window, coordinator.windowOffset) }
            }
            if let point { onEnded?(point) }
        case .cancelled, .failed:
            coordinator.cancel()
        default:
            break
        }
    }

    private final class ReleaseTrackingHold: UILongPressGestureRecognizer {
        var releaseInWindow: CGPoint?
        var nextDuration: TimeInterval?
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let window = touch.window {
                releaseInWindow = touch.location(in: window)
            }
            super.touchesEnded(touches, with: event)
        }
        override func reset() {
            super.reset()
            releaseInWindow = nil
            // The first long press enters organizing while still tracking the
            // original finger. The next touch must not require that hold again.
            if let nextDuration, minimumPressDuration != nextDuration {
                minimumPressDuration = nextDuration
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var isDragging: Bool
        var converter: CoordinateSpaceConverter
        var shouldBeginAtPoint: ((CGPoint) -> Bool)?
        var excludesWindowPoint: ((CGPoint) -> Bool)?
        var onCancelled: ((CGPoint) -> Void)?
        var hasBegun = false
        var lastPoint: CGPoint?
        var pressPoint: CGPoint = .zero
        var windowOffset: CGSize = .zero
        var stationaryRelease: StationaryRelease?
        var pickup = MapNotebookPickupTravel()
        init(isEnabled: Bool, isDragging: Bool, converter: CoordinateSpaceConverter,
             shouldBeginAtPoint: ((CGPoint) -> Bool)?,
             excludesWindowPoint: ((CGPoint) -> Bool)?, onCancelled: ((CGPoint) -> Void)?) {
            self.isEnabled = isEnabled
            self.isDragging = isDragging
            self.converter = converter
            self.shouldBeginAtPoint = shouldBeginAtPoint
            self.excludesWindowPoint = excludesWindowPoint
            self.onCancelled = onCancelled
        }

        func cancel(deferred: Bool = false) {
            guard hasBegun else { return }
            let point = lastPoint
            let callback = stationaryRelease == nil || pickup.lifted ? onCancelled : nil
            hasBegun = false
            lastPoint = nil
            stationaryRelease = nil
            guard let point, let callback else { return }
            if deferred { DispatchQueue.main.async { callback(point) } }
            else { callback(point) }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard isEnabled, !isMapPostRemoveTouch(touch.view) else { return false }
            // SwiftUI overlays may share a UIKit recognizer host with the map.
            if let window = touch.view?.window,
               excludesWindowPoint?(touch.location(in: window)) == true { return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // A quick tap still wins as soon as this hold fails on release.
            // A completed hold wins over marker taps/holds, not map movement.
            isEnabled && otherGestureRecognizer !== gestureRecognizer
                && (otherGestureRecognizer is UITapGestureRecognizer
                    || otherGestureRecognizer is UILongPressGestureRecognizer)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, gestureRecognizer.numberOfTouches == 1 else { return false }
            if let shouldBeginAtPoint {
                let point = converter.location(in: .global)
                guard point.x.isFinite, point.y.isFinite, shouldBeginAtPoint(point) else { return false }
            }
            var view = gestureRecognizer.view
            while let current = view {
                if (current.gestureRecognizers ?? []).contains(where: {
                    $0 !== gestureRecognizer && Self.isMapTransform($0)
                        && ($0.state == .began || $0.state == .changed)
                }) { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            !isDragging && Self.isMapTransform(otherGestureRecognizer)
        }

        private static func isMapTransform(_ recognizer: UIGestureRecognizer) -> Bool {
            recognizer is UIPanGestureRecognizer || recognizer is UIPinchGestureRecognizer
                || recognizer is UIRotationGestureRecognizer
        }
    }
}

/// An observer on the existing window, not another map hit surface.
@MainActor
struct MapNotebookOutsideTap: UIViewRepresentable {
    let collectionID: UUID?
    let observesBlankMap: Bool
    let folderFrame: () -> CGRect
    let titleFrame: () -> CGRect
    let onOutsideTap: (UUID?, Bool) -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.isAccessibilityElement = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.collectionID = collectionID
        probe.observesBlankMap = observesBlankMap
        probe.folderFrame = folderFrame
        probe.titleFrame = titleFrame
        probe.onOutsideTap = onOutsideTap
        probe.updateAttachment()
    }

    static func dismantleUIView(_ probe: Probe, coordinator: ()) {
        probe.collectionID = nil
        probe.observesBlankMap = false
        probe.updateAttachment()
    }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var collectionID: UUID?
        var observesBlankMap = false
        var folderFrame: (() -> CGRect)?
        var titleFrame: (() -> CGRect)?
        var onOutsideTap: ((UUID?, Bool) -> Void)?
        private lazy var observer: TouchObserver = {
            let gesture = TouchObserver(target: self, action: #selector(didTap(_:)))
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            gesture.probe = self
            gesture.delegate = self
            return gesture
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateAttachment()
        }

        func updateAttachment() {
            let target = collectionID != nil || observesBlankMap ? window : nil
            guard observer.view !== target else { return }
            observer.view?.removeGestureRecognizer(observer)
            target?.addGestureRecognizer(observer)
        }

        @objc private func didTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let start = observer.start, let window else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window, self.collectionID == start.id,
                      self.observesBlankMap == start.organizing else { return }
                self.onOutsideTap?(start.id, start.blankMap)
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            // Let MapKit's native double-tap zoom rule out a single blank tap.
            observesBlankMap && (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
        }
    }

    private final class TouchObserver: UITapGestureRecognizer {
        weak var probe: Probe?
        var start: (id: UUID?, point: CGPoint, timestamp: TimeInterval, organizing: Bool, blankMap: Bool)?
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard start == nil, touches.count == 1, let touch = touches.first,
                  !isMapPostRemoveTouch(touch.view),
                  let window = touch.window, let probe else { state = .failed; return }
            let point = touch.location(in: window)
            if probe.collectionID != nil {
                guard Self.isMapTouch(touch.view, includingPins: true),
                      let rect = probe.folderFrame?(), !rect.isEmpty, !rect.contains(point),
                      probe.titleFrame?().contains(point) != true
                else { state = .failed; return }
            }
            let blankMap = probe.observesBlankMap && Self.isMapTouch(touch.view, includingPins: false)
            guard probe.collectionID != nil || blankMap else { state = .failed; return }
            // Alert actions must not also dismiss the folder or finish map editing.
            var controller = window.rootViewController
            while let presented = controller?.presentedViewController {
                if presented is UIAlertController { state = .failed; return }
                controller = presented
            }
            start = (probe.collectionID, point, touch.timestamp, probe.observesBlankMap, blankMap)
            super.touchesBegan(touches, with: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let start, let touch = touches.first, let window = touch.window else { state = .failed; return }
            let point = touch.location(in: window)
            guard hypot(point.x - start.point.x, point.y - start.point.y) <= 10 else { state = .failed; return }
            super.touchesMoved(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let start, let touch = touches.first, touch.timestamp - start.timestamp < 0.35
            else { state = .failed; return }
            super.touchesEnded(touches, with: event)
        }

        private static func isMapTouch(_ touchedView: UIView?, includingPins: Bool) -> Bool {
            var ancestor = touchedView
            while let view = ancestor {
                if !includingPins && (view is MKAnnotationView || view is UIControl) { return false }
                if view is MKMapView { return true }
                ancestor = view.superview
            }
            return false
        }

        override func reset() { start = nil; super.reset() }
    }
}
