import SwiftUI
import UIKit

struct PostAlbumDragActions {
    let zone: PostAlbumDropZone
    let lift: (UUID?) -> Void
    let remove: (UUID) -> Void
}

/// UIKit coordinates tap, the stationary context menu, and lift-to-reorder.
/// Only the enclosing SwiftUI card scrolls; this grid uses its exact content height.
struct PostGalleryDraftGrid: UIViewRepresentable {
    @Binding var items: [PostAlbumGridItem]
    let isPublished: Bool
    @Environment(\.displayScale) private var displayScale
    let tileSize: CGSize
    let columns: Int
    let gap: CGFloat
    let visibleCount: Int
    var albumDrag: PostAlbumDragActions? = nil
    let perform: (PostAlbumGridAction) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private func layout() -> UICollectionViewLayout {
        let flow = UICollectionViewFlowLayout()
        let scale = max(1, displayScale)
        flow.itemSize = CGSize(width: floor(tileSize.width * scale) / scale, height: tileSize.height)
        flow.minimumInteritemSpacing = gap
        flow.minimumLineSpacing = gap
        flow.sectionInset = .zero
        return flow
    }

    func makeUIView(context: Context) -> UICollectionView {
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout())
#if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--compare-f-three") {
            view.accessibilityIdentifier = "album-grid-instance." + UUID().uuidString
        }
#endif
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.contentInsetAdjustmentBehavior = .never
        view.clipsToBounds = true
        view.register(PhotoCell.self, forCellWithReuseIdentifier: "photo")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        if albumDrag != nil {
            context.coordinator.installAlbumPickup(on: view)
        } else {
            view.dragDelegate = context.coordinator
            view.dropDelegate = context.coordinator
            view.dragInteractionEnabled = true
        }
        return view
    }

    static func dismantleUIView(_ view: UICollectionView, coordinator: Coordinator) {
        coordinator.cancelPickup(in: view)
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        let old = coordinator.parent
        coordinator.parent = self
        coordinator.albumHold?.isEnabled = !isPublished
        if old.columns != columns || old.tileSize != tileSize || old.gap != gap {
            view.setCollectionViewLayout(layout(), animated: false)
        }
        if coordinator.photos != items || old.visibleCount != visibleCount {
            coordinator.cancelPickup(in: view)
            coordinator.photos = items
            view.reloadData()
        } else if old.isPublished != isPublished {
            for cell in view.visibleCells {
                guard let path = view.indexPath(for: cell), coordinator.photos.indices.contains(path.item) else { continue }
                coordinator.updateActions(cell, photo: coordinator.photos[path.item])
            }
        }
    }

    final class PhotoCell: UICollectionViewCell {
        let picture = UIImageView()
        private var movieTile: UIView?
        override init(frame: CGRect) {
            super.init(frame: frame)
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.backgroundColor = .secondarySystemBackground
            picture.frame = contentView.bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentView.addSubview(picture)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
        required init?(coder: NSCoder) { nil }

        func show(_ photo: PostAlbumGridItem) {
            movieTile?.removeFromSuperview()
            movieTile = nil
            if let content = photo.hostedThumbnail {
                // Use the same still-only thumbnail as the published grid, never a player per cell.
                let tile = UIHostingConfiguration { content }
                    .margins(.all, 0).makeContentView()
                tile.isUserInteractionEnabled = false
                tile.frame = contentView.bounds
                tile.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                picture.image = nil
                contentView.addSubview(tile)
                movieTile = tile
            } else { picture.image = photo.image }
        }

        func updateLabel(photo: PostAlbumGridItem, index: Int, count: Int, visibleCount: Int) {
            accessibilityIdentifier = "post-matrix.gallery.photo.\(index)"
            accessibilityLabel = "View \(!photo.isVideo ? "photo" : "video") \(index + 1) of \(count)" + (index == visibleCount - 1 && count > visibleCount ? ", +\(count - visibleCount)" : "")
            accessibilityValue = photo.asset.isEmpty ? nil : photo.asset
        }
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
                             UICollectionViewDragDelegate, UICollectionViewDropDelegate {
        var parent: PostGalleryDraftGrid
        var photos: [PostAlbumGridItem]
        var pickup: PostAlbumPickup?
        weak var albumHold: UILongPressGestureRecognizer?

        init(_ parent: PostGalleryDraftGrid) {
            self.parent = parent
            self.photos = parent.items
        }
        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { min(photos.count, parent.visibleCount) }
        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "photo", for: path) as! PhotoCell
            let photo = photos[path.item]
            cell.show(photo)
            cell.updateLabel(photo: photo, index: path.item, count: photos.count, visibleCount: parent.visibleCount)
            updateActions(cell, photo: photo)
            return cell
        }
        func updateActions(_ cell: UICollectionViewCell, photo: PostAlbumGridItem) {
            cell.accessibilityCustomActions = parent.isPublished ? nil : parent.albumDrag.map { actions in
                [UIAccessibilityCustomAction(name: "Remove from Post") { _ in actions.remove(photo.id); return true }]
            }
        }
        func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
            view.deselectItem(at: path, animated: false)
            guard photos.indices.contains(path.item) else { return }
            parent.perform(.viewPhoto(photos[path.item].id))
        }

        func collectionView(_ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath],
                            point: CGPoint) -> UIContextMenuConfiguration? {
            // F reserves the long press for pickup. Replace is still available in the viewer.
            guard parent.albumDrag == nil, !parent.isPublished, paths.count == 1, let path = paths.first,
                  photos.indices.contains(path.item) else { return nil }
            let id = photos[path.item].id
            return UIContextMenuConfiguration(identifier: id as NSUUID, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: "Replace photo", image: UIImage(systemName: "photo.on.rectangle")) { _ in
                        self?.act(.replaceGalleryPhoto(id), on: id)
                    },
                    UIAction(title: "Remove photo", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        self?.act(.removeGalleryPhoto(id), on: id)
                    }
                ])
            }
        }
        private func act(_ action: PostAlbumGridAction, on id: UUID) {
            guard !parent.isPublished, parent.items.contains(where: { $0.id == id }) else { return }
            parent.perform(action)
        }

        func collectionView(_ view: UICollectionView, itemsForBeginning session: UIDragSession,
                            at path: IndexPath) -> [UIDragItem] {
            guard !parent.isPublished, parent.albumDrag == nil, photos.count > 1,
                  photos.indices.contains(path.item) else { return [] }
            let id = photos[path.item].id
            let item = UIDragItem(itemProvider: NSItemProvider(object: id.uuidString as NSString))
            item.localObject = id
            session.localContext = self
            return [item]
        }
        func collectionView(_ view: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }
        func collectionView(_ view: UICollectionView, canHandle session: UIDropSession) -> Bool {
            !parent.isPublished && session.localDragSession?.localContext as? Coordinator === self
        }
        func collectionView(_ view: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                            withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
            guard collectionView(view, canHandle: session) else { return .init(operation: .forbidden) }
            return .init(operation: .move, intent: .insertAtDestinationIndexPath)
        }
        func collectionView(_ view: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
            let current = parent.items
            guard collectionView(view, canHandle: coordinator.session), let item = coordinator.items.first,
                  let id = item.dragItem.localObject as? UUID, current.map(\.id) == photos.map(\.id),
                  let from = current.firstIndex(where: { $0.id == id }) else { return }
            let last = min(parent.visibleCount, current.count) - 1
            guard last >= 0 else { return }
            let to = min(max(coordinator.destinationIndexPath?.item ?? last, 0), last)
            let destination = IndexPath(item: to, section: 0)
            if from != to {
                var ordered = current
                let moved = ordered.remove(at: from)
                ordered.insert(moved, at: to)
                photos = ordered
                parent.items = ordered
                view.performBatchUpdates {
                    view.moveItem(at: IndexPath(item: from, section: 0), to: destination)
                } completion: { [weak self, weak view] _ in
                    guard let self, let view else { return }
                    for case let cell as PhotoCell in view.visibleCells {
                        guard let path = view.indexPath(for: cell), self.photos.indices.contains(path.item) else { continue }
                        cell.updateLabel(photo: self.photos[path.item], index: path.item, count: self.photos.count, visibleCount: self.parent.visibleCount)
                    }
                }
            }
            coordinator.drop(item.dragItem, toItemAt: destination)
        }
    }
}

