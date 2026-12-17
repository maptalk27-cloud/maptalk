import SwiftUI

/// A single group gets the same quiet footprint as the original map capsule.
/// Keep authored groups separate; only the row scrolls if they don't fit.
struct PublishedMapBubbleRow: View {
    let parent: BackendMemory
    let bubbles: [MapPostInlineBubble]
    let dark: Bool
    let open: (MapPostInlineBubble) -> Void

    var body: some View {
        if bubbles.count == 1 {
            pill(bubbles[0], index: 0)
        } else {
            ViewThatFits(in: .horizontal) {
                pills.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { pills }
                    .scrollIndicators(.hidden)
            }
            .frame(height: 44)
        }
    }

    private var pills: some View {
        HStack(spacing: 4) {
            ForEach(bubbles.indices, id: \.self) { index in
                pill(bubbles[index], index: index)
            }
        }
    }

    private func pill(_ bubble: MapPostInlineBubble, index: Int) -> some View {
        Button { open(bubble) } label: {
            MapPostInlineMarkerStack(markers: bubble.memberIds.map { id in
                (id: id, category: POICategory(rawValue: parent.inlinePlaceCategories?[id.uuidString.lowercased()] ?? "") ?? .other)
            }, dark: dark)
            .accessibilityHidden(true)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Replay Bubble \(index + 1), \(bubble.memberIds.count) memories")
        .accessibilityIdentifier("post.bubble.replay.\(parent.id.uuidString).\(index)")
    }
}
