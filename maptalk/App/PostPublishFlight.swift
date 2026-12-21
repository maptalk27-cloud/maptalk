import SwiftUI
import UIKit

/// One-shot feedback after the draft sheet has finished closing.
@MainActor
struct PostPublishFlight {
    let post: RealPost

    func play(from tip: CGPoint) {
        guard let scene = UIApplication.shared.connectedScenes.first(where: {
            $0.activationState == .foregroundActive && $0 is UIWindowScene
        }) as? UIWindowScene, let window = scene.keyWindow,
              let root = window.rootViewController, let bar = tabBar(in: root),
              bar.window === window, !bar.isHidden else { return }

        let feedback = UIImpactFeedbackGenerator(style: .light)
        guard !UIAccessibility.isReduceMotionEnabled, window.bounds.contains(tip) else {
            feedback.impactOccurred()
            return
        }

        // Me is the trailing tab. Use its rendered position, including the
        // floating bar's margins, without replacing the native tab item.
        let rtl = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let area = bar.bounds.inset(by: bar.safeAreaInsets)
        let slot = area.width / CGFloat(max(1, bar.items?.count ?? 3))
        let center = CGPoint(x: rtl ? area.minX + slot / 2 : area.maxX - slot / 2, y: area.midY)
        let avatar = avatarImage(in: bar, near: center, radius: slot / 2)
        let end = avatar.map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: window) }
            ?? bar.convert(center, to: window)
        let size = PostPlaceMapMarker.markerSize
        let start = CGPoint(x: tip.x, y: tip.y - size.height / 2)
        let tile = UIHostingConfiguration {
            PostPlaceMapMarker(post: post, count: 1, isSelected: true)
        }.margins(.all, 0).makeContentView()
        tile.isUserInteractionEnabled = false
        tile.accessibilityElementsHidden = true
        tile.bounds.size = size
        tile.center = start
        window.addSubview(tile)
        feedback.prepare()
        UIView.animateKeyframes(withDuration: 0.52, delay: 0, options: [.allowUserInteraction, .calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.22) {
                tile.center = CGPoint(x: start.x, y: start.y - 18)
                tile.transform = CGAffineTransform(scaleX: 1.14, y: 1.14)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.22, relativeDuration: 0.30) {
                tile.center = CGPoint(x: start.x + (end.x - start.x) * 0.56, y: start.y + (end.y - start.y) * 0.15 - 18)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.52, relativeDuration: 0.48) { tile.center = end }
            UIView.addKeyframe(withRelativeStartTime: 0.22, relativeDuration: 0.78) {
                tile.transform = CGAffineTransform(scaleX: 0.25, y: 0.25)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.78, relativeDuration: 0.22) { tile.alpha = 0 }
        } completion: { finished in
            tile.removeFromSuperview()
            guard finished, bar.selectedItem === bar.items?.first else { return }
            feedback.impactOccurred()
            let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
            pulse.values = [1, 1.13, 0.98, 1]
            pulse.duration = 0.24
            avatar?.layer.add(pulse, forKey: "postArrived")
        }
    }

    private func tabBar(in controller: UIViewController) -> UITabBar? {
        if let tabs = controller as? UITabBarController { return tabs.tabBar }
        return controller.children.lazy.compactMap { tabBar(in: $0) }.first
    }

    private func avatarImage(in view: UIView, near point: CGPoint, radius: CGFloat) -> UIImageView? {
        guard !view.isHidden, view.alpha > 0 else { return nil }
        if let image = view as? UIImageView, image.image != nil, (16...40).contains(image.bounds.width),
           abs(image.bounds.midX - point.x) < radius { return image }
        return view.subviews.lazy.compactMap {
            avatarImage(in: $0, near: $0.convert(point, from: view), radius: radius)
        }.first
    }
}
