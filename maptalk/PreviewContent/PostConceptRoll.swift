#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// A contact print. The selected frame changes, but the caption and Bubble
/// belong to the whole roll. This is an isolated simulator design study.
struct PostConceptRoll: View {
    @Binding var draft: PostMatrixDraft
    let expanded: Bool
    let perform: (PostLabAction) -> Void
    @State private var frameID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let paper = Color(red: 0.978, green: 0.973, blue: 0.959)
    private let ink = Color(red: 0.115, green: 0.113, blue: 0.104)
    private let film = Color(red: 0.105, green: 0.101, blue: 0.091)
    private let signal = Color(red: 1.0, green: 0.80, blue: 0.35)
    private var photoIDs: [UUID] { draft.photos.map(\.id) }
    private var active: UUID? { frameID.flatMap { photoIDs.contains($0) ? $0 : nil } ?? photoIDs.first }
    private var hasText: Bool { !draft.title.isEmpty || !draft.body.isEmpty }
    private func move(_ id: UUID) { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { frameID = id } }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    if !draft.photos.isEmpty {
                        contactPrint(height: expanded ? min(365, geometry.size.height * 0.46) : min(168, max(106, geometry.size.height * 0.36)))
                    }
                    VStack(alignment: .leading, spacing: draft.photos.isEmpty ? 8 : 4) {
                        if !draft.isPublished {
                            Button { perform(.editText) } label: {
                                caption.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hasText ? "Edit Post text" : "Add Post text")
                        } else if hasText { caption }
                        attachments
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, draft.photos.isEmpty ? 8 : 10)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(paper.ignoresSafeArea())
        .foregroundStyle(ink)
        .environment(\.colorScheme, .light)
        .onChange(of: photoIDs) { old, new in
            if new.count > old.count, let added = new.last, !old.contains(added) { move(added) }
            else if let frameID, !new.contains(frameID) { self.frameID = new.first }
        }
    }

    private var heading: some View {
        HStack(spacing: 7) {
            Image(systemName: "film.stack")
                .font(.system(size: 15, weight: .medium))
                .accessibilityHidden(true)
            Text("Photo roll")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Spacer()
            Button { perform(.publication) } label: {
                HStack(spacing: 5) {
                    if draft.isPublished { Image(systemName: "checkmark").font(.caption.weight(.semibold)) }
                    Text(draft.isPublished ? "Published" : "Publish").font(.subheadline.weight(.medium))
                    if !draft.isPublished { Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)) }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .foregroundStyle(ink.opacity(draft.isPublished ? 0.62 : 1))
            .buttonStyle(.plain)
            .disabled(!draft.isPublished && !draft.canPublish)
            .opacity(!draft.isPublished && !draft.canPublish ? 0.35 : 1)
            .accessibilityLabel(draft.isPublished ? "Published" : "Publish")
            .accessibilityIdentifier("post-matrix.publication")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
    }

    private func contactPrint(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let current = active {
                TabView(selection: Binding(get: { active ?? current }, set: { frameID = $0 })) {
                    ForEach(draft.photos) { photo in
                        Button { perform(.viewPhoto(photo.id)) } label: {
                            GeometryReader { geo in
                                PostLabPhoto(photo: photo)
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open photo \((photoIDs.firstIndex(of: photo.id) ?? 0) + 1)")
                        .tag(photo.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: height)
                .accessibilityIdentifier("post-matrix.roll.frames")
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("FRAME").font(.system(size: 7, weight: .medium, design: .monospaced)).tracking(1)
                        .foregroundStyle(Color.white.opacity(0.62))
                    let number = active.flatMap { photoIDs.firstIndex(of: $0) }.map { $0 + 1 } ?? 1
                    Text(String(format: "%02d", number))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(signal)
                        .contentTransition(.numericText())
                }
                .frame(width: 33, alignment: .leading)
                .accessibilityElement(children: .combine)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(draft.photos) { photo in
                                let isActive = active == photo.id
                                Button { move(photo.id) } label: {
                                    PostLabPhoto(photo: photo)
                                        .frame(width: 34, height: 24)
                                        .clipShape(RoundedRectangle(cornerRadius: 2))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 2)
                                                .strokeBorder(isActive ? signal : Color.white.opacity(0.24),
                                                              lineWidth: isActive ? 2 : 0.5)
                                        }
                                        .frame(width: 36, height: 38)
                                        .contentShape(Rectangle())
                                }
                                .id(photo.id).buttonStyle(.plain)
                                .accessibilityLabel("Show frame \((photoIDs.firstIndex(of: photo.id) ?? 0) + 1)")
                                .accessibilityAddTraits(isActive ? [.isSelected] : [])
                            }
                            if !draft.isPublished && draft.photos.count < 9 {
                                Button { perform(.addPhoto) } label: {
                                    Image(systemName: "plus")
                                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                                        .frame(width: 34, height: 24)
                                        .overlay { RoundedRectangle(cornerRadius: 2)
                                            .strokeBorder(.white.opacity(0.36), lineWidth: 0.7) }
                                        .frame(width: 36, height: 38).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityLabel("Add photo")
                                .accessibilityIdentifier("post-matrix.add-photo")
                            }
                        }
                    }
                    .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onChange(of: active) { _, value in
                        if let value {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                proxy.scrollTo(value, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(height: 38)
            .padding(.horizontal, 12)
        }
        .background(film)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !draft.title.isEmpty {
                Text(draft.title)
                    .font(.system(size: draft.photos.isEmpty ? 25 : 18, weight: .semibold, design: .serif))
                    .lineLimit(expanded ? nil : 2)
            }
            if !draft.body.isEmpty {
                Text(draft.body).font(.subheadline)
                    .foregroundStyle(ink.opacity(0.74))
                    .lineLimit(expanded ? nil : 2)
            } else if !hasText && !draft.isPublished {
                Text(draft.photos.isEmpty ? "Write a note…" : "Write a caption…")
                    .font(.subheadline).foregroundStyle(ink.opacity(0.52))
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var attachments: some View {
        if !draft.bubble.isEmpty || !draft.isPublished {
            HStack(spacing: 12) {
                if !draft.bubble.isEmpty {
                    Button { perform(.replayBubble) } label: {
                        PostLabBubbleGlyph(stops: draft.bubble)
                            .frame(minHeight: 42).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Open Bubble, \(draft.bubble.count) memories")
                    .accessibilityIdentifier("post-matrix.open-bubble")
                    if !draft.isPublished {
                        Button { perform(.editBubble) } label: {
                            Image(systemName: "pencil").frame(width: 30, height: 42)
                        }.accessibilityLabel("Edit Bubble")
                    }
                } else if !draft.isPublished {
                    Button { perform(.editBubble) } label: { Label("Bubble", systemImage: "plus.bubble") }
                        .accessibilityLabel("Add Bubble")
                }
                if draft.photos.isEmpty && !draft.isPublished {
                    Button { perform(.addPhoto) } label: { Label("Photo", systemImage: "photo.badge.plus") }
                        .accessibilityLabel("Add photo")
                        .accessibilityIdentifier("post-matrix.add-photo")
                }
            }
            .frame(minHeight: 34)
            .font(.footnote).foregroundStyle(ink.opacity(0.64))
            .buttonStyle(.plain)
        }
    }
}
#endif
