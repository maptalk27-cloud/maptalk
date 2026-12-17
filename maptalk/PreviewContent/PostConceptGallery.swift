#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// Drafts keep a caption entry above the album; published Posts show only authored text.
struct PostConceptGallery: View {
    @Binding var draft: PostMatrixDraft
    @Binding var expanded: Bool
    let design: PostMatrixDesign
    let canPlayCover: Bool
    var albumDrag: PostAlbumDragActions? = nil
    let perform: (PostLabAction) -> Void
    private enum Field { case title, body }
    @FocusState private var focus: Field?
    @State private var wantsBodyFocus = false
    @State private var showsComments = false

    private let gap: CGFloat = 3
    private let textInset: CGFloat = 16
    private var fitPreview: Bool { design.usesFit }
    private var publishedAlbumCover: PostMatrixPhoto? {
        design == .inlineAlbum && draft.isPublished && draft.photos.count == 1 ? draft.photos.first : nil
    }
    private var publishedPair: Bool {
        design == .inlineAlbum && draft.isPublished && draft.photos.count == 2
    }
    private var publishedTrio: Bool {
        design == .inlineAlbum && draft.isPublished && draft.photos.count == 3
    }
    private var inlineAdd: Bool { design == .inlineAlbum && !draft.isPublished && draft.photos.count < 9 }
    private var appendAddTile: Bool {
        let visible = min(6, draft.photos.count)
        return inlineAdd && (expanded || visible == 0 || !visible.isMultiple(of: 3))
    }
    private var galleryInset: CGFloat { draft.photos.count == 1 && design != .inlineAlbum && !(fitPreview && !expanded) ? 8 : textInset }
    private var hasTitle: Bool { !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasBody: Bool { !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var publishedTextNote: Bool {
        design == .inlineAlbum && draft.isPublished && draft.photos.isEmpty && hasBody
    }

    var body: some View {
        Group {
            if let cover = publishedAlbumCover {
                publishedPhotoCard(cover)
            } else {
                album
            }
        }
        .onChange(of: expanded) { _, isLarge in
            if !isLarge { wantsBodyFocus = false; focus = nil }
        }
        .sheet(isPresented: $showsComments) { PostGalleryComments(draft: $draft) }
    }

    private var album: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 0) {
                header
                if design == .inlineAlbum && !draft.isPublished {
                    PostAlbumNotebookContent(count: draft.photos.count, editing: true, expanded: expanded, text: draft.body) {
                        caption
                    } grid: { n, side, append in
                        albumGrid(count: n, columns: 3, size: .init(width: side, height: side),
                                  gridWidth: side * 3 + 2 * gap, append: append)
                    } footer: {
                        attachmentControls
                    }
                } else if publishedTextNote {
                    GeometryReader { space in
                        if expanded {
                            ScrollView {
                                caption.padding(.vertical, 8)
                                    .frame(minHeight: space.size.height, alignment: .leading)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        } else {
                            caption.padding(.vertical, 8)
                                .frame(width: space.size.width, height: space.size.height, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, textInset)
                } else if !expanded && design == .inlineAlbum {
                    PostAlbumCompactBody(count: draft.photos.count, editing: false, hasBody: hasBody) {
                        caption
                    } grid: { n, side, append in
                        albumGrid(count: n, columns: 3, size: .init(width: side, height: side),
                                  gridWidth: side * 3 + 2 * gap, append: append)
                    } tile: { i in
                        tile(i, photo: draft.photos[i], extra: 0)
                    }
                    .padding(.horizontal, textInset)
                } else if !expanded && draft.photos.isEmpty {
                    // A finite text area lets SwiftUI truncate on the last line that fits.
                    GeometryReader { space in
                        VStack(alignment: .leading, spacing: 8) {
                            caption
                            if inlineAdd { emptyAlbumAdd(width: space.size.width - 2 * textInset) }
                        }
                        .padding(.horizontal, textInset)
                        .padding(.bottom, 8)
                        .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
                    }
                } else if fitPreview && !expanded {
                    caption
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, textInset)
                    GeometryReader { space in
                        if let fit = PostGallerySheetFit.resolve(
                            in: space.size, count: min(6, draft.photos.count) + (appendAddTile ? 1 : 0), gap: gap,
                            original: draft.photos.count == 1 ? draft.photos.first?.image?.size : nil,
                            preferFullRows: appendAddTile
                        ) {
                            albumGrid(count: min(6, draft.photos.count), columns: fit.columns,
                                      size: fit.tile, gridWidth: fit.width)
                                .frame(width: space.size.width, height: space.size.height,
                                       alignment: inlineAdd ? .topLeading : .center)
                        }
                    }
                    .padding(.horizontal, textInset)
                    .padding(.top, 8)
                    .padding(.bottom, 5)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            caption
                                .padding(.horizontal, textInset)
                                .padding(.top, expanded ? 3 : 0)
                                .padding(.bottom, draft.photos.isEmpty ? 0 : 11)
                            if !draft.photos.isEmpty {
                                gallery(width: max(1, geometry.size.width - galleryInset * 2))
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.horizontal, galleryInset)
                            } else if inlineAdd {
                                emptyAlbumAdd(width: geometry.size.width - 2 * textInset)
                                    .padding(.horizontal, textInset).padding(.top, 8)
                            }
                            if expanded { attachmentRow }
                        }
                        .padding(.bottom, expanded ? 4 : 0)
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)
                }
                if (design != .inlineAlbum || draft.isPublished) && (!expanded || publishedTextNote) {
                    // Reclaim the former 9 pt inset and up to 3 pt of the sheet's bottom safe area.
                    attachmentRow.padding(.bottom, -min(3, geometry.safeAreaInsets.bottom))
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
    }
}

struct PostGalleryComments: View {
    @Binding var draft: PostMatrixDraft
    @Environment(\.dismiss) private var dismiss
    @State private var newComment = ""

    var body: some View {
        NavigationStack {
            Group {
                if draft.previewComments.isEmpty {
                    Text("No comments yet").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(Array(draft.previewComments.enumerated()), id: \.offset) { _, comment in
                        Text(comment)
                    }.listStyle(.plain)
                }
            }
            .navigationTitle("Comments").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    TextField("Add a comment…", text: $newComment, axis: .vertical)
                        .lineLimit(1...3)
                    Button("Send", systemImage: "arrow.up.circle.fill") {
                        let text = newComment.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard draft.isPublished, !text.isEmpty else { return }
                        draft.previewComments.append(text)
                        newComment = ""
                    }
                    .font(.title2).labelStyle(.iconOnly)
                    .disabled(newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .frame(minWidth: 44, minHeight: 44)
                }.padding(.horizontal)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

struct PostGalleryEngagement: View {
    @Binding var draft: PostMatrixDraft
    var onDark = false
    let onComments: () -> Void

    var body: some View {
        let tint = (onDark ? Color.white : Color.primary).opacity(0.75)
        HStack(spacing: 4) {
            metric(draft.previewLiked ? "heart.fill" : "heart", count: draft.previewLiked ? 1 : 0,
                   label: draft.previewLiked ? "Unlike" : "Like", tint: draft.previewLiked ? .pink : tint) {
                draft.previewLiked.toggle()
            }
            metric("bubble.right", count: draft.previewComments.count, label: "Comments", tint: tint,
                   action: onComments)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func metric(_ symbol: String, count: Int, label: String,
                        tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 19, weight: .regular))
                Text("\(count)").font(.system(size: 13, weight: .medium)).monospacedDigit()
            }
            .foregroundStyle(tint)
            .frame(minWidth: 56, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(Text("\(count)"))
    }

}

extension PostConceptGallery {
    private func publishedPhotoCard(_ photo: PostMatrixPhoto) -> some View {
        GeometryReader { space in
            ZStack {
                Group {
                    if let movie = photo.movie {
                        Button { perform(.viewPhoto(photo.id)) } label: {
                            Color.black.overlay {
                                PostLabMovieSurface(movie: movie, inline: true, playing: canPlayCover && !showsComments)
                                    .id(movie.url).allowsHitTesting(false)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Open video")
                        .accessibilityIdentifier("post-matrix.gallery.video.0")
                    } else {
                        tile(0, photo: photo, extra: 0)
                    }
                }
                .ignoresSafeArea(.container)

                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        header
                        if hasBody {
                            let text = Text(verbatim: draft.body)
                                .font(.body).lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("post-matrix.gallery.body")
                            if expanded {
                                let limit = space.size.height * 0.5
                                ViewThatFits(in: .vertical) {
                                    text.fixedSize(horizontal: false, vertical: true)
                                    ScrollView { text }.frame(height: limit)
                                }
                                .frame(maxHeight: limit, alignment: .top)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, textInset)
                            } else {
                                text.lineLimit(2).padding(.horizontal, textInset)
                            }
                        }
                    }
                    .padding(.bottom, 32)
                    .background {
                        LinearGradient(stops: [
                            .init(color: .black.opacity(0.72), location: 0),
                            .init(color: .black.opacity(0.54), location: 0.62),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(.container, edges: .top).allowsHitTesting(false)
                    }
                    Spacer(minLength: 0)
                    attachmentRow
                        .padding(.bottom, -min(3, space.safeAreaInsets.bottom))
                        .padding(.top, 26)
                        .background {
                            LinearGradient(colors: [.clear, .black.opacity(0.68)],
                                           startPoint: .top, endPoint: .bottom)
                                .ignoresSafeArea(.container, edges: .bottom).allowsHitTesting(false)
                        }
                }
            }
            .environment(\.colorScheme, .dark)
        }
    }


    private var attachmentControls: some View {
        HStack(spacing: 4) {
            bubble
            Spacer(minLength: 4)
            if draft.isPublished {
                PostGalleryEngagement(draft: $draft) { showsComments = true }
            }
        }
    }

    private var attachmentRow: some View {
        attachmentControls
        .frame(minHeight: 44)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, draft.photos.isEmpty ? textInset : galleryInset)
        .padding(.top, 3)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Group {
                if !draft.isPublished {
                    TextField("Title", text: $draft.title)
                        .textFieldStyle(.plain).focused($focus, equals: .title)
                        .submitLabel(.done).onSubmit { focus = nil }
                        .accessibilityLabel("Title").accessibilityIdentifier("post-matrix.gallery.title.input")
                } else {
                    HStack(spacing: 9) {
                        Image("MeTabAvatar")
                            .resizable().scaledToFill()
                            .frame(width: 38, height: 38)
                            .clipShape(Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            if hasTitle {
                                Text(draft.title)
                                    .lineLimit(expanded ? nil : 1)
                                    .accessibilityIdentifier("post-matrix.title")
                            }
                            Text(verbatim: "@\(PreviewData.currentUser.handle)")
                                .font(hasTitle ? .caption : .headline)
                                .foregroundStyle(hasTitle ? Color.secondary : Color.primary)
                                .lineLimit(1)
                                .accessibilityIdentifier("post-matrix.gallery.author")
                        }
                    }
                }
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            if !draft.isPublished && draft.photos.count < 9 && !inlineAdd {
                Button { perform(.pickGalleryPhotos) } label: {
                    Group {
                        if !fitPreview && draft.photos.isEmpty {
                            Label("Add photos", systemImage: "plus")
                        } else {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 19, weight: .medium))
                        }
                    }
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add photos")
                .accessibilityIdentifier("post-matrix.gallery.add")
            }
            Button { focus = nil; perform(.publication) } label: {
                HStack(spacing: 4) {
                    Text(draft.isPublished ? "Published" : "Publish")
                    Image(systemName: draft.isPublished ? "chevron.down" : "arrow.up.right")
                        .font(.caption2)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(draft.isPublished ? Color.secondary : .primary)
                .frame(minWidth: 72, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!draft.isPublished && !draft.canPublish)
            .opacity(draft.isPublished || draft.canPublish ? 1 : 0.36)
            .accessibilityIdentifier("post-matrix.publication")
            .accessibilityLabel(draft.isPublished ? "Published" : "Publish")
        }
        .padding(.horizontal, textInset)
        .padding(.top, 8)
        .padding(.bottom, expanded ? 2 : 0)
    }

    /// Size the prints from the album width. A short sheet shows fewer rows;
    /// neither a long caption nor a short detent should squash a photograph.
    @ViewBuilder private func gallery(width: CGFloat) -> some View {
        let count = expanded ? draft.photos.count : min(6, draft.photos.count)
        let columns = design == .inlineAlbum ? (publishedPair ? 2 : 3) : max(1, min(count + (appendAddTile ? 1 : 0), 3))
        let size = photoSize(width: width, columns: columns)
        if publishedTrio {
            publishedTrioGrid.frame(width: width)
        } else {
            albumGrid(count: count, columns: columns, size: size, gridWidth: columns == 1 ? size.width : width)
        }
    }

    private var publishedTrioGrid: some View {
        PostRefinedPhotoLayout(prefersLargerTrioArea: !expanded) {
            ForEach(Array(draft.photos.enumerated()), id: \.element.id) { index, photo in
                tile(index, photo: photo, extra: 0)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }

    @ViewBuilder private func albumGrid(count: Int, columns: Int, size: CGSize, gridWidth: CGFloat,
                                        append: Bool? = nil) -> some View {
        let appends = append ?? appendAddTile
        let rows = (count + (appends ? 1 : 0) + columns - 1) / columns
        let extra = draft.photos.count - count
        Group {
            if !draft.isPublished {
                PostGalleryDraftGrid(items: Binding(get: { draft.photos.map(PostAlbumGridItem.sample) }, set: { ordered in
                    draft.photos = ordered.compactMap { if case .sample(let photo) = $0 { return photo }; return nil }
                }), isPublished: draft.isPublished, tileSize: size, columns: columns, gap: gap,
                                     visibleCount: count, albumDrag: albumDrag) { action in
                    switch action {
                    case .viewPhoto(let id): perform(.viewPhoto(id))
                    case .replaceGalleryPhoto(let id): perform(.replaceGalleryPhoto(id))
                    case .removeGalleryPhoto(let id): perform(.removeGalleryPhoto(id))
                    }
                }
                    .id(albumDrag != nil)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 1), spacing: gap), count: columns),
                          alignment: .leading, spacing: gap) {
                    ForEach(Array(draft.photos.prefix(count).enumerated()), id: \.element.id) { index, photo in
                        tile(index, photo: photo, extra: index == count - 1 ? extra : 0).frame(height: size.height)
                    }
                }
            }
        }
        .frame(width: gridWidth,
               height: CGFloat(rows) * size.height + CGFloat(max(0, rows - 1)) * gap)
        .overlay(alignment: .topLeading) {
            if appends {
                addPhotoTile(size)
                    .offset(x: CGFloat(count % columns) * (size.width + gap),
                            y: CGFloat(count / columns) * (size.height + gap))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if extra > 0 {
                Text("+\(extra)")
                    .font(.title2.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: size.width, height: size.height)
                    .background(.black.opacity(0.35))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            // Keep a full row intact and leave any centered overflow count readable.
            if inlineAdd && !appends {
                Button { perform(.pickGalleryPhotos) } label: {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 30, height: 30).background(.regularMaterial, in: .circle)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Add photos").accessibilityIdentifier("post-matrix.gallery.add")
            }
        }
    }

    private func emptyAlbumAdd(width: CGFloat) -> some View {
        let side = max(1, (width - 2 * gap) / 3)
        return addPhotoTile(CGSize(width: side, height: side))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func addPhotoTile(_ size: CGSize) -> some View {
        Button { perform(.pickGalleryPhotos) } label: {
            Image(systemName: "plus")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: size.width, height: size.height)
                .background(Color(uiColor: .secondarySystemBackground))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Add photos").accessibilityIdentifier("post-matrix.gallery.add")
    }

    private func photoSize(width: CGFloat, columns: Int) -> CGSize {
        if columns == 1, let first = draft.photos.first {
            let natural = first.image?.size ?? CGSize(width: 4, height: 3)
            let ratio = max(1, natural.width) / max(1, natural.height)
            let height = min(width / ratio, width * 1.15)
            return CGSize(width: min(width, height * ratio), height: height)
        }
        let side = max(1, (width - CGFloat(columns - 1) * gap) / CGFloat(columns))
        return CGSize(width: side, height: side)
    }

    private func tile(_ index: Int, photo: PostMatrixPhoto, extra: Int) -> some View {
        return Button { perform(.viewPhoto(photo.id)) } label: {
            PostLabPhoto(photo: photo)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View \(photo.movie == nil ? "photo" : "video") \(index + 1) of \(draft.photos.count)" + (extra > 0 ? ", +\(extra)" : ""))
        .accessibilityIdentifier("post-matrix.gallery.photo.\(index)")
    }

    @ViewBuilder private var caption: some View {
        Group {
            if draft.isPublished && !hasBody {
                // Preserve the editable caption's one-line footprint without exposing a prompt.
                Text("Write something…").lineLimit(1).hidden().accessibilityHidden(true)
            } else if draft.isPublished {
                Text(draft.body)
                    .accessibilityIdentifier("post-matrix.gallery.body")
            } else if expanded {
                TextField("Write something…", text: $draft.body, axis: .vertical)
                    .textFieldStyle(.plain).focused($focus, equals: .body)
                    .accessibilityLabel("Post text").accessibilityIdentifier("post-matrix.gallery.body.input")
                    .onAppear {
                        guard wantsBodyFocus else { return }
                        wantsBodyFocus = false
                        focus = .body
                    }
            } else {
                Button {
                    wantsBodyFocus = true
                    expanded = true
                } label: {
                    Text(verbatim: hasBody ? draft.body : "Write something…")
                        .foregroundStyle(hasBody ? Color.primary.opacity(0.89) : Color(uiColor: .placeholderText))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Expand to edit")
                .accessibilityIdentifier("post-matrix.gallery.body.preview")
            }
        }
        .font(.body).foregroundStyle(Color.primary.opacity(0.89))
        .lineSpacing(publishedTextNote ? 4 : 2)
        .lineLimit(expanded || draft.photos.isEmpty || design == .inlineAlbum ? nil : 2)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder private var bubble: some View {
        if !draft.bubble.isEmpty {
            HStack(spacing: 0) {
                Button { perform(.replayBubble) } label: {
                    PostLabBubbleGlyph(stops: draft.bubble)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Open Bubble, \(draft.bubble.count) places")
                if !draft.isPublished {
                    Button { perform(.editBubble) } label: {
                        Image(systemName: "pencil").font(.footnote)
                            .foregroundStyle(.secondary).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Edit Bubble")
                }
            }.buttonStyle(.plain)
        } else if !draft.isPublished {
            Button { perform(.editBubble) } label: {
                Label("Bubble", systemImage: "plus").font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary).frame(minHeight: 44)
            }
            .buttonStyle(.plain).accessibilityLabel("Add Bubble")
        }
    }
}
#endif
