import MapKit
import SwiftUI

struct MapEditablePostAnnotations: MapContent {
    let layer: PostMapLayer
    let ownerID: UUID
    let drag: MapEditablePostPinDrag
    let canEdit: Bool
    var onRequestDelete: ((MapEditablePostRecord) -> Void)? = nil
    let onSelectRecord: (UUID) -> Void

    var body: some MapContent {
        ForEach(layer.markers.filter { layer.layout.displays($0.id) }) { post in
            let isSource = drag.record?.id == post.id
            let label = post.notebookDisplayTitle
            Annotation(label, coordinate: post.coordinate, anchor: .bottom) {
                Button { if !drag.isActive { onSelectRecord(post.id) } } label: {
                    PostPlaceMapMarker(post: post.mapPost(ownerID: ownerID), count: 1,
                                       isSelected: layer.selectedID == post.id)
                        .modifier(MapPostWiggle(id: post.id, drag: drag))
                }
                .buttonStyle(.plain)
                .postCoverMotion(layer.layout.motion, key: [post.id])
                .opacity(isSource ? 0 : 1)
                .accessibilityLabel(label)
                .accessibilityHint(!canEdit ? "Open Post"
                    : drag.isEditingMap ? "Tap to open. Drag to move."
                    : "Tap to open. Hold to edit the map, then drag to move.")
                .accessibilityIdentifier("maptalk.mock-post.marker.\(post.id)")
                .overlay(alignment: .topLeading) {
                    if canEdit {
                        let photo = PostPlaceMapMarker.photoRect
                        MapEditablePostRemoveAffordance(record: post, drag: drag, onRequest: onRequestDelete)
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
    let onRequest: ((MapEditablePostRecord) -> Void)?

    @ViewBuilder var body: some View {
        if let onRequest, drag.isEditingMap,
           !drag.isActive {
            MapPostRemoveButton(title: record.notebookDisplayTitle, recordID: record.id) {
                guard drag.isEditingMap, !drag.isActive else { return }
                onRequest(record)
            }
        }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reverse = false

    func body(content: Content) -> some View {
        let active = drag.isEditingMap && !drag.isActive && !reduceMotion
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

    var notebookDisplayTitle: String { PostCaption.displayTitle(title, createdAt: createdAt) }
}
