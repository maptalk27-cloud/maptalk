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

/// Only recognize the hold. UIKit arbitrates it against sheet and pager pans;
/// never toggle gesture recognizers owned by another view.
@MainActor
struct MapEditablePostCardLiftGesture: UIGestureRecognizerRepresentable {
    static func reader(_ id: UUID?, drag: MapEditablePostPinDrag?, enabled: Bool,
                       prepare: @escaping () -> Void = {}) -> Self {
        Self(isEnabled: enabled && id != nil && drag != nil,
             onChanged: { drag?.cardLiftChanged?($0) },
             onEnded: { drag?.cardLiftEnded?($0) },
             onCancelled: { drag?.cardLiftCancelled?($0) }) { point, window in
            guard let id else { return }
            prepare()
            drag?.cardLiftBegan?(id, point, window)
        }
    }

    var isEnabled = true
    var onChanged: ((CGPoint) -> Void)? = nil
    var onEnded: ((CGPoint) -> Void)? = nil
    var onCancelled: ((CGPoint) -> Void)? = nil
    let onBegan: (CGPoint, UIWindow) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.4
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if !isEnabled { context.coordinator.cancel() }
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let lift = context.coordinator
        guard isEnabled, let window = recognizer.view?.window else { lift.cancel(); return }
        let point = recognizer.location(in: window)
        switch recognizer.state {
        case .began:
            lift.window = window
            lift.lastPoint = point
            lift.onCancelled = onCancelled
            onBegan(point, window)
        case .changed:
            guard lift.window === window else { lift.cancel(); return }
            lift.lastPoint = point
            onChanged?(point)
        case .ended:
            guard lift.window === window else { lift.cancel(); return }
            let drop = recognizer.numberOfTouches > 0 ? point : lift.lastPoint
            lift.finish()
            onEnded?(drop)
        case .cancelled, .failed:
            lift.cancel()
        default:
            break
        }
    }

    @MainActor
    final class Coordinator {
        weak var window: UIWindow?
        var lastPoint: CGPoint = .zero
        var onCancelled: ((CGPoint) -> Void)?

        func finish() {
            window = nil
            onCancelled = nil
        }

        func cancel() {
            let callback = onCancelled
            finish()
            callback?(lastPoint)
        }

        isolated deinit { cancel() }
    }
}
