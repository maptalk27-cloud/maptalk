#if DEBUG && targetEnvironment(simulator)
import ImageIO
import MapKit
import PhotosUI
import SwiftUI

struct PostLabPhoto: View {
    let photo: PostMatrixPhoto
    var body: some View {
        Rectangle().fill(Color.secondary.opacity(0.08)).overlay {
            if let image = photo.image { Image(uiImage: image).resizable().scaledToFill() }
            else if photo.movie == nil { Image(systemName: "photo").foregroundStyle(.secondary) }
        }.clipped()
        .overlay(alignment: .topTrailing) {
            if photo.movie != nil {
                Image(systemName: "play.fill").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white).padding(5)
                    .background(.black.opacity(0.42), in: Circle()).padding(5)
            }
        }
        .task(id: photo.movie?.url) { await photo.movie?.loadThumbnail() }
        .accessibilityHidden(true)
    }
}

/// Keep the real poster on top until AVPlayerLayer can actually display its first frame.
struct PostLabMovieSurface: View {
    let movie: PostMatrixMovie
    let inline: Bool
    let playing: Bool
    @State private var ready = false

    var body: some View {
        ExperienceDetailView.AutoPlayVideoView(
            url: movie.url, poster: nil, accentColor: .black, mode: inline ? .card : .lightbox,
            usesAspectFit: !inline, isMuted: inline, isPlaybackActive: playing,
            onReady: { ready = true }, blendsWithBackground: true
        )
        .background(.black)
        .overlay {
            if !ready, let image = movie.thumbnail {
                GeometryReader { box in
                    Image(uiImage: image).resizable().aspectRatio(contentMode: inline ? .fill : .fit)
                        .frame(width: box.size.width, height: box.size.height).clipped()
                }
                .allowsHitTesting(false)
            }
        }
        .task { await movie.loadThumbnail() }
    }
}
struct PostLabBubbleGlyph: View {
    let stops: [PostMatrixStop]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        MapPostInlineMarkerStack(markers: stops.map { stop in
            let index = PostMatrixStop.samples.firstIndex(of: stop) ?? 0
            let uuid = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012X", index + 1))!
            let category: POICategory = stop.id == "market" ? .coffee : .viewpoint
            return (uuid, category)
        }, dark: scheme == .dark)
        .accessibilityHidden(true)
    }
}

struct PostMatrixPhotoViewer: View {
    @Binding var draft: PostMatrixDraft
    let allowsReplacement: Bool
    let allowsVideo: Bool
    let showsPostActions: Bool
    let onRemoveFromAlbum: ((UUID) -> Void)?
    @State private var selected: UUID
    @State private var confirm = false
    @State private var replacementTarget: UUID?
    @State private var choosesReplacement = false
    @State private var replacement: PhotosPickerItem?
    @State private var replacementFailed = false
    @State private var showsComments = false
    @Environment(\.dismiss) private var dismiss

    init(draft: Binding<PostMatrixDraft>, initial: UUID, allowsReplacement: Bool = false,
         allowsVideo: Bool = false, showsPostActions: Bool = false, onRemoveFromAlbum: ((UUID) -> Void)? = nil) {
        _draft = draft; _selected = State(initialValue: initial)
        self.allowsReplacement = allowsReplacement
        self.allowsVideo = allowsVideo
        self.showsPostActions = showsPostActions
        self.onRemoveFromAlbum = onRemoveFromAlbum
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $selected) {
                ForEach(draft.photos) { photo in
                    Group {
                        if showsPostActions && draft.isPublished {
                            PublishedGalleryPhotoLayout {
                                viewerImage(photo)
                                PostGalleryEngagement(draft: $draft, onDark: true, onComments: { showsComments = true })
                            }
                            // UIKit draws the pager dots over the bottom edge.
                            .padding(.bottom, draft.photos.count > 1 ? 36 : 0)
                        } else {
                            viewerImage(photo)
                        }
                    }.tag(photo.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: draft.photos.count > 1 ? .automatic : .never))
            .background(Color.black.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("post-matrix.viewer.close")
                }
                ToolbarItem(placement: .principal) {
                    if let index = draft.photos.firstIndex(where: { $0.id == selected }) {
                        Text("\(index + 1) / \(draft.photos.count)")
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if !draft.isPublished {
                    ToolbarItem(placement: .confirmationAction) {
                        if allowsReplacement {
                            Menu {
                                Button("Replace photo", systemImage: "photo.on.rectangle") {
                                    replacementTarget = selected
                                    choosesReplacement = true
                                }
                                Button("Remove photo", systemImage: "trash", role: .destructive) {
                                    if let onRemoveFromAlbum {
                                        onRemoveFromAlbum(selected)
                                        dismiss() // Undo is on the card, including after removing the last item.
                                    } else { confirm = true }
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .accessibilityLabel("Photo options")
                            .disabled(replacement != nil)
                        } else {
                            Button("Remove photo", systemImage: "trash") { confirm = true }
                        }
                    }
                }
            }
            .confirmationDialog("Remove this photo from the sample Post?", isPresented: $confirm) {
                Button("Remove photo", role: .destructive) {
                    guard !draft.isPublished, let index = draft.photos.firstIndex(where: { $0.id == selected }) else { return }
                    draft.photos.remove(at: index)
                    if draft.photos.isEmpty { dismiss() }
                    else { selected = draft.photos[min(index, draft.photos.count - 1)].id }
                }
            }
        }
        .photosPicker(isPresented: $choosesReplacement, selection: $replacement,
                      matching: allowsVideo ? .any(of: [.images, .videos]) : .images)
        .task(id: replacement) {
            guard let item = replacement, let target = replacementTarget else { return }
            defer { if replacement == item { replacement = nil } }
            guard let media = await PostConceptCanvas.studioMedia(item, id: target, allowsVideo: allowsVideo) else {
                if !Task.isCancelled { replacementFailed = true }
                return
            }
            guard !Task.isCancelled, !draft.isPublished, replacement == item,
                  let index = draft.photos.firstIndex(where: { $0.id == target }) else { return }
            draft.photos[index] = media
        }
        .alert("This photo couldn’t be opened.", isPresented: $replacementFailed) { Button("OK") {} }
        .sheet(isPresented: $showsComments) { PostGalleryComments(draft: $draft) }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func viewerImage(_ photo: PostMatrixPhoto) -> some View {
        if let movie = photo.movie {
            PostLabMovieSurface(movie: movie, inline: false, playing: selected == photo.id && !showsComments && !choosesReplacement)
                .id(movie.url)
        } else if let image = photo.image {
            Image(uiImage: image).resizable().scaledToFit()
        } else { Image(systemName: "photo").foregroundStyle(.secondary) }
    }
}

/// Center the photo and its action row as one unit. The trailing edge comes
/// from the fitted photograph, not the surrounding black letterbox.
private struct PublishedGalleryPhotoLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let gap: CGFloat = 2
        let actions = subviews[1].sizeThatFits(.unspecified)
        let available = ProposedViewSize(width: bounds.width, height: max(0, bounds.height - actions.height - gap))
        let photo = subviews[0].sizeThatFits(available)
        let y = bounds.midY - (photo.height + gap + actions.height) / 2
        subviews[0].place(at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: ProposedViewSize(photo))
        let rightEdge = min(bounds.maxX, max(bounds.minX + actions.width, bounds.midX + photo.width / 2))
        subviews[1].place(at: CGPoint(x: rightEdge, y: y + photo.height + gap),
                          anchor: .topTrailing, proposal: ProposedViewSize(actions))
    }
}

struct PostMatrixBubbleMap: View {
    let stops: [PostMatrixStop]
    @State private var index = 0
    @State private var position = MapCameraPosition.automatic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Map(position: $position) {
                ForEach(Array(stops.enumerated()), id: \.element.id) { offset, stop in
                    Annotation(stop.name, coordinate: stop.coordinate) {
                        Button { index = offset } label: {
                            Image(systemName: stop.symbol).font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white).frame(width: 36, height: 36)
                                .background(stop.tint, in: .circle)
                                .overlay(Circle().stroke(.white, lineWidth: index == offset ? 3 : 1))
                        }
                        .accessibilityLabel(stop.name)
                    }
                }
            }
            .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
            .safeAreaInset(edge: .bottom) {
                if stops.indices.contains(index) {
                    let stop = stops[index]
                    HStack(spacing: 10) {
                        Button("Previous", systemImage: "chevron.left") { index = max(0, index - 1) }
                            .disabled(index == 0)
                        VStack(spacing: 3) {
                            Text(stop.name).font(.headline)
                            Text("\(index + 1) of \(stops.count)").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity)
                        Button("Next", systemImage: "chevron.right") { index = min(stops.count - 1, index + 1) }
                            .disabled(index + 1 == stops.count)
                    }
                    .labelStyle(.iconOnly)
                    .padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .padding(.horizontal).padding(.bottom, 6)
                }
            }
            .onChange(of: index, initial: true) { _, new in
                guard stops.indices.contains(new) else { return }
                let next = MapCameraPosition.region(.init(center: stops[new].coordinate,
                                                          latitudinalMeters: 2300, longitudinalMeters: 2300))
                withAnimation(.easeInOut(duration: 0.35)) { position = next }
            }
            .navigationTitle("Bubble").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back", systemImage: "chevron.left") { dismiss() } } }
        }
    }
}
#endif
