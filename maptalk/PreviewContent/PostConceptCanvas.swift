#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

enum PostLabAction: Hashable, Identifiable {
    case publication, addPhoto, pickGalleryPhotos, viewPhoto(UUID), editBubble, replayBubble, editText
    case replaceGalleryPhoto(UUID), removeGalleryPhoto(UUID)
    var id: Self { self }
}

/// Shared operations only. Each experiment supplies its own layout, edit affordances
/// and reading interaction. Nothing is connected to the production notebook or backend.
struct PostConceptCanvas: View {
    let design: PostMatrixDesign
    @Binding var draft: PostMatrixDraft
    @Binding var expanded: Bool
    @State private var presented: PostLabAction?
    @State private var galleryViewer: PostMatrixPhoto?
    @State private var confirmsWithdrawal = false
    @State private var choosesSource = false
    @State private var choosesPhotos = false
    @State private var replacementTarget: UUID?
    @State private var removalTarget: UUID?
    @State private var picks: [PhotosPickerItem] = []
    @State private var failedImport = false
    @State private var albumZone = PostAlbumDropZone()
    @State private var liftedMedia: UUID?
    @State private var lastRemoval: RemovedMedia?

    private struct RemovedMedia {
        let photo: PostMatrixPhoto
        let index: Int
    }

    private var albumDrag: PostAlbumDragActions? {
        guard design == .inlineAlbum, !draft.isPublished else { return nil }
        return PostAlbumDragActions(zone: albumZone, lift: { liftedMedia = $0 }, remove: removeAlbumMedia)
    }

    @ViewBuilder private var designCard: some View {
        Group {
            switch design {
            case .page: PostConceptPaper(draft: $draft, expanded: expanded, perform: perform)
            case .roll: PostConceptRoll(draft: $draft, expanded: expanded, perform: perform)
            case .dispatch: PostConceptDispatch(draft: $draft, expanded: expanded, perform: perform)
            case .gallery, .fit, .inlineAlbum:
                PostConceptGallery(draft: $draft, expanded: $expanded, design: design,
                                   canPlayCover: galleryViewer == nil && presented == nil && !confirmsWithdrawal,
                                   albumDrag: albumDrag,
                                   perform: perform)
            }
        }
    }

    private var interactiveCard: some View {
        designCard
        .disabled(!picks.isEmpty)
        .overlay(alignment: .bottom) {
            if design == .inlineAlbum, !draft.isPublished {
                if liftedMedia != nil {
                    PostAlbumRemoveTarget(zone: albumZone)
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .padding(.horizontal, 14).padding(.bottom, 3)
                        .allowsHitTesting(false)
                } else if lastRemoval != nil {
                    HStack(spacing: 12) {
                        Text("Removed from Post").font(.footnote)
                        Button("Undo", action: undoAlbumRemoval)
                            .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                            .accessibilityIdentifier("post-matrix.gallery.undo-remove")
                    }
                    .padding(.horizontal, 14).background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 12)
                }
            }
        }
        .task(id: lastRemoval?.photo.id) {
            guard let id = lastRemoval?.photo.id else { return }
            try? await Task.sleep(for: .seconds(7))
            if !Task.isCancelled, lastRemoval?.photo.id == id { lastRemoval = nil }
        }
        .onChange(of: design) { _, _ in liftedMedia = nil; lastRemoval = nil }
        .onChange(of: draft.isPublished) { _, _ in liftedMedia = nil; lastRemoval = nil }
        .onChange(of: draft.photos.count) { _, count in
            if count >= 9 { lastRemoval = nil }
        }
    }

    private var cardWithPrompts: some View {
        interactiveCard
        .overlay(alignment: .top) {
            if !picks.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(replacementTarget == nil ? "Adding photos…" : "Replacing photo…").font(.caption)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.regularMaterial, in: .capsule)
                .accessibilityElement(children: .combine)
            }
        }
        .confirmationDialog("Withdraw this sample?", isPresented: $confirmsWithdrawal, titleVisibility: .visible) {
            Button("Unpublish") { draft.isPublished = false }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Add a photo", isPresented: $choosesSource, titleVisibility: .visible) {
            Button("Photo library") { openPhotoPicker() }
            Button("Use a sample photo") {
                guard !draft.isPublished, draft.photos.count < 9 else { return }
                draft.photos.append(.init(asset: draft.photos.last?.asset == "lake" ? "beach" : "lake"))
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this photo from the Post?", isPresented: Binding(
            get: { removalTarget != nil },
            set: { if !$0 { removalTarget = nil } }
        ), titleVisibility: .visible, presenting: removalTarget) { id in
            Button("Remove photo", role: .destructive) {
                guard canEditGalleryPhoto(id) else { return }
                draft.photos.removeAll { $0.id == id }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Your original photo won’t be deleted.")
        }
    }

    private var mediaImporter: some View {
        cardWithPrompts
        .photosPicker(isPresented: $choosesPhotos, selection: $picks,
                      maxSelectionCount: replacementTarget == nil ? max(1, 9 - draft.photos.count) : 1,
                      selectionBehavior: .ordered, matching: design == .inlineAlbum ? .any(of: [.images, .videos]) : .images)
        .task(id: picks) {
            let batch = picks
            guard !batch.isEmpty else { return }
            defer {
                if picks == batch {
                    picks = []
                    replacementTarget = nil
                }
            }
            if let id = replacementTarget, let item = batch.first {
                guard design.usesGallery, !draft.isPublished else { return }
                guard let replacement = await Self.studioMedia(item, id: id, allowsVideo: design == .inlineAlbum) else {
                    if !Task.isCancelled { failedImport = true }
                    return
                }
                guard !Task.isCancelled, !draft.isPublished, replacementTarget == id, picks == batch,
                      let index = draft.photos.firstIndex(where: { $0.id == id }) else { return }
                draft.photos[index] = replacement
                return
            }
            var imported: [PostMatrixPhoto] = []
            var hadFailure = false
            for item in batch.prefix(max(0, 9 - draft.photos.count)) {
                guard !Task.isCancelled, !draft.isPublished, draft.photos.count < 9 else { return }
                guard let media = await Self.studioMedia(item, allowsVideo: design == .inlineAlbum) else {
                    hadFailure = true
                    continue
                }
                imported.append(media)
            }
            guard !Task.isCancelled, !draft.isPublished, picks == batch else { return }
            // Insert the ordered selection in one layout pass, not one jump per thumbnail.
            draft.photos.append(contentsOf: imported.prefix(max(0, 9 - draft.photos.count)))
            failedImport = hadFailure
        }
        .alert("This item couldn’t be opened.", isPresented: $failedImport) { Button("OK") {} }
    }

    var body: some View {
        mediaImporter
        .fullScreenCover(item: $galleryViewer) { photo in
            PostMatrixPhotoViewer(draft: $draft, initial: photo.id, allowsReplacement: true,
                                  allowsVideo: design == .inlineAlbum,
                                  showsPostActions: design == .gallery || design == .fit,
                                  onRemoveFromAlbum: albumDrag?.remove)
        }
        .sheet(item: $presented) { action in
            switch action {
            case let .viewPhoto(id): PostMatrixPhotoViewer(draft: $draft, initial: id)
            case .replayBubble: PostMatrixBubbleMap(stops: draft.bubble)
            case .editText:
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            TextField("Title", text: $draft.title, axis: .vertical).font(.title2.weight(.medium))
                            TextField("Write something…", text: $draft.body, axis: .vertical).font(.body)
                        }
                        .textFieldStyle(.plain).padding(22)
                    }
                    .navigationTitle("Edit note").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = nil } } }
                }
                .presentationDetents([.medium, .large])
            case .editBubble:
                NavigationStack {
                    List(PostMatrixStop.samples) { stop in
                        Button {
                            if draft.bubble.contains(stop) { draft.bubble.removeAll { $0.id == stop.id } }
                            else { draft.bubble.append(stop) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: stop.symbol).foregroundStyle(stop.tint).frame(width: 24)
                                Text(stop.name)
                                Spacer()
                                if draft.bubble.contains(stop) { Image(systemName: "checkmark") }
                            }.foregroundStyle(.primary)
                        }.accessibilityAddTraits(draft.bubble.contains(stop) ? .isSelected : [])
                    }
                    .navigationTitle("Bubble").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = nil } } }
                }
                .presentationDetents([.medium, .large])
            case .publication, .addPhoto, .pickGalleryPhotos, .replaceGalleryPhoto, .removeGalleryPhoto: EmptyView()
            }
        }
    }

    private func perform(_ action: PostLabAction) {
        switch action {
        case .publication:
            if draft.isPublished { confirmsWithdrawal = true }
            else if draft.canPublish && picks.isEmpty { draft.isPublished = true }
        case .replayBubble: if !draft.bubble.isEmpty { presented = action }
        case .viewPhoto(let id):
            guard let photo = draft.photos.first(where: { $0.id == id }) else { return }
            if design.usesGallery { galleryViewer = photo } else { presented = action }
        case .editText, .editBubble: if !draft.isPublished { presented = action }
        case .addPhoto: if !draft.isPublished && draft.photos.count < 9 { choosesSource = true }
        case .pickGalleryPhotos:
            if !draft.isPublished && draft.photos.count < 9 && picks.isEmpty { openPhotoPicker() }
        case let .replaceGalleryPhoto(id):
            if canEditGalleryPhoto(id) { openPhotoPicker(replacing: id) }
        case let .removeGalleryPhoto(id):
            if canEditGalleryPhoto(id) { removalTarget = id }
        }
    }

    private func openPhotoPicker(replacing id: UUID? = nil) {
        replacementTarget = id
        choosesPhotos = true
    }

    private func canEditGalleryPhoto(_ id: UUID) -> Bool {
        design.usesGallery && !draft.isPublished && picks.isEmpty && draft.photos.contains { $0.id == id }
    }

    private func removeAlbumMedia(_ id: UUID) {
        guard design == .inlineAlbum, canEditGalleryPhoto(id),
              let index = draft.photos.firstIndex(where: { $0.id == id }) else { return }
        let photo = draft.photos.remove(at: index)
        liftedMedia = nil
        lastRemoval = RemovedMedia(photo: photo, index: index)
    }

    private func undoAlbumRemoval() {
        guard design == .inlineAlbum, !draft.isPublished, draft.photos.count < 9,
              let removed = lastRemoval, !draft.photos.contains(where: { $0.id == removed.photo.id }) else { return }
        draft.photos.insert(removed.photo, at: min(removed.index, draft.photos.count))
        lastRemoval = nil
    }

    static func studioMedia(_ item: PhotosPickerItem, id: UUID = UUID(), allowsVideo: Bool) async -> PostMatrixPhoto? {
        if allowsVideo, item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let file = try? await MapEditablePostMediaImport.load(item) else { return nil }
            guard let url = file.videoURL else {
                await MapEditablePostMediaImport.discardUnaccepted(file, retainingIn: nil)
                return nil
            }
            let movie = PostMatrixMovie(url: url, imported: file)
            await movie.loadThumbnail()
            return .init(id: id, movie: movie)
        }
        guard let bytes = try? await item.loadTransferable(type: Data.self),
              let photo = await previewJPEG(bytes) else { return nil }
        return .init(id: id, data: photo)
    }

    nonisolated static func previewJPEG(_ data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1400
                  ] as CFDictionary) else { return nil as Data? }
            return UIImage(cgImage: image).jpegData(compressionQuality: 0.84)
        }.value
    }
}
#endif
