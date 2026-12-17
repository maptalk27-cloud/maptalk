import SwiftUI

/// This trial is intentionally not a MapEditablePostRecord: a rich-text sample
/// must never put attachment tokens into a real Post's plain-text caption.
struct MapInlineMemoryTrial: View {
    private enum Destination: Identifiable {
        case insert(NSRange), edit(Int), play(Int)

        var id: String {
            switch self {
            case .insert(let range): return "insert-" + String(range.location)
            case .edit(let index): return "edit-" + String(index)
            case .play(let index): return "play-" + String(index)
            }
        }
    }

    private let items = MapInlineMemoryItem.samples
    @State private var message = MapInlineMemoryDocument(
        text: "下午没赶行程，沿着海边慢慢走。\u{FFFC}\n天快黑了才想起来拍照。",
        groups: [MapInlineMemoryItem.sampleCollection])
    @State private var isEditing = true
    @State private var destination: Destination?
    @State private var hasInserted = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text(verbatim: "c")
                        .font(.system(size: 23, design: .serif).italic())
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color(red: 0.24, green: 0.36, blue: 0.29), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: "chengsi").font(.headline)
                        Text("Private · Sample only").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(isEditing ? "Done" : "Edit") { isEditing.toggle() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("inline-memory.mode")
                }
                Text(verbatim: "Four Seasons Lānaʻi")
                    .font(.title3.weight(.semibold))
                MapInlineMemoryText(document: $message, isEditable: isEditing, bubbleLabel: { ids in
                    let label = ids.first.flatMap { id in items.first { $0.id == id }?.title } ?? "Memory"
                    return ids.count > 1 ? label + " +" + String(ids.count - 1) : label
                }, bubbleBadge: { ids, dark, scale in
                    let members = ids.compactMap { id in items.first { $0.id == id } }
                    return MapPostInlineBadgeImage.make(markers: members.map { ($0.id, $0.placeCategory) },
                                                        dark: dark, scale: scale)
                }, onInsert: { range in
                    guard isEditing, destination == nil else { return }
                    destination = .insert(range)
                }, onBubble: { index in
                    guard destination == nil, message.groups.indices.contains(index) else { return }
                    destination = isEditing ? .edit(index) : .play(index)
                })
                .frame(maxWidth: .infinity, alignment: .leading)
                if isEditing && !hasInserted {
                    Text("Touch and hold the text to insert a memory.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                MapInlineMemoryArtwork(item: items[0])
                    .frame(maxWidth: .infinity).frame(height: 104)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PostReadingStyle.sideInset)
            .padding(.vertical, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemBackground))
        .accessibilityIdentifier("inline-memory.preview")
        .sheet(item: $destination) { page in
            Group {
                switch page {
                case .insert(let range):
                    MapInlineMemoryPicker(items: items, selectedIDs: [], insertsOnSelection: true) { ids in
                        if message.insert(ids, at: range) { hasInserted = true }
                    }
                case .edit(let index):
                    if message.groups.indices.contains(index) {
                        MapInlineMemoryPicker(items: items, selectedIDs: message.groups[index]) { ids in
                            _ = message.setGroup(ids, at: index)
                        }
                    }
                case .play(let index):
                    if message.groups.indices.contains(index) {
                        MapInlineMemoryReader(items: message.groups[index].compactMap { id in items.first { $0.id == id } })
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}
