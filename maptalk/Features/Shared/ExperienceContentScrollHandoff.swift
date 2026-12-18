import SwiftUI
import UIKit

/// SwiftUI's scrollDisabled environment also disables nested media galleries.
/// Restrict this policy to the panel's own vertical scroll view instead, keeping
/// its content (and video player) mounted throughout interactive sheet resizing.
struct ExperienceContentScrollHandoff: UIViewRepresentable {
    let isScrollable: Bool

    func makeUIView(context: Context) -> ProbeView { ProbeView() }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.isScrollable = isScrollable
        uiView.refreshAncestor()
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: ()) {
        uiView.detach()
    }

    final class ProbeView: UIView {
        // A page replacement can attach the new probe before removing the old
        // one. Keep one true baseline per UIScrollView; the latest attached
        // panel owns the policy until it leaves.
        private final class ScrollLease {
            let baseline: Bool
            var probes: [ObjectIdentifier] = []
            var requests: [ObjectIdentifier: Bool] = [:]

            init(_ scroll: UIScrollView) { baseline = scroll.isScrollEnabled }

            func apply(to scroll: UIScrollView) {
                let enabled = baseline && (probes.last.flatMap { requests[$0] } ?? true)
                if scroll.isScrollEnabled != enabled { scroll.isScrollEnabled = enabled }
            }
        }
        private static let leases = NSMapTable<UIScrollView, ScrollLease>(
            keyOptions: .weakMemory, valueOptions: .strongMemory
        )

        var isScrollable = false
        private weak var scrollView: UIScrollView?
        private var isDetached = false

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refreshAncestor()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            refreshAncestor()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            refreshAncestor()
        }

        func refreshAncestor() {
            guard !isDetached, window != nil else { releaseScrollView(); return }
            var ancestor = superview
            var candidate: UIScrollView?
            while let view = ancestor {
                if let scroll = view as? UIScrollView {
                    // Never apply this policy to the horizontal page collection.
                    if !(scroll is UICollectionView) { candidate = scroll }
                    break
                }
                ancestor = view.superview
            }
            if scrollView !== candidate {
                releaseScrollView()
                if let candidate {
                    let lease = Self.leases.object(forKey: candidate) ?? ScrollLease(candidate)
                    Self.leases.setObject(lease, forKey: candidate)
                    lease.probes.append(ObjectIdentifier(self))
                    scrollView = candidate
                }
            }
            if let scrollView, let lease = Self.leases.object(forKey: scrollView) {
                lease.requests[ObjectIdentifier(self)] = isScrollable
                lease.apply(to: scrollView)
            }
        }

        func detach() {
            isDetached = true
            releaseScrollView()
        }

        private func releaseScrollView() {
            if let scrollView, let lease = Self.leases.object(forKey: scrollView) {
                let id = ObjectIdentifier(self)
                lease.probes.removeAll { $0 == id }
                lease.requests.removeValue(forKey: id)
                lease.apply(to: scrollView)
                if lease.probes.isEmpty { Self.leases.removeObject(forKey: scrollView) }
            }
            scrollView = nil
        }
    }
}

/// When everything fits, vertical movement belongs to the system sheet, even
/// after expanding it. An overflowing editor still scrolls normally.
struct MapNotebookVerticalScroll<Content: View>: View {
    let allowsScrolling: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.isScrollEnabled) private var parentScrollEnabled
    @State private var overflows = false

    var body: some View {
        ScrollView {
            // Only gate this page, not its nested media or text editor.
            content().environment(\.isScrollEnabled, parentScrollEnabled)
        }
        .scrollDisabled(!allowsScrolling || !overflows)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                > geometry.containerSize.height + 1
        } action: { _, value in
            overflows = value
        }
    }
}
