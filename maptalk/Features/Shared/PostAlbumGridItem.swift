import SwiftUI

enum PostAlbumGridAction {
    case viewPhoto(UUID), replaceGalleryPhoto(UUID), removeGalleryPhoto(UUID)
}

/// The collection view owns gestures only. Its caller owns the original ID, bytes and ordering.
enum PostAlbumGridItem: Equatable, Identifiable {
    case notebook(MapEditablePostPhoto)
#if DEBUG && targetEnvironment(simulator)
    case sample(PostMatrixPhoto)
#endif
    var id: UUID {
        switch self {
        case .notebook(let photo): photo.id
#if DEBUG && targetEnvironment(simulator)
        case .sample(let photo): photo.id
#endif
        }
    }
    var isVideo: Bool {
        switch self {
        case .notebook(let photo): photo.isVideo
#if DEBUG && targetEnvironment(simulator)
        case .sample(let photo): photo.movie != nil
#endif
        }
    }
    var asset: String {
#if DEBUG && targetEnvironment(simulator)
        if case .sample(let photo) = self { return photo.asset }
#endif
        return ""
    }
    @MainActor var image: UIImage? {
#if DEBUG && targetEnvironment(simulator)
        if case .sample(let photo) = self { return photo.image }
#endif
        return nil
    }
    @MainActor var hostedThumbnail: AnyView? {
        switch self {
        case .notebook(let photo):
            return AnyView(GeometryReader { MapPostNotebookImage(photo: photo, size: $0.size) })
#if DEBUG && targetEnvironment(simulator)
        case .sample(let photo): return photo.movie == nil ? nil : AnyView(PostLabPhoto(photo: photo))
#endif
        }
    }
}
