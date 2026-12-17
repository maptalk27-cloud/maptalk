import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Only supplied to a published Post in the owner's compact map notebook.
    @Entry var mapNotebookAuthorLift: MapEditablePostCardLiftGesture? = nil
}

extension View {
    /// Organizing explicitly turns this whole tile into a movable object.
    /// Normal browsing leaves the media/page pans to UIKit; only the visible
    /// byline and avatar carry the lift gesture.
    func mapNotebookPublishedPickup(_ lift: MapEditablePostCardLiftGesture, organizing: Bool) -> some View {
        var wholeCard = lift
        wholeCard.isEnabled = organizing && lift.isEnabled
        var byline = lift
        byline.isEnabled = !organizing && lift.isEnabled
        return environment(\.mapNotebookAuthorLift, lift.isEnabled ? byline : nil)
            .gesture(wholeCard)
    }
}

/// Titles and folder tiles share this hold. Every point is in the source
/// UIWindow's coordinates, so a held Post can leave its surface without a jump.
@MainActor
struct MapEditablePostCardLiftGesture: UIGestureRecognizerRepresentable {
    static func reader(_ id: UUID?, drag: MapEditablePostPinDrag?, enabled: Bool,
                       prepare: @escaping () -> Void = {}) -> Self {
        Self(isEnabled: enabled && id != nil && drag != nil,
             onChanged: { drag?.cardLiftChanged?($0) },
             onEnded: { drag?.cardLiftEnded?($0) },
             onCancelled: { drag?.cardLiftCancelled?($0) }) { point, window, _ in
            guard let id else { return }
            prepare()
            drag?.cardLiftBegan?(id, point, window)
        }
    }

    var isEnabled = true
    var tracksOriginalPress = false
    /// Notebook tiles enter organizing in place; only motion lifts the cover.
    var onOrganizingHold: (() -> Void)? = nil
    var onChanged: ((CGPoint) -> Void)? = nil
    var onEnded: ((CGPoint) -> Void)? = nil
    var onCancelled: ((CGPoint) -> Void)? = nil
    let onBegan: (CGPoint, UIWindow, CGRect) -> Void

    static func trace(_ message: String) {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--map-post-drag-trace") {
            print("[PostLift] \(message)")
        }
#endif
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(isEnabled: isEnabled, onCancelled: onCancelled)
    }

    func makeUIGestureRecognizer(context: Context) -> LiftLongPressRecognizer {
        let recognizer = LiftLongPressRecognizer()
        recognizer.minimumPressDuration = 0.4
        recognizer.allowableMovement = 10
        recognizer.numberOfTouchesRequired = 1
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        recognizer.onReset = { [weak coordinator = context.coordinator] in
            coordinator?.cancel(deferred: true)
        }
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: LiftLongPressRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onCancelled = onCancelled
        if !isEnabled { context.coordinator.cancel(deferred: true) }
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: LiftLongPressRecognizer, context: Context) {
        handle(recognizer, coordinator: context.coordinator)
    }

    func handle(_ recognizer: UIGestureRecognizer, coordinator: Coordinator,
                stationaryNotebookTap: (() -> Void)? = nil) {
        switch recognizer.state {
        case .began:
            Self.trace("\(recognizer is UIPanGestureRecognizer ? "pan" : "hold") began")
            guard isEnabled, !coordinator.hasBegun,
                  recognizer.numberOfTouches == 1,
                  let view = recognizer.view, let window = view.window else { return }
            let point = recognizer.location(in: window)
            guard point.x.isFinite, point.y.isFinite else { return }
            let source = view.convert(view.bounds, to: window)
            coordinator.hasBegun = true
            coordinator.hasTracedChange = false
            coordinator.sourceWindow = window
            coordinator.lastPoint = point
            // Do not impose failure dependencies on pans before the hold wins:
            // a quick horizontal swipe or sheet drag remains native and immediate.
            coordinator.suppressAncestorPans(of: recognizer, scrollViewsOnly: tracksOriginalPress)
            if let hold = recognizer as? LiftLongPressRecognizer, let onOrganizingHold {
                let press = hold.pressInWindow ?? point
                coordinator.pendingLift = (press, source)
                coordinator.pickup = MapNotebookPickupTravel()
                coordinator.stationaryNotebookTap = stationaryNotebookTap
                onOrganizingHold()
                // A slow pull may already have crossed the pickup threshold by
                // the time the hold wins. Don't make the finger travel it twice.
                if liftIfMoved(coordinator, at: point) { onChanged?(point) }
                return
            }
            // A UIPan is delivered after touch slop. Preserve the original
            // grab offset, then replay that first delta in the same event.
            let pressed = tracksOriginalPress ? (recognizer as? LiftPanRecognizer)?.pressInWindow : nil
            onBegan(pressed ?? point, window, source)
            if let pressed, pressed != point { onChanged?(point) }
        case .changed:
            guard coordinator.hasBegun else { return }
            guard isEnabled, recognizer.numberOfTouches == 1,
                  let window = coordinator.sourceWindow,
                  recognizer.view?.window === window else {
                coordinator.cancel()
                return
            }
            let point = recognizer.location(in: window)
            guard point.x.isFinite, point.y.isFinite else { return }
            if !coordinator.hasTracedChange {
                coordinator.hasTracedChange = true
                Self.trace("\(recognizer is UIPanGestureRecognizer ? "pan" : "hold") first changed x=\(point.x), y=\(point.y)")
            }
            coordinator.lastPoint = point
            guard liftIfMoved(coordinator, at: point) else { return }
            onChanged?(point)
        case .ended:
            Self.trace("\(recognizer is UIPanGestureRecognizer ? "pan" : "hold") ended")
            guard coordinator.hasBegun else { return }
            guard isEnabled else {
                coordinator.cancel()
                return
            }
            // UIKit can already report zero touches at .ended. Use the actual
            // lift-off sample, not the previous frame, for a fast release.
            let release = (recognizer as? LiftPanRecognizer)?.releaseInWindow
                ?? (recognizer as? LiftLongPressRecognizer)?.releaseInWindow
            if tracksOriginalPress, let release, release.x.isFinite, release.y.isFinite {
                coordinator.lastPoint = release
            } else if recognizer.numberOfTouches > 0, let window = coordinator.sourceWindow {
                let point = recognizer.location(in: window)
                if point.x.isFinite, point.y.isFinite { coordinator.lastPoint = point }
            }
            if let pending = coordinator.pendingLift, let point = coordinator.lastPoint {
                let wasLifted = coordinator.pickup.lifted
                let startsAtRelease = coordinator.pickup.track(from: pending.press, to: point)
                if !coordinator.pickup.dragged {
                    let tap = coordinator.stationaryNotebookTap
                    coordinator.finish()
                    if wasLifted { onCancelled?(point) }
                    tap?()
                    return
                }
                if startsAtRelease, let window = coordinator.sourceWindow {
                    onBegan(pending.press, window, pending.source)
                }
            }
            let point = coordinator.finish()
            if let point { onEnded?(point) }
        case .cancelled, .failed:
            Self.trace("\(recognizer is UIPanGestureRecognizer ? "pan" : "hold") cancelled/failed")
            coordinator.cancel()
        default:
            break
        }
    }

    private func liftIfMoved(_ coordinator: Coordinator, at point: CGPoint) -> Bool {
        guard let pending = coordinator.pendingLift else { return true }
        guard let window = coordinator.sourceWindow else { return false }
        if coordinator.pickup.track(from: pending.press, to: point) {
            onBegan(pending.press, window, pending.source)
        }
        return coordinator.pickup.lifted
    }

    final class LiftLongPressRecognizer: UILongPressGestureRecognizer {
        var onReset: (() -> Void)?
        private(set) var pressInWindow: CGPoint?
        private(set) var releaseInWindow: CGPoint?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let window = touch.window { pressInWindow = touch.location(in: window) }
            super.touchesBegan(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let window = touch.window { releaseInWindow = touch.location(in: window) }
            super.touchesEnded(touches, with: event)
        }

        override func reset() {
            super.reset()
            pressInWindow = nil
            releaseInWindow = nil
            onReset?()
        }
    }

    final class LiftPanRecognizer: UIPanGestureRecognizer {
        var onReset: (() -> Void)?
        private(set) var pressInWindow: CGPoint?
        private(set) var releaseInWindow: CGPoint?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let window = touch.window { pressInWindow = touch.location(in: window) }
            super.touchesBegan(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, let window = touch.window { releaseInWindow = touch.location(in: window) }
            super.touchesEnded(touches, with: event)
        }

        override func reset() {
            super.reset()
            pressInWindow = nil
            releaseInWindow = nil
            onReset?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var verticalPickupOnly = false
        var onCancelled: ((CGPoint) -> Void)?
        var hasBegun = false
        var hasTracedChange = false
        var lastPoint: CGPoint?
        var pendingLift: (press: CGPoint, source: CGRect)?
        var pickup = MapNotebookPickupTravel()
        var stationaryNotebookTap: (() -> Void)?
        weak var sourceWindow: UIWindow?
        private var suppressedPans: [WeakPan] = []

        init(isEnabled: Bool, onCancelled: ((CGPoint) -> Void)?) {
            self.isEnabled = isEnabled
            self.onCancelled = onCancelled
        }

        isolated deinit {
            for item in suppressedPans { item.recognizer?.isEnabled = true }
            if hasBegun, pendingLift == nil || pickup.lifted, let point = lastPoint, let callback = onCancelled {
                DispatchQueue.main.async { callback(point) }
            }
        }

        func suppressAncestorPans(of recognizer: UIGestureRecognizer, scrollViewsOnly: Bool) {
            var view = recognizer.view
            while let current = view {
                for case let pan as UIPanGestureRecognizer in current.gestureRecognizers ?? [] {
                    guard pan !== recognizer, pan.isEnabled else { continue }
                    if scrollViewsOnly, (current as? UIScrollView)?.panGestureRecognizer !== pan { continue }
                    suppressedPans.append(WeakPan(pan))
                    pan.isEnabled = false
                }
                view = current.superview
            }
        }

        @discardableResult
        func finish() -> CGPoint? {
            let point = lastPoint
            hasBegun = false
            hasTracedChange = false
            lastPoint = nil
            pendingLift = nil
            pickup = MapNotebookPickupTravel()
            stationaryNotebookTap = nil
            sourceWindow = nil
            let pans = suppressedPans
            suppressedPans.removeAll()
            for item in pans { item.recognizer?.isEnabled = true }
            return point
        }

        func cancel(deferred: Bool = false) {
            guard hasBegun else { return }
            MapEditablePostCardLiftGesture.trace("cancel active lift")
            let callback = pendingLift == nil || pickup.lifted ? onCancelled : nil
            guard let point = finish(), let callback else { return }
            if deferred { DispatchQueue.main.async { callback(point) } }
            else { callback(point) }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, gestureRecognizer.numberOfTouches == 1 else { return false }
            if verticalPickupOnly, let pan = gestureRecognizer as? LiftPanRecognizer {
                var delta = pan.translation(in: pan.view)
                if let window = pan.view?.window, let press = pan.pressInWindow {
                    let now = pan.location(in: window)
                    delta = CGPoint(x: now.x - press.x, y: now.y - press.y)
                }
                guard Self.prefersVerticalPickup(delta) else { return false }
            }
            var view = gestureRecognizer.view
            while let current = view {
                if (current.gestureRecognizers ?? []).contains(where: {
                    $0 !== gestureRecognizer && $0 is UIPanGestureRecognizer
                        && ($0.state == .began || $0.state == .changed)
                }) { return false }
                view = current.superview
            }
            return true
        }

        static func prefersVerticalPickup(_ movement: CGPoint) -> Bool {
            // Only used on an organizing, paged tile. A diagonal pull is a
            // pickup; a predominantly horizontal swipe still turns the page.
            abs(movement.y) > 0 && abs(movement.y) >= abs(movement.x) * 0.85
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // The folder pager may start its pan even for vertical travel.
            // Give this tile exactly one direction decision, at native pan slop;
            // horizontal intent fails immediately and leaves UIKit the same swipe.
            guard isEnabled, verticalPickupOnly, gestureRecognizer is LiftPanRecognizer,
                  let surface = gestureRecognizer.view, let pager = other.view as? UIScrollView,
                  other === pager.panGestureRecognizer else { return false }
            return surface.isDescendant(of: pager)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            isEnabled
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        private final class WeakPan {
            weak var recognizer: UIPanGestureRecognizer?
            init(_ recognizer: UIPanGestureRecognizer) { self.recognizer = recognizer }
        }
    }
}

/// A tile has one native touch owner. In organizing mode a native pan can lift
/// immediately; a stationary tap still opens it. Otherwise only a hold lifts.
@MainActor
struct MapEditablePostFolderTouchSurface: UIViewRepresentable {
    let lift: MapEditablePostCardLiftGesture
    var isOrganizing = false
    var pagesHorizontally = false
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(lift: lift, isOrganizing: isOrganizing, pagesHorizontally: pagesHorizontally, onTap: onTap)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        let coordinator = context.coordinator
        let hold = coordinator.hold
        hold.minimumPressDuration = coordinator.holdDuration
        hold.allowableMovement = lift.onOrganizingHold == nil ? 10 : 16
        hold.numberOfTouchesRequired = 1
        hold.cancelsTouchesInView = true
        hold.delaysTouchesBegan = false
        hold.delaysTouchesEnded = false
        hold.delegate = coordinator.holdState
        hold.isEnabled = lift.isEnabled
        hold.addTarget(coordinator, action: #selector(Coordinator.held(_:)))
        hold.onReset = { [weak coordinator] in coordinator?.holdState.cancel(deferred: true) }
        let pan = coordinator.pan
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = coordinator.panState
        pan.isEnabled = coordinator.panState.isEnabled
        pan.addTarget(coordinator, action: #selector(Coordinator.panned(_:)))
        pan.onReset = { [weak coordinator] in coordinator?.panState.cancel(deferred: true) }
        let tap = coordinator.tap
        tap.isEnabled = lift.isEnabled
        tap.addTarget(coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.require(toFail: hold)
        tap.require(toFail: pan)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        coordinator.lift = lift
        coordinator.onTap = onTap
        coordinator.isOrganizing = isOrganizing
        coordinator.pagesHorizontally = pagesHorizontally
        coordinator.holdState.isEnabled = lift.isEnabled
        coordinator.holdState.onCancelled = lift.onCancelled
        coordinator.configureOrganizingPan()
        coordinator.panState.onCancelled = lift.onCancelled
        if !lift.isEnabled { coordinator.holdState.cancel(deferred: true) }
        if !coordinator.panState.isEnabled { coordinator.panState.cancel(deferred: true) }
        if coordinator.hold.isEnabled != lift.isEnabled { coordinator.hold.isEnabled = lift.isEnabled }
        coordinator.updateHoldDurationIfIdle()
        // A non-organizing hold enters organizing mode while its finger is
        // still down. Do not arm a second owner halfway through that touch.
        let enablesPan = coordinator.panState.isEnabled && !coordinator.holdState.hasBegun
        if coordinator.pan.isEnabled != enablesPan { coordinator.pan.isEnabled = enablesPan }
        coordinator.tap.isEnabled = lift.isEnabled
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.holdState.cancel(deferred: true)
        coordinator.panState.cancel(deferred: true)
    }

    final class Coordinator: NSObject {
        var lift: MapEditablePostCardLiftGesture
        var onTap: () -> Void
        var isOrganizing: Bool
        var pagesHorizontally: Bool
        let hold = MapEditablePostCardLiftGesture.LiftLongPressRecognizer()
        let pan = MapEditablePostCardLiftGesture.LiftPanRecognizer()
        let tap = UITapGestureRecognizer()
        let holdState: MapEditablePostCardLiftGesture.Coordinator
        let panState: MapEditablePostCardLiftGesture.Coordinator

        init(lift: MapEditablePostCardLiftGesture, isOrganizing: Bool, pagesHorizontally: Bool, onTap: @escaping () -> Void) {
            self.lift = lift
            self.onTap = onTap
            self.isOrganizing = isOrganizing
            self.pagesHorizontally = pagesHorizontally
            holdState = .init(isEnabled: lift.isEnabled, onCancelled: lift.onCancelled)
            panState = .init(isEnabled: false, onCancelled: lift.onCancelled)
            super.init()
            configureOrganizingPan()
        }

        func configureOrganizingPan() {
            panState.verticalPickupOnly = lift.onOrganizingHold != nil && pagesHorizontally && isOrganizing
            panState.isEnabled = lift.isEnabled && isOrganizing
                && (lift.onOrganizingHold == nil || panState.verticalPickupOnly)
        }

        // In a paged grid a stationary hold still enables pickup in any direction;
        // vertical pulls already lift immediately. Single-page pickup stays unchanged.
        var holdDuration: TimeInterval {
            guard lift.onOrganizingHold != nil else { return 0.4 }
            guard isOrganizing else { return 0.28 }
            return pagesHorizontally ? 0.16 : 0
        }

        func updateHoldDurationIfIdle() {
            guard !holdState.hasBegun, hold.state != .began, hold.state != .changed,
                  hold.minimumPressDuration != holdDuration else { return }
            hold.minimumPressDuration = holdDuration
        }

        @objc func held(_ recognizer: MapEditablePostCardLiftGesture.LiftLongPressRecognizer) {
            lift.handle(recognizer, coordinator: holdState, stationaryNotebookTap: isOrganizing ? onTap : nil)
            updateHoldDurationIfIdle()
        }

        @objc func panned(_ recognizer: MapEditablePostCardLiftGesture.LiftPanRecognizer) {
            lift.handle(recognizer, coordinator: panState)
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended, lift.isEnabled { onTap() }
        }
    }
}
