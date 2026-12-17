import SwiftUI
import UIKit

/// A noninteractive sibling above the native sheet in its existing window.
/// It never changes the key window, presentation stack, or map camera.
@MainActor
final class MapEditablePostLiftPreview {
    private var host: UIHostingController<MapEditablePostLiftCover>?
    private var isFinishing = false
    private var windowOffset: CGSize = .zero
    private var revealsDestination = false
    private var onArrival: (() -> Void)?

    isolated deinit {
        host?.view.removeFromSuperview()
    }

    func show(record: MapEditablePostRecord, ownerID: UUID, at tip: CGPoint, in window: UIWindow,
              windowOffset: CGSize = .zero, postCount: Int = 1) {
        hide()
        guard tip.x.isFinite, tip.y.isFinite else { return }
        let host = UIHostingController(rootView: MapEditablePostLiftCover(
            post: record.mapPost(ownerID: ownerID), postCount: postCount))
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
        revealsDestination = false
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

    /// Over the accepting center only, let the destination marker show through the held image.
    /// The cover never changes position or scale as a result of hovering.
    func showDestinationBeneathCover(_ reveal: Bool) {
        guard !isFinishing, let view = host?.view, reveal != revealsDestination else { return }
        revealsDestination = reveal
        UIView.animate(withDuration: 0.09, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            view.alpha = reveal ? 0.44 : 1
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

    /// Only for a committed notebook merge. The arriving cover owns its slot
    /// until the real miniature can take over in the final frames.
    func merge(into coverRect: CGRect, onArrival: (() -> Void)? = nil) {
        guard let host, !isFinishing else { onArrival?(); return }
        guard !coverRect.isEmpty, coverRect.midX.isFinite,
              coverRect.midY.isFinite, coverRect.width.isFinite, coverRect.height.isFinite else {
            hide()
            onArrival?()
            return
        }
        let view = host.view!
        let cover = PostPlaceMapMarker.photoRect
        let scale = min(1, min(coverRect.width / cover.width, coverRect.height / cover.height))
        // Land the actual artwork, not the center of its touch area.
        let destination = CGPoint(
            x: coverRect.midX + windowOffset.width,
            y: coverRect.midY + windowOffset.height + (view.bounds.midY - cover.midY) * scale)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        self.onArrival = onArrival
        let handsOff = onArrival != nil && !reduceMotion
        isFinishing = true
        if !reduceMotion {
            let crop = UIView(frame: view.bounds.insetBy(dx: -16, dy: -16))
            crop.backgroundColor = .black
            view.mask = crop
        }
        UIView.animateKeyframes(withDuration: reduceMotion ? 0.12 : (handsOff ? 0.22 : 0.26), delay: 0,
                                options: [.beginFromCurrentState, .allowUserInteraction, .calculationModeCubic]) {
            if !reduceMotion {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.32) {
                    view.mask?.frame = cover
                }
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.94) {
                    view.center = destination
                    view.transform = CGAffineTransform(scaleX: scale, y: scale)
                }
            }
            if handsOff {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.55) { view.alpha = 1 }
            } else {
                let fadeStart = reduceMotion ? 0.0 : 0.78
                UIView.addKeyframe(withRelativeStartTime: fadeStart, relativeDuration: 1 - fadeStart) { view.alpha = 0 }
            }
        } completion: { [weak self, weak host] _ in
            guard let self, let host else { return }
            Task { @MainActor [self, host] in
                guard self.host === host else { return }
                self.revealArrivedCover()
                guard handsOff else { self.remove(host); return }
                // Allow SwiftUI to paint the real cell before removing the identically sized cover.
                UIView.animate(withDuration: 0.04, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    view.alpha = 0
                } completion: { [weak self, weak host] _ in
                    guard let self, let host else { return }
                    Task { @MainActor in self.remove(host) }
                }
            }
        }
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
            revealArrivedCover()
            host = nil
            isFinishing = false
        }
        target.view.removeFromSuperview()
        target.view.layer.removeAllAnimations()
    }

    private func revealArrivedCover() {
        let completion = onArrival
        onArrival = nil
        completion?()
    }

    private func center(for tip: CGPoint) -> CGPoint {
        CGPoint(x: tip.x + windowOffset.width, y: tip.y + windowOffset.height - PostPlaceMapMarker.markerSize.height / 2)
    }

}

private struct MapEditablePostLiftCover: View {
    let post: RealPost
    let postCount: Int

    var body: some View {
        let size = PostPlaceMapMarker.markerSize
        PostPlaceMapMarker(post: post, count: postCount, isSelected: true, firstMediaOnly: postCount > 1)
            .shadow(color: .black.opacity(0.2), radius: 9, y: 6)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
