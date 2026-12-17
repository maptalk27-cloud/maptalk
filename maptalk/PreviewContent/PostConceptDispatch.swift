#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// C: a note to read, not a form. Writing and inserting share one small dock;
/// the note, contact prints, and enclosed map stay at the same top origin.
struct PostConceptDispatch: View {
    @Binding var draft: PostMatrixDraft
    let expanded: Bool
    let perform: (PostLabAction) -> Void
    @Environment(\.colorScheme) private var scheme

    private var ink: Color { scheme == .dark ? .white : Color(red: 0.12, green: 0.16, blue: 0.15) }
    private var paper: Color {
        scheme == .dark ? Color(red: 0.09, green: 0.11, blue: 0.10) : Color(red: 0.986, green: 0.981, blue: 0.965)
    }
    private var hasTitle: Bool { !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasBody: Bool { !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "paperplane")
                    .font(.footnote.weight(.medium)).accessibilityHidden(true)
                Text("FROM YOU").font(.caption2.weight(.semibold)).tracking(1.25)
                Spacer()
                Button {
                    perform(.publication)
                } label: {
                    Label(draft.isPublished ? "Published" : "Publish",
                          systemImage: draft.isPublished ? "checkmark" : "arrow.up.right")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(draft.isPublished ? ink.opacity(0.65) : ink)
                .disabled(!draft.isPublished && !draft.canPublish)
                .opacity(draft.isPublished || draft.canPublish ? 1 : 0.35)
                .accessibilityLabel(draft.isPublished ? "Published" : "Publish")
                .accessibilityIdentifier("post-matrix.publication")
            }
            .foregroundStyle(ink.opacity(0.69))

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if hasTitle {
                        Text(draft.title)
                            .font(.system(expanded ? .largeTitle : .title, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("post-matrix.title")
                    }
                    if hasBody {
                        Text(draft.body)
                            .font(.system(.body, design: .serif)).lineSpacing(3)
                            .padding(.top, hasTitle ? 4 : 0)
                    }
                    if !draft.canPublish {
                        Text("A little note for later.")
                            .font(.system(.title2, design: .serif).italic())
                            .foregroundStyle(ink.opacity(0.48))
                            .padding(.top, 5)
                    }
                    if !draft.photos.isEmpty { prints.padding(.top, hasTitle || hasBody ? 12 : 3) }
                    if !draft.bubble.isEmpty {
                        Button { perform(.replayBubble) } label: {
                            HStack(spacing: 8) {
                                PostLabBubbleGlyph(stops: draft.bubble)
                                Text("Enclosed map").font(.footnote.weight(.medium))
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Bubble, \(draft.bubble.count) places")
                        .accessibilityIdentifier("post-matrix.replay-bubble")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollIndicators(.hidden)
            if !draft.isPublished { composeDock }
        }
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 9)
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(paper.ignoresSafeArea())
    }

    private var prints: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(Array(draft.photos.enumerated()), id: \.element.id) { index, photo in
                    Button { perform(.viewPhoto(photo.id)) } label: {
                        PostLabPhoto(photo: photo)
                            .frame(width: expanded ? 120 : 91, height: expanded ? 93 : 69)
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Photo \(index + 1) of \(draft.photos.count)")
                }
            }
            .padding(4)
            .background(ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 4))
        }
        .scrollIndicators(.hidden)
    }

    private var composeDock: some View {
        HStack(spacing: 0) {
            Button { perform(.editText) } label: {
                Label(hasTitle || hasBody ? "Edit note…" : "Write a note…", systemImage: "pencil.line")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.leading, 14)
                    .contentShape(Rectangle())
            }
            Menu {
                Button("Add photo", systemImage: "photo.on.rectangle") { perform(.addPhoto) }
                    .disabled(draft.photos.count >= 9)
                Button(draft.bubble.isEmpty ? "Add Bubble" : "Edit Bubble", systemImage: "mappin.and.ellipse") {
                    perform(.editBubble)
                }
            } label: {
                Image(systemName: "paperclip").frame(width: 48, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Attachments")
        }
        .font(.subheadline).foregroundStyle(ink.opacity(0.74)).buttonStyle(.plain)
        .background(ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
    }
}
#endif
