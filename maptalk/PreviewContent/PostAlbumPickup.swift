import SwiftUI
import UIKit

/// A target belongs to this card, never to the window or another Post.
@MainActor final class PostAlbumDropZone {
    weak var view: PostAlbumTrashView?
    func contains(_ point: CGPoint, in window: UIWindow) -> Bool {
        guard let view, view.window === window else { return false }
        return view.bounds.contains(view.convert(point, from: window))
    }
}

struct PostAlbumRemoveTarget: UIViewRepresentable {
    let zone: PostAlbumDropZone
    func makeUIView(context: Context) -> PostAlbumTrashView {
        let view = PostAlbumTrashView()
        zone.view = view
        return view
    }
    func updateUIView(_ view: PostAlbumTrashView, context: Context) { zone.view = view }
}

final class PostAlbumTrashView: UIView {
    private let strip = UIButton(type: .system)
    override init(frame: CGRect) {
        super.init(frame: frame)
        strip.isAccessibilityElement = false
        strip.layer.cornerCurve = .continuous
        strip.layer.cornerRadius = 14
        strip.clipsToBounds = true
        strip.backgroundColor = .systemBackground
        addSubview(strip)
        arm(false)
        isAccessibilityElement = true
        accessibilityLabel = "Remove from Post"
        accessibilityIdentifier = "post-matrix.gallery.remove-target"
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
        super.layoutSubviews()
        strip.frame = bounds.insetBy(dx: 0, dy: 3)
    }
    func arm(_ armed: Bool) {
        var style = UIButton.Configuration.plain()
        style.title = armed ? "Release to remove" : "Drag here to remove"
        style.image = UIImage(systemName: armed ? "trash.fill" : "trash",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        style.imagePadding = 6
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var text = incoming
            text.font = .preferredFont(forTextStyle: .subheadline)
            return text
        }
        style.background.cornerRadius = 14
        style.background.backgroundColor = armed ? .systemRed : UIColor.systemRed.withAlphaComponent(0.12)
        style.baseForegroundColor = armed ? .white : .systemRed
        strip.configuration = style
    }
}

@MainActor final class PostAlbumPickup {
    let id: UUID
    let source: Int
    let preview: UIView
    let offset: CGPoint
    var slot: Int
    var armed = false
    init(id: UUID, source: Int, preview: UIView, offset: CGPoint) {
        self.id = id; self.source = source; self.slot = source
        self.preview = preview; self.offset = offset
    }
}

extension PostGalleryDraftGrid.Coordinator {
    func installAlbumPickup(on grid: UICollectionView) {
        // Exactly one lift recognizer for F; no competing system drag or menu timer.
        grid.dragInteractionEnabled = false
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(trackAlbumPickup(_:)))
        albumHold = hold
        hold.minimumPressDuration = 0.22
        hold.allowableMovement = 12
        grid.addGestureRecognizer(hold)
    }

    @objc private func trackAlbumPickup(_ hold: UILongPressGestureRecognizer) {
        guard let grid = hold.view as? UICollectionView else { return }
        guard let window = grid.window, let actions = parent.albumDrag, !parent.isPublished
        else { cancelPickup(in: grid); return }
        let point = hold.location(in: window)
        let location = hold.location(in: grid)
        switch hold.state {
        case .began:
            guard let path = grid.indexPathForItem(at: location), photos.indices.contains(path.item),
                  let cell = grid.cellForItem(at: path), let preview = cell.snapshotView(afterScreenUpdates: false)
            else { return }
            let frame = cell.convert(cell.bounds, to: window)
            preview.frame = frame
            preview.isUserInteractionEnabled = false
            preview.accessibilityElementsHidden = true
            preview.layer.cornerRadius = 8
            preview.clipsToBounds = true
            window.addSubview(preview)
            let photo = photos[path.item]
            pickup = .init(id: photo.id, source: path.item, preview: preview,
                           offset: CGPoint(x: frame.midX - point.x, y: frame.midY - point.y))
            cell.alpha = 0.16
            actions.lift(photo.id)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            sizePreview(preview, armed: false)
        case .changed:
            guard let pickup else { return }
            let armed = actions.zone.contains(point, in: window)
            if armed != pickup.armed {
                pickup.armed = armed
                actions.zone.view?.arm(armed)
                sizePreview(pickup.preview, armed: armed)
                if armed { UISelectionFeedbackGenerator().selectionChanged() }
            }
            pickup.preview.center = CGPoint(x: point.x + pickup.offset.x,
                                            y: point.y + (armed ? -pickup.preview.bounds.height * 0.28 - 18 : pickup.offset.y))
            if let slot = slot(at: location, in: grid), !armed, slot != pickup.slot {
                pickup.slot = slot
                showGap(pickup, in: grid)
            }
        case .ended:
            guard let pickup else { return }
            let remove = actions.zone.contains(point, in: window)
            let destination = slot(at: location, in: grid)
            cancelPickup(in: grid)
            guard parent.items.map(\.id) == photos.map(\.id),
                  photos.indices.contains(pickup.source), photos[pickup.source].id == pickup.id else { return }
            if remove { actions.remove(pickup.id) }
            else if let destination, destination != pickup.source {
                var reordered = parent.items
                let item = reordered.remove(at: pickup.source)
                reordered.insert(item, at: destination)
                parent.items = reordered
            }
        case .cancelled, .failed: cancelPickup(in: grid)
        default: break
        }
    }

    private func slot(at point: CGPoint, in grid: UICollectionView) -> Int? {
        // Read the fixed slots, not the cells animating out of the finger's way.
        (0..<min(photos.count, parent.visibleCount)).first { index in
            grid.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
                .insetBy(dx: -parent.gap / 2, dy: -parent.gap / 2).contains(point) == true
        }
    }

    private func sizePreview(_ preview: UIView, armed: Bool) {
        let scale: CGFloat = UIAccessibility.isReduceMotionEnabled ? 1 : armed ? 0.55 : 1.035
        UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            preview.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }

    private func showGap(_ pickup: PostAlbumPickup, in grid: UICollectionView) {
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.14,
                       delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            for cell in grid.visibleCells {
                guard let index = grid.indexPath(for: cell)?.item,
                      let from = grid.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { continue }
                var next = index
                if index == pickup.source { next = pickup.slot }
                else if index > pickup.source && index <= pickup.slot { next -= 1 }
                else if index < pickup.source && index >= pickup.slot { next += 1 }
                guard let to = grid.layoutAttributesForItem(at: IndexPath(item: next, section: 0)) else { continue }
                cell.transform = CGAffineTransform(translationX: to.center.x - from.center.x,
                                                   y: to.center.y - from.center.y)
            }
        }
    }

    func cancelPickup(in grid: UICollectionView) {
        guard let pickup else { return }
        self.pickup = nil
        pickup.preview.removeFromSuperview()
        parent.albumDrag?.zone.view?.arm(false)
        parent.albumDrag?.lift(nil)
        for cell in grid.visibleCells {
            cell.layer.removeAllAnimations()
            cell.transform = .identity
            cell.alpha = 1
        }
    }
}
