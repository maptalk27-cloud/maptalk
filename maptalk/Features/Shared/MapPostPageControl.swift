import SwiftUI
import UIKit

/// System paging dots support taps, continuous scrubbing, and VoiceOver page adjustments.
/// The containing pager owns the selection; this control doesn't drive the map or the store.
struct MapPostPageControl: UIViewRepresentable {
    let count: Int
    let page: Int
    let activeColor: UIColor
    let inactiveColor: UIColor
    let accessibilityID: String
    var addPage: Int? = nil
    let onSelect: (_ page: Int, _ scrubbing: Bool) -> Void

    final class Coordinator: NSObject {
        var onSelect: (Int, Bool) -> Void
        var addPage: Int?
        var isScrubbing = false
        let plus = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))

        init(onSelect: @escaping (Int, Bool) -> Void) { self.onSelect = onSelect }

        @MainActor @objc func changed(_ sender: UIPageControl) {
            guard sender.numberOfPages > 1 else { return }
            isScrubbing = sender.interactionState == .continuous
            onSelect(sender.currentPage, isScrubbing)
        }

        @MainActor func finishScrub(_ sender: UIPageControl) {
            guard isScrubbing else { return }
            isScrubbing = false
            onSelect(sender.currentPage, false)
        }
    }

    // UIKit sends valueChanged for each crossed dot, but not necessarily again
    // on lift. Observe the end without ever recognizing or competing for the gesture.
    private final class ScrubRelease: UIGestureRecognizer {
        var ended: (() -> Void)?
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish() }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish() }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
        private func finish() {
            state = .failed
            // Let UIPageControl process the final touch position first.
            DispatchQueue.main.async { [weak self] in self?.ended?() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    func makeUIView(context: Context) -> UIPageControl {
        let control = UIPageControl()
        control.backgroundStyle = .minimal
        control.accessibilityIdentifier = accessibilityID
        control.hidesForSinglePage = true
        control.allowsContinuousInteraction = true
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        let release = ScrubRelease(target: nil, action: nil)
        release.cancelsTouchesInView = false
        release.delaysTouchesBegan = false
        release.delaysTouchesEnded = false
        release.ended = { [weak control, weak coordinator = context.coordinator] in
            if let control { coordinator?.finishScrub(control) }
        }
        control.addGestureRecognizer(release)
        return control
    }

    func updateUIView(_ control: UIPageControl, context: Context) {
        context.coordinator.onSelect = onSelect
        let n = max(0, count)
        if control.numberOfPages != n { control.numberOfPages = n }
        let newAdd = addPage.flatMap { (0..<n).contains($0) ? $0 : nil }
        if context.coordinator.addPage != newAdd {
            if let old = context.coordinator.addPage, old < n {
                control.setIndicatorImage(nil, forPage: old)
                control.setCurrentPageIndicatorImage(nil, forPage: old)
            }
            if let newAdd {
                control.setIndicatorImage(context.coordinator.plus, forPage: newAdd)
                control.setCurrentPageIndicatorImage(context.coordinator.plus, forPage: newAdd)
            }
            context.coordinator.addPage = newAdd
        }
        let selected = min(max(0, page), max(0, n - 1))
        // During a thumb scrub, UIKit is ahead of the SwiftUI render pass.
        // Don't snap the indicator back to the pager's previous position.
        if !control.isTracking, !context.coordinator.isScrubbing, control.currentPage != selected {
            control.currentPage = selected
        }
        control.currentPageIndicatorTintColor = activeColor
        control.pageIndicatorTintColor = inactiveColor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIPageControl, context: Context) -> CGSize? {
        let width = max(44, uiView.size(forNumberOfPages: max(1, count)).width)
        return CGSize(width: min(width, proposal.width ?? width), height: 44)
    }
}
