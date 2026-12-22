#if DEBUG
import SwiftUI

/// Place navigation stays secondary to the friend's current visit and expression.
struct POIPreviewFriendPlaceHeading: View {
    let place: RatedPOI
    let isSaved: Bool
    let onOpen: (() -> Void)?
    let onShare: (() -> Void)?
    let onToggleSave: () -> Void

    var body: some View {
        POIStoryPlaceHeading(place: place, onOpen: onOpen, trailingAction: AnyView(
            HStack(spacing: 0) {
                if let onShare {
                    POICardActionButton.forward(action: onShare)
                        .accessibilityIdentifier("poi.preview.share")
                } else if let destination = MapDirectionsDestination(name: place.poi.name, coordinate: place.poi.coordinate) {
                    PlaceDirectionsButton(destination: destination)
                        .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
                }
                POIPreviewPlaceSaveButton(place: place, isSaved: isSaved, onToggle: onToggleSave)
            }
        ))
    }
}

struct POIPreviewPlaceSaveButton: View {
    let place: RatedPOI
    let isSaved: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(isSaved ? "取消收藏" : "收藏")地点：\(place.poi.name)")
        .accessibilityValue(isSaved ? "已收藏" : "未收藏")
        .accessibilityHint("仅本地预览")
        .accessibilityIdentifier("poi.preview.friend-place.save.\(place.id.uuidString)")
    }
}
#endif
