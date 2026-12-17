#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// A page of a pocket journal: ink comes first. The sheet itself is the paper,
/// and the only insert affordance lives at the end of the entry.
struct PostConceptPaper: View {
    @Binding var draft: PostMatrixDraft
    let expanded: Bool
    let perform: (PostLabAction) -> Void

    private enum Line: Hashable { case title, body }
    @FocusState private var focus: Line?
    @State private var adding: Line?
    @ScaledMetric(relativeTo: .title2) private var headlineSize = 27.0
    @ScaledMetric(relativeTo: .body) private var bodySize = 16.0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                masthead
                writing
                if !draft.photos.isEmpty {
                    photographs.padding(.top, containsWriting ? 13 : 3)
                }
                if !draft.bubble.isEmpty {
                    Button { perform(.replayBubble) } label: {
                        PostLabBubbleGlyph(stops: draft.bubble)
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Bubble, \(draft.bubble.count) places")
                    .accessibilityIdentifier("post-matrix.replay-bubble")
                    .padding(.top, 3)
                }
                colophon
                    .padding(.top, draft.bubble.isEmpty ? 8 : 0)
            }
            .padding(.horizontal, 23)
            .padding(.top, 10)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden, axes: .vertical)
        .background(Color(uiColor: .systemBackground))
        .onChange(of: focus) { _, field in if field == nil { adding = nil } }
        .onChange(of: draft.isPublished) { _, _ in adding = nil; focus = nil }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil; adding = nil }
            }
        }
    }

    private var masthead: some View {
        HStack(alignment: .center) {
            Text(Date.now.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .textCase(.uppercase).tracking(1.2)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Button {
                adding = nil; focus = nil
                perform(.publication)
            } label: {
                HStack(spacing: 4) {
                    Text(draft.isPublished ? "Published" : "Publish")
                        .font(.subheadline.weight(.medium))
                    Image(systemName: draft.isPublished ? "chevron.down" : "arrow.up.right")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(draft.isPublished ? Color.secondary : Color.primary)
                .frame(minWidth: 76, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!draft.isPublished && !draft.canPublish)
            .opacity(draft.isPublished || draft.canPublish ? 1 : 0.35)
            .accessibilityLabel(draft.isPublished ? "Published" : "Publish")
            .accessibilityIdentifier("post-matrix.publication")
        }
    }

    private var containsWriting: Bool { !draft.title.isEmpty || !draft.body.isEmpty }
    private var isBlankPage: Bool {
        !containsWriting && draft.photos.isEmpty && draft.bubble.isEmpty
    }
    private var headline: Font { .system(size: headlineSize, weight: .semibold) }
    private var ink: Font { .system(size: bodySize, weight: .regular) }

    @ViewBuilder private var writing: some View {
        let showsTitle = !draft.title.isEmpty || adding == .title || focus == .title
            || (!draft.isPublished && isBlankPage && adding != .body && focus != .body)
        let showsBody = !draft.body.isEmpty || adding == .body || focus == .body
        if showsTitle || showsBody {
            VStack(alignment: .leading, spacing: 5) {
                if showsTitle {
                    if draft.isPublished {
                        Text(draft.title).font(headline).tracking(-0.65)
                            .lineLimit(expanded ? nil : 2)
                            .accessibilityIdentifier("post-matrix.title")
                    } else {
                        TextField(isBlankPage ? "Start writing…" : "Title",
                                  text: $draft.title, axis: .vertical)
                            .textFieldStyle(.plain).font(headline).tracking(-0.65)
                            .lineLimit(1...(expanded || focus == .title ? 5 : 2))
                            .focused($focus, equals: .title)
                            .accessibilityLabel("Title").accessibilityIdentifier("post-matrix.title")
                    }
                }
                if showsBody {
                    if draft.isPublished {
                        Text(draft.body).font(ink).lineSpacing(2)
                            .lineLimit(expanded ? nil : 3)
                            .accessibilityIdentifier("post-matrix.body")
                    } else {
                        TextField("Write a note…", text: $draft.body, axis: .vertical)
                            .textFieldStyle(.plain).font(ink).lineSpacing(2)
                            .lineLimit(1...(expanded || focus == .body ? 16 : 3))
                            .focused($focus, equals: .body)
                            .accessibilityLabel("Body").accessibilityIdentifier("post-matrix.body")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
        }
    }

    private var photographs: some View {
        let height: CGFloat = expanded ? 152 : 96
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .center, spacing: 6) {
                ForEach(draft.photos) { photo in
                    Button { perform(.viewPhoto(photo.id)) } label: {
                        PostLabPhoto(photo: photo)
                            .frame(width: height * aspect(of: photo), height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("View photo \((draft.photos.firstIndex(where: { $0.id == photo.id }) ?? 0) + 1)")
                }
            }
        }
        .frame(height: height)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func aspect(of photo: PostMatrixPhoto) -> CGFloat {
        guard let size = photo.image?.size, size.height > 0 else { return 1.35 }
        return min(1.8, max(0.64, size.width / size.height))
    }

    private var colophon: some View {
        HStack(alignment: .center, spacing: 12) {
            if !draft.isPublished {
                Menu {
                    if draft.title.isEmpty {
                        Button("Add title", systemImage: "textformat.size") { insert(.title) }
                    }
                    if draft.body.isEmpty {
                        Button("Add text", systemImage: "text.alignleft") { insert(.body) }
                    }
                    Button("Add photos", systemImage: "photo.on.rectangle") { perform(.addPhoto) }
                    Button(draft.bubble.isEmpty ? "Add Bubble" : "Edit Bubble",
                           systemImage: "point.3.connected.trianglepath.dotted") { perform(.editBubble) }
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.secondary.opacity(0.09), in: Circle())
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Insert").accessibilityIdentifier("post-matrix.insert")
            }
            Spacer(minLength: 0)
            Text("—  @chengsi")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
    }

    private func insert(_ field: Line) {
        adding = field
        // Ensure the missing line exists before giving it keyboard focus.
        Task { @MainActor in
            await Task.yield()
            focus = field
        }
    }
}
#endif
