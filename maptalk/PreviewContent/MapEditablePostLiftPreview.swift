import SwiftUI
import UIKit

/// A noninteractive sibling above the native sheet in its existing window.
/// It never changes the key window, presentation stack, or map camera.
@MainActor
final class MapEditablePostLiftPreview {
    private var host: UIHostingController<MapEditablePostLiftCover>?
    private var isFinishing = false
    private var windowOffset: CGSize = .zero

    isolated deinit {
        host?.view.removeFromSuperview()
    }

    func show(record: MapEditablePostRecord, ownerID: UUID, at tip: CGPoint, in window: UIWindow,
              windowOffset: CGSize = .zero) {
        hide()
        guard tip.x.isFinite, tip.y.isFinite else { return }
        let host = UIHostingController(rootView: MapEditablePostLiftCover(
            post: record.mapPost(ownerID: ownerID)))
        host.view.backgroundColor = .clear
        host.view.isOpaque = false
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        // Match the actual source bounds; don't put the same tile inside an
        // oversized hosting rectangle only to recenter it under the finger.
        let size = PostPlaceMapMarker.markerSize
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.clipsToBounds = false
        self.windowOffset = windowOffset
        host.view.center = center(for: tip)
        self.host = host
        isFinishing = false
        window.addSubview(host.view)
    }

    func move(to tip: CGPoint) {
        guard tip.x.isFinite, tip.y.isFinite, !isFinishing, let host else { return }
        let center = self.center(for: tip)
        guard host.view.center != center else { return }
        // The host and its cover stay unchanged throughout the drag. Only its
        // position follows input; no repeat clock or per-frame animation reset.
        UIView.performWithoutAnimation {
            host.view.center = center
        }
    }

    func hide(returningTo tip: CGPoint? = nil) {
        guard let host else { return }
        guard let tip, tip.x.isFinite, tip.y.isFinite else {
            remove(host)
            return
        }
        finish(at: tip, returning: true)
    }

    /// Only after release: settle at the actual committed pin rather than
    /// teleporting when a nearby target first becomes eligible.
    func settle(at tip: CGPoint) {
        guard tip.x.isFinite, tip.y.isFinite else { hide(); return }
        finish(at: tip, returning: false)
    }

    private func finish(at tip: CGPoint, returning: Bool) {
        guard let host, !isFinishing else { return }
        isFinishing = true
        let view = host.view!
        let destination = center(for: tip)
        let travels = !UIAccessibility.isReduceMotionEnabled && hypot(view.center.x - destination.x,
                                                                      view.center.y - destination.y) > 1
        // Keep the lifted copy visible through the short travel, then hand
        // the last frames to the already-mounted real tile. No bounce/scale.
        UIView.animateKeyframes(withDuration: travels ? (returning ? 0.22 : 0.17) : 0.10, delay: 0,
                                options: [.beginFromCurrentState, .allowUserInteraction, .calculationModeCubic]) {
            if travels {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.88) { view.center = destination }
            }
            let start = travels ? 0.65 : 0
            UIView.addKeyframe(withRelativeStartTime: start, relativeDuration: 1 - start) { view.alpha = 0 }
        } completion: { [weak self, weak host] _ in
            guard let self, let host else { return }
            Task { @MainActor [self, host] in self.remove(host) }
        }
    }

    private func remove(_ target: UIHostingController<MapEditablePostLiftCover>) {
        if host === target {
            host = nil
            isFinishing = false
        }
        target.view.removeFromSuperview()
        target.view.layer.removeAllAnimations()
    }

    private func center(for tip: CGPoint) -> CGPoint {
        CGPoint(x: tip.x + windowOffset.width, y: tip.y + windowOffset.height - PostPlaceMapMarker.markerSize.height / 2)
    }

}

private struct MapEditablePostLiftCover: View {
    let post: RealPost

    var body: some View {
        let size = PostPlaceMapMarker.markerSize
        PostPlaceMapMarker(post: post, count: 1, isSelected: true)
            .shadow(color: .black.opacity(0.2), radius: 9, y: 6)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
