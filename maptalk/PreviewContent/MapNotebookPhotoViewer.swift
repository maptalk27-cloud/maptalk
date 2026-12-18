import SwiftUI

/// Keep the gallery's page IDs stable if an upload receipt swaps a local ID
/// for a server ID. Resolve the bytes against the same Post and audience.
struct MapNotebookPhotoSession: Identifiable {
    let id: UUID
    let opening: UUID
    private let audience: MapEditablePostAudience
    private let photos: [MapEditablePostPhoto]
    let editable: Bool
    let includesVideo: Bool

    init?(record: MapEditablePostRecord, opening: UUID, includesVideo: Bool = false, editable: Bool = false) {
        let images = record.photos.filter { includesVideo || !$0.isVideo }
        guard editable || !record.isPlacementOnly, images.contains(where: { $0.id == opening }) else { return nil }
        id = record.id
        audience = record.audience
        self.opening = opening
        self.editable = editable
        self.includesVideo = includesVideo
        photos = images
    }

    func pages(in record: MapEditablePostRecord?) -> [MapEditablePostPhoto] {
        guard let record, record.id == id, record.audience == audience, editable || !record.isPlacementOnly else { return [] }
        var live = record.photos.filter { includesVideo || !$0.isVideo }
        var pages: [MapEditablePostPhoto] = []
        for photo in photos {
            let index = live.firstIndex { $0.id == photo.id }
                ?? live.firstIndex { photo.url.isFileURL && $0.url == photo.url }
            // If a source was deleted/replaced while viewing, return to the card.
            guard let index else { return [] }
            let current = live.remove(at: index)
            var page = current
            page.id = photo.id
            pages.append(page)
        }
        return pages
    }
}

struct MapNotebookPhotoViewer: View {
    let session: MapNotebookPhotoSession
    let revision: MapEditablePostRecord?
    @ObservedObject var store: MapPostStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: UUID
    let replace: (UUID) -> Void
    let remove: (UUID) -> Void
    @GestureState(resetTransaction: Transaction(animation: .easeOut(duration: 0.16))) private var pull: CGFloat = 0
    @State private var releasedPull: CGFloat?

    init(session: MapNotebookPhotoSession, store: MapPostStore, revision: MapEditablePostRecord? = nil,
         replace: @escaping (UUID) -> Void = { _ in }, remove: @escaping (UUID) -> Void = { _ in }) {
        self.session = session
        self.store = store
        self.revision = revision
        self.replace = replace
        self.remove = remove
        _selection = State(initialValue: session.opening)
    }

    var body: some View {
        let row = revision ?? store.selectedRecord
        let photos = session.pages(in: row)
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if photos.count == 1, let only = photos.first {
                    image(only)
                } else if !photos.isEmpty {
                    TabView(selection: $selection) {
                        ForEach(photos) { photo in
                            image(photo).tag(photo.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .always))
                }
            }
            .offset(y: reduceMotion ? 0 : releasedPull ?? pull)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(pullToClose)
        .overlay(alignment: .topLeading) {
            if session.editable, let row, row.id == session.id,
               let shown = photos.first(where: { $0.id == selection }),
               let current = row.photos.first(where: { $0.id == selection || (shown.url.isFileURL && $0.url == shown.url) }) {
                Menu {
                    Button("Replace", systemImage: "photo.on.rectangle") { replace(current.id) }
                    Button("Remove from Post", systemImage: "trash", role: .destructive) { remove(current.id) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                }.padding(.leading, 12)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white, .black.opacity(0.55))
                    .frame(width: 44, height: 44)
            }
            .padding(.trailing, 12)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("experience.media-lightbox.close")
        }
        .accessibilityAction(.escape) { dismiss() }
        .onChange(of: photos.isEmpty, initial: true) { _, unavailable in
            if unavailable { dismiss() }
        }
    }

    @ViewBuilder private func image(_ photo: MapEditablePostPhoto) -> some View {
        if photo.isVideo {
            MapNotebookAlbumVideo(photo: photo, recordID: session.id, store: store, active: selection == photo.id)
        } else {
            ExperienceDetailView.MediaCardView(item: .init(id: photo.id, content: .photo(photo.url)),
                accentColor: .white, mode: .lightbox, usesAspectFit: true, blendsWithBackground: true)
        }
    }

    private var pullToClose: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .global)
            .updating($pull) { sample, offset, _ in
                let delta = sample.translation
                offset = delta.height > abs(delta.width) * 1.4 ? delta.height : 0
            }
            .onEnded { sample in
                let delta = sample.translation
                guard delta.height > abs(delta.width) * 1.4, delta.height > 42,
                      delta.height > 95 || sample.predictedEndTranslation.height > 155 else { return }
                releasedPull = delta.height
                dismiss()
            }
    }
}

private struct MapNotebookAlbumVideo: View {
    let photo: MapEditablePostPhoto
    let recordID: UUID
    let store: MapPostStore
    let active: Bool
    @State private var url: URL?
    @State private var unavailable = false
    var body: some View {
        Group {
            if let url, active {
                ExperienceDetailView.MediaCardView(item: .init(id: photo.id, content: .video(url: url, poster: photo.posterURL, metadata: nil)),
                    accentColor: .white, mode: .lightbox, usesAspectFit: true, blendsWithBackground: true)
            } else if unavailable { Text("Reconnect to play this video.").foregroundStyle(.white) }
            else { ProgressView().tint(.white) }
        }.task(id: active) {
            guard active else { return }
            guard let row = store.selectedRecord, row.id == recordID,
                  let live = row.photos.first(where: { $0.id == photo.id || (photo.url.isFileURL && $0.url == photo.url) })
            else { unavailable = true; return }
            let file = await store.privatePlaybackURL(recordID: recordID, mediaID: live.id)
            guard !Task.isCancelled else { return }
            url = file
            unavailable = file == nil
        }
    }
}
