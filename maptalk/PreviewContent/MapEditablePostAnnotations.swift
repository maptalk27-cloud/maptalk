import MapKit
import SwiftUI

struct MapEditablePostAnnotations: MapContent {
    let snapshot: MapEditablePostMapSnapshot
    let ownerID: UUID
    let drag: MapEditablePostPinDrag
    let canEdit: Bool
    var openNotebookCollectionID: UUID? = nil
    var highlightedLocationID: UUID? = nil
    var onRequestDelete: ((MapEditablePostRecord) -> Void)? = nil
    let onSelectRecord: (UUID) -> Void

    // Remove the actual MapKit annotation (including its system hit and AX
    // proxy), not just its artwork. A split only reveals the remainder once
    // the held entry is outside the folder, and hides it again on return.
    private var visiblePlaces: [MapEditablePostMapSnapshot.Place] {
        guard let opened = openNotebookCollectionID else { return snapshot.places }
        let revealRemainder = drag.isFolderLift && drag.hasExitedNotebookFolder
            && drag.sourceLocationID == opened && drag.remainingCover != nil
        return revealRemainder ? snapshot.places : snapshot.places.filter { $0.id != opened }
    }

    var body: some MapContent {
        ForEach(visiblePlaces) { group in
            let isSource = drag.sourceLocationID == group.id
            let leavesRemainder = isSource && drag.isCardLift && drag.remainingCover != nil
            let cover = leavesRemainder ? (drag.remainingCover ?? group.cover) : group.cover
            let count = leavesRemainder ? max(1, group.count - 1) : group.count
            let artwork = count > 1
                ? (group.folderFront(omitting: leavesRemainder ? drag.record?.id : nil) ?? cover) : cover
            let label = count > 1 ? MapNotebookTile.folderName(for: group) : cover.notebookDisplayTitle
            Annotation(label, coordinate: cover.coordinate, anchor: .bottom) {
                Button { if !drag.isActive { onSelectRecord(cover.id) } } label: {
                    MapEditablePostEditingMarker(post: artwork.mapPost(ownerID: ownerID),
                        count: count,
                        isSelected: !isSource && (group.isSelected || highlightedLocationID == group.id),
                        drag: drag, locationID: group.id)
                }
                .buttonStyle(.plain)
                .opacity(isSource && !leavesRemainder ? 0 : 1)
                .accessibilityLabel(label)
                .accessibilityValue(count > 1 ? "\(count) entries" : "")
                .accessibilityHint(!canEdit ? (group.count > 1 ? "Open collection" : "Open Post")
                    : drag.isEditingMap ? "Tap to open. Drag to move."
                    : "Tap to open. Hold to edit the map, then drag to move.")
                .accessibilityIdentifier("maptalk.mock-post.marker.\(cover.locationID)")
                .overlay(alignment: .topLeading) {
                    if canEdit, group.count == 1 {
                        let photo = PostPlaceMapMarker.photoRect
                        MapEditablePostRemoveAffordance(record: cover, drag: drag, isMapMarker: true, onRequest: onRequestDelete)
                            .offset(x: photo.minX - 14, y: max(-5, photo.minY - 14))
                    }
                }
            }
            .annotationTitles(.hidden)
        }
    }
}

/// A sibling of the open/drag surface, not a button inside another button.
/// The observing leaf stays live even when MapKit retains its annotation.
struct MapEditablePostRemoveAffordance: View {
    let record: MapEditablePostRecord
    let drag: MapEditablePostPinDrag
    var isMapMarker = false
    let onRequest: ((MapEditablePostRecord) -> Void)?

    @ViewBuilder var body: some View {
        if let onRequest, drag.isEditingMap,
           !drag.isActive, !isMapMarker || drag.openFolderID == nil {
            MapPostRemoveButton(title: record.notebookDisplayTitle, recordID: record.id) {
                guard drag.isEditingMap, !drag.isActive else { return }
                onRequest(record)
            }
        }
    }
}

/// The destination ring hugs the cover, not its caption or the invisible hit area.
private struct MapPostMergeOutline: View {
    var body: some View {
        let photo = PostPlaceMapMarker.photoRect
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(.mint, lineWidth: 2)
            .frame(width: photo.width + 8, height: photo.height + 8)
            .offset(y: photo.minY - 4)
            .allowsHitTesting(false)
    }
}

private struct MapEditablePostEditingMarker: View {
    let post: RealPost
    let count: Int
    let isSelected: Bool
    let drag: MapEditablePostPinDrag
    let locationID: UUID

    var body: some View {
        // Observe editing here, inside the actual annotation View. MapKit may
        // retain its content closure; a captured Bool can outlive Done.
        let accepts = drag.target?.locationID == locationID && drag.canDrop && locationID != drag.sourceLocationID
        PostPlaceMapMarker(post: post, count: count, isSelected: isSelected, firstMediaOnly: count > 1)
            .overlay(alignment: .top) {
                if accepts { MapPostMergeOutline() }
            }
            .modifier(MapPostWiggle(id: locationID, drag: drag))
    }

}

/// One stable rhythm per pin/entry, not new random values on each redraw.
struct MapPostOrganizingRhythm: Equatable {
    let signedTilt: Double
    let halfCycle: TimeInterval
    let startDelay: TimeInterval

    init(id: UUID) {
        let seed = withUnsafeBytes(of: id.uuid) { bytes in
            bytes.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        }
        let bits = seed ^ (seed >> 16)
        let direction = bits.isMultiple(of: 2) ? 1.0 : -1.0
        signedTilt = direction * (1.10 + 0.06 * Double((bits >> 4) % 6))
        halfCycle = 0.16 + 0.004 * Double((bits >> 10) % 13)
        startDelay = 0.01 * Double(((bits >> 3) ^ (bits >> 16)) % 8)
    }
}

/// Keep the artwork mounted. Edit, drag and Done only change its rotation.
struct MapPostWiggle: ViewModifier {
    let id: UUID
    let drag: MapEditablePostPinDrag
    var enabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reverse = false

    func body(content: Content) -> some View {
        let active = enabled && drag.isEditingMap && !drag.isActive && !reduceMotion
        let rhythm = MapPostOrganizingRhythm(id: id)
        let tilt = active ? rhythm.signedTilt : 0
        content
            .animation(reverse && active
                ? .easeInOut(duration: rhythm.halfCycle).repeatForever().delay(rhythm.startDelay)
                : .linear(duration: 0.08)) { view in
                view.rotationEffect(.degrees(reverse ? -tilt : tilt), anchor: .bottom)
            }
            .transaction { $0.disablesAnimations = false }
            .onChange(of: active, initial: true) { _, value in reverse = value }
    }
}

extension MapEditablePostRecord {
    var notebookTitle: String? {
        guard let clean = title?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else { return nil }
        return clean
    }

    var notebookLabel: String {
        if let notebookTitle { return notebookTitle }
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return String(text.prefix(100)) }
        if let media = photos.first { return media.isVideo ? "Video entry" : "Photo entry" }
        return "Pinned entry"
    }

    var notebookDisplayTitle: String { PostCaption.displayTitle(title, createdAt: createdAt) }

    /// Prefer the actual entry title, then the caller's existing Post title
    /// projection. A pin's shared place/collection name is never an entry title.
    func folderEntryTitle(resolvedTitle: String?) -> String {
        if let notebookTitle { return notebookTitle }
        if let clean = resolvedTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty { return clean }
        return MapNotebookTile.dateTitle(createdAt)
    }
}

/// An entry inside the open folder. Closed folders use PostPlaceMapMarker.
struct MapNotebookTile: View {
    static let width: CGFloat = 78
    static let coverSide: CGFloat = 60
    private static let captionHeight: CGFloat = 17
    private static let gap: CGFloat = 3
    private static let iconRadius: CGFloat = 13.5
    static let height = coverSide + gap + captionHeight
    nonisolated static func dateTitle(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func folderName(for place: MapEditablePostMapSnapshot.Place) -> String {
        place.notebookCollectionTitle ?? dateTitle(place.notebookCollectionDate)
    }

    let record: MapEditablePostRecord
    var resolvedTitle: String?
    var isSelected = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let title = record.folderEntryTitle(resolvedTitle: resolvedTitle)
        let lifted = isSelected && !reduceMotion
        let shape = RoundedRectangle(cornerRadius: Self.iconRadius, style: .continuous)
        VStack(spacing: Self.gap) {
            artwork
                .frame(width: Self.coverSide, height: Self.coverSide)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(isSelected ? PostPlaceMapMarker.selectionColor : .white.opacity(0.81),
                                       lineWidth: isSelected ? PostPlaceMapMarker.selectionWidth : 1)
                }
                .shadow(color: .black.opacity(isSelected ? 0.24 : 0.17), radius: isSelected ? 5 : 2, y: isSelected ? 3 : 1)
                .scaleEffect(lifted ? 1.05 : 1)
                .offset(y: lifted ? -1.5 : 0)
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: isSelected)
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .shadow(color: scheme == .dark ? .black : .white, radius: 1.2)
                .lineLimit(1)
                .frame(height: Self.captionHeight)
        }
        .frame(width: Self.width, height: Self.height, alignment: .top)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var artwork: some View {
        let side = Self.coverSide
        if let photo = record.photos.first {
            let kind: RealPost.Attachment.Kind = photo.videoURL.map {
                .video(url: $0, poster: photo.posterURL)
            } ?? .photo(photo.url)
            let media = RealPost.Attachment(id: photo.id, kind: kind)
            PostMediaCover(attachments: [media], side: side)
        } else {
            ZStack(alignment: .topLeading) {
                Color(red: 0.97, green: 0.95, blue: 0.89)
                let body = record.caption.trimmingCharacters(in: .whitespacesAndNewlines)
                let quote = body.isEmpty ? (record.notebookTitle ?? "") : body
                if !quote.isEmpty {
                    Text(verbatim: String(quote.prefix(100)))
                        .font(.system(size: 9, weight: .medium))
                        .lineSpacing(0)
                        .foregroundStyle(.black.opacity(0.77))
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .padding(5)
                } else {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.black.opacity(0.43))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: side, height: side)
            .clipped()
        }
    }
}
