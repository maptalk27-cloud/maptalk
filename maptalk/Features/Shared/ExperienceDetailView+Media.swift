import AVKit
import SwiftUI
import UIKit

private struct POIMediaLightboxEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var poiMediaLightboxEnabled: Bool {
        get { self[POIMediaLightboxEnabledKey.self] }
        set { self[POIMediaLightboxEnabledKey.self] = newValue }
    }
}

// MARK: - Media

extension ExperienceDetailView {
/// The selected check-in sits inside the original place page, without a second
/// horizontal pager or a replacement for the place's visitor history.
struct POIFeaturedMedia: View {
    // The place chrome and native pager share a stable stage. Decoding a new
    // photo/video must not change its size halfway through a swipe.
    static let viewportAspectRatio: CGFloat = 9.0 / 16.0

    let media: RatedPOI.Media
    let accentColor: Color
    let isPlaybackActive: Bool
    var fillsContainer = false
    @State private var isLightboxPresented = false
    @State private var childPresentationID = UUID()
    @State private var isVisible = true
    @Environment(\.friendStoryChildPresentationChanged) private var childPresentationChanged
    @Environment(\.poiMediaLightboxEnabled) private var lightboxEnabled

    private var item: MediaDisplayItem {
        switch media.kind {
        case let .photo(url):
            return .init(id: media.id, content: .photo(url))
        case let .video(url, poster):
            return .init(id: media.id, content: .video(url: url, poster: poster, metadata: nil))
        }
    }

    var body: some View {
        Group {
            if lightboxEnabled {
                Button { isLightboxPresented = true } label: {
                    mediaSurface
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open check-in media")
            } else {
                mediaSurface
                    .accessibilityLabel("Check-in media")
            }
        }
        .accessibilityIdentifier("experience.poi.featured-media.\(media.id.uuidString)")
        .onScrollVisibilityChange(threshold: 0.15) { isVisible = $0 }
        .onChangeCompat(of: isLightboxPresented) { presented in
            childPresentationChanged?(childPresentationID, presented)
        }
        .onDisappear {
            if !isLightboxPresented { childPresentationChanged?(childPresentationID, false) }
        }
        .fullScreenCover(isPresented: $isLightboxPresented) {
            MediaLightbox(items: [item], selection: .constant(media.id),
                          accentColor: accentColor, isPresented: $isLightboxPresented)
                .environment(\.friendStoryPlaybackEnabled, true)
                .environment(\.friendStoryExpectedMedia, [])
                .environment(\.friendStoryOnMediaReady, nil)
                .environment(\.friendStoryChildPresentationChanged, nil)
        }
    }

    private var mediaSurface: some View {
        mediaViewport
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .white, location: 0.02),
                    .init(color: .white, location: 0.98),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var mediaViewport: some View {
        if fillsContainer {
            mediaContent
        } else {
            mediaContent.aspectRatio(Self.viewportAspectRatio, contentMode: .fit)
        }
    }

    private var mediaContent: some View {
        GeometryReader { geometry in
            // Keep the complete media centered inside the fixed stage. Wide
            // photos/videos must not be cropped to the portrait card's shape.
            MediaCardView(item: item, accentColor: accentColor, mode: .card,
                isPlaybackActive: isPlaybackActive && isVisible && !isLightboxPresented,
                usesAspectFit: true, blendsWithBackground: true)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
        }
    }
}

/// A static echo of the selected media joins the title, media and statistics.
/// Videos use their poster here, never a second playing/decoding video layer.
struct POIMediaBackdrop: View {
    let media: RatedPOI.Media

    private var imageURL: URL? {
        switch media.kind {
        case let .photo(url): return url
        case let .video(_, poster): return poster
        }
    }

    var body: some View {
        GeometryReader { geometry in
            if let imageURL {
                MapImage(url: imageURL) { phase in
                    if case let .success(image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .blur(radius: 24)
                .overlay(Color.black.opacity(0.5))
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .white, location: 0.12),
                        .init(color: .white, location: 0.68),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ExperienceMediaGallery: View {
    let items: [MediaDisplayItem]
    let accentColor: Color
    let isPlaybackActive: Bool

    @State private var selection: UUID
    @State private var isLightboxPresented = false
    @Environment(\.friendStoryChildPresentationChanged) private var childPresentationChanged
    @State private var childPresentationID = UUID()

    init(items: [MediaDisplayItem], accentColor: Color, isPlaybackActive: Bool = true) {
        self.items = items
        self.accentColor = accentColor
        self.isPlaybackActive = isPlaybackActive
        _selection = State(initialValue: items.first?.id ?? UUID())
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if items.isEmpty {
                EmptyGalleryPlaceholder(accentColor: accentColor)
            } else {
                if usesGridLayout {
                    LazyVGrid(columns: ExperienceMediaGalleryLayout.gridColumns, spacing: ExperienceMediaGalleryLayout.gridSpacing) {
                        ForEach(items) { item in
                            MediaCardView(item: item, accentColor: accentColor, mode: .card,
                                          isPlaybackActive: isPlaybackActive && selection == item.id && !isLightboxPresented)
                                .frame(height: ExperienceMediaGalleryLayout.gridItemHeight)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selection = item.id
                                    isLightboxPresented = true
                                }
                        }
                    }
                } else {
                    TabView(selection: $selection) {
                        ForEach(items) { item in
                            MediaCardView(item: item, accentColor: accentColor, mode: .card,
                                          isPlaybackActive: isPlaybackActive && selection == item.id && !isLightboxPresented)
                                .tag(item.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isLightboxPresented = true
                    }
                    .overlay(pageIndicator, alignment: .bottomTrailing)
                }
            }

            if let summary = summaryText {
                Text(summary)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: Capsule(style: .continuous))
                    .padding(12)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: selection)
        .onChangeCompat(of: isLightboxPresented) { presented in
            childPresentationChanged?(childPresentationID, presented)
        }
        .onDisappear {
            if !isLightboxPresented { childPresentationChanged?(childPresentationID, false) }
        }
        .fullScreenCover(isPresented: $isLightboxPresented) {
            MediaLightbox(
                items: items,
                selection: $selection,
                accentColor: accentColor,
                isPresented: $isLightboxPresented
            )
            .environment(\.friendStoryPlaybackEnabled, true)
            .environment(\.friendStoryExpectedMedia, [])
            .environment(\.friendStoryOnMediaReady, nil)
            .environment(\.friendStoryChildPresentationChanged, nil)
        }
    }

    private var currentIndex: Int {
        items.firstIndex(where: { $0.id == selection }) ?? 0
    }

    @ViewBuilder
    private var pageIndicator: some View {
        if items.count > 1 && usesGridLayout == false {
            Text("\(currentIndex + 1)/\(items.count)")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.45), in: Capsule(style: .continuous))
                .padding(12)
        }
    }

    private var summaryText: String? {
        let counts = ExperienceDetailView.mediaCounts(for: items)
        var segments: [String] = []
        if counts.photos > 0 {
            segments.append("\(counts.photos) \(counts.photos == 1 ? "Photo" : "Photos")")
        }
        if counts.videos > 0 {
            segments.append("\(counts.videos) \(counts.videos == 1 ? "Video" : "Videos")")
        }
        if counts.emojis > 0 {
            segments.append("\(counts.emojis) \(counts.emojis == 1 ? "Emoji" : "Emoji")")
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    private var usesGridLayout: Bool {
        ExperienceMediaGalleryLayout.requiresGrid(for: items)
    }
}

enum ExperienceMediaGalleryLayout {
    static let gridThreshold: Int = 3
    static let gridSpacing: CGFloat = 12
    static let gridItemHeight: CGFloat = 120
    static let carouselHeight: CGFloat = 240

    static func visualItemCount(in items: [MediaDisplayItem]) -> Int {
        items.filter { item in
            switch item.content {
            case .photo, .video:
                return true
            case .emoji:
                return false
            }
        }.count
    }

    static func requiresGrid(for items: [MediaDisplayItem]) -> Bool {
        visualItemCount(in: items) > gridThreshold
    }

    static func gridHeight(for items: [MediaDisplayItem]) -> CGFloat {
        let rows = max(1, Int(ceil(Double(visualItemCount(in: items)) / 3.0)))
        let spacing = CGFloat(max(0, rows - 1)) * gridSpacing
        return CGFloat(rows) * gridItemHeight + spacing
    }

    static func height(for items: [MediaDisplayItem]) -> CGFloat {
        requiresGrid(for: items) ? gridHeight(for: items) : carouselHeight
    }

    static var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: gridSpacing), count: 3)
    }
}

struct MediaLightbox: View {
    let items: [MediaDisplayItem]
    @Binding var selection: UUID
    let accentColor: Color
    @Binding var isPresented: Bool

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $selection) {
                ForEach(items) { item in
                    let isVideo = isVideoItem(item)
                    MediaCardView(item: item, accentColor: accentColor, mode: .lightbox,
                                  isPlaybackActive: selection == item.id && isPresented)
                        .tag(item.id)
                        .padding(.horizontal, isVideo ? 0 : 20)
                        .padding(.vertical, isVideo ? 0 : 40)
                        .ignoresSafeArea(edges: isVideo ? .all : [])
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            .overlay(indexBadge, alignment: .bottom)
            .animation(.easeInOut(duration: 0.22), value: selection)

            VStack {
                HStack {
                    if let summary = summaryText {
                        Text(summary)
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.4), in: Capsule(style: .continuous))
                    }
                    Spacer()
                    Button {
                        isPresented = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("experience.media-lightbox.close")
                }
                .padding(.top, 30)
                .padding(.horizontal, 24)

                Spacer()
            }
        }
    }

    private var currentIndex: Int {
        items.firstIndex(where: { $0.id == selection }) ?? 0
    }

    private func isVideoItem(_ item: MediaDisplayItem) -> Bool {
        if case .video = item.content { return true }
        return false
    }

    private var summaryText: String? {
        let counts = ExperienceDetailView.mediaCounts(for: items)
        var segments: [String] = []
        if counts.photos > 0 {
            segments.append("\(counts.photos) \(counts.photos == 1 ? "Photo" : "Photos")")
        }
        if counts.videos > 0 {
            segments.append("\(counts.videos) \(counts.videos == 1 ? "Video" : "Videos")")
        }
        if counts.emojis > 0 {
            segments.append("\(counts.emojis) \(counts.emojis == 1 ? "Emoji" : "Emoji")")
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    private var indexBadge: some View {
        Text("\(currentIndex + 1) / \(max(items.count, 1))")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.45), in: Capsule(style: .continuous))
            .padding(.bottom, 40)
    }
}

struct MediaCardView: View {
    enum Mode {
        case card
        case lightbox
    }

    let item: MediaDisplayItem
    let accentColor: Color
    let mode: Mode
    var isPlaybackActive = true
    var usesAspectFit: Bool? = nil
    var blendsWithBackground = false
    @Environment(\.friendStoryOnMediaReady) private var onMediaReady

    var body: some View {
        ZStack {
            switch item.content {
            case let .photo(url):
                imageView(url)
            case let .video(url, poster, metadata):
                videoView(url: url, poster: poster, metadata: metadata)
            case let .emoji(emoji):
                emojiView(emoji)
            }
        }
    }

    private func emojiView(_ emoji: String) -> some View {
        VStack(spacing: 16) {
            Text(emoji)
                .font(.system(size: mode == .lightbox ? 120 : 92))
                .shadow(color: accentColor.opacity(0.85), radius: 18)
            if mode == .card {
                Text("Live Drop")
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RadialGradient(
                colors: [accentColor.opacity(0.5), .black.opacity(0.85)],
                center: .center,
                startRadius: 12,
                endRadius: mode == .lightbox ? 520 : 320
            )
        )
    }

    private func imageView(_ url: URL) -> some View {
        MapImage(url: url) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .aspectRatio(contentMode: usesAspectFit == true ? .fit : .fill)
                    .onAppear { onMediaReady?() }
                    .overlay {
                        if !blendsWithBackground {
                            LinearGradient(
                                colors: [.black.opacity(0.05), .black.opacity(0.35)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                    }
            case .empty:
                ProgressView()
            case .failure:
                placeholder(symbol: "photo")
            @unknown default:
                placeholder(symbol: "photo")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func videoView(url: URL, poster: URL?, metadata: RealPost.Attachment.VideoMetadata?) -> some View {
        let shouldFit = usesAspectFit ?? (mode == .lightbox || metadata?.isStandardLandscape == false)
        return AutoPlayVideoView(
            url: url,
            poster: poster,
            accentColor: accentColor,
            mode: mode,
            usesAspectFit: shouldFit,
            isPlaybackActive: isPlaybackActive,
            blendsWithBackground: blendsWithBackground
        )
    }

    private func placeholder(symbol: String) -> some View {
        placeholderBackground {
            Image(systemName: symbol)
                .font(.system(size: mode == .lightbox ? 68 : 54, weight: .bold))
                .foregroundStyle(.white)
        } subtitle: {
            Text("Content arriving soon")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func placeholderBackground<Title: View, Subtitle: View>(
        @ViewBuilder title: () -> Title,
        @ViewBuilder subtitle: () -> Subtitle
    ) -> some View {
        VStack(spacing: 18) {
            title()
            subtitle()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: [accentColor.opacity(0.35), .black.opacity(0.8)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }
}

struct AutoPlayVideoView: View {
    let url: URL
    let poster: URL?
    let accentColor: Color
    let mode: MediaCardView.Mode
    let showsPlaceholderBadge: Bool
    let usesAspectFit: Bool
    let isMuted: Bool
    let isPlaybackActive: Bool
    let onReady: (() -> Void)?
    let blendsWithBackground: Bool
    let singlePostID: UUID?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.postVideoReader) private var postVideoReader
    @Environment(\.friendStoryOnMediaReady) private var onMediaReady
    @Environment(\.friendStoryPlaybackEnabled) private var parentPlaybackEnabled
    @State private var isVideoVisible = false

    init(
        url: URL,
        poster: URL?,
        accentColor: Color,
        mode: MediaCardView.Mode,
        showsPlaceholderBadge: Bool = true,
        usesAspectFit: Bool = false,
        isMuted: Bool = false,
        isPlaybackActive: Bool = true,
        onReady: (() -> Void)? = nil,
        blendsWithBackground: Bool = false,
        singlePostID: UUID? = nil
    ) {
        self.url = url
        self.poster = poster
        self.accentColor = accentColor
        self.mode = mode
        self.showsPlaceholderBadge = showsPlaceholderBadge
        self.usesAspectFit = usesAspectFit
        self.isMuted = isMuted
        self.isPlaybackActive = isPlaybackActive
        self.onReady = onReady
        self.blendsWithBackground = blendsWithBackground
        self.singlePostID = singlePostID
    }

    private var retainedSurface: PostVideoSurface? {
        guard let singlePostID, let postVideoReader, postVideoReader.id == singlePostID else { return nil }
        return postVideoReader.surface
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                posterLayer
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()

                let video = LoopingVideoPlayerView(
                    url: url,
                    isMuted: isMuted,
                    shouldPlay: VideoPlaybackPolicy.shouldPlay(
                        isVisible: isVideoVisible,
                        isSelected: isPlaybackActive && parentPlaybackEnabled,
                        isSceneActive: scenePhase == .active
                    ),
                    videoGravity: usesAspectFit ? .resizeAspect : .resizeAspectFill,
                    onReady: {
                        onReady?()
                        onMediaReady?()
                    }
                )
                Group {
                    if let retainedSurface, let singlePostID {
                        ContinuingPostVideo(video: video, surface: retainedSurface, postID: singlePostID)
                    } else {
                        video
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .opacity(retainedSurface != nil || isVideoVisible ? 1 : 0)
                .onAppear {
                    if retainedSurface != nil { isVideoVisible = true }
                    else { withAnimation(.easeInOut(duration: 0.25)) { isVideoVisible = true } }
                }
                .onDisappear {
                    isVideoVisible = false
                }

                if !blendsWithBackground {
                    LinearGradient(
                        colors: [.clear, .black.opacity(mode == .lightbox ? 0.25 : 0.35)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }

    @ViewBuilder
    private var posterLayer: some View {
        if let poster {
            MapImage(url: poster) { phase in
                switch phase {
                case let .success(image):
                    image
                        .resizable()
                        .aspectRatio(contentMode: usesAspectFit ? .fit : .fill)
                        .overlay {
                            if !blendsWithBackground { Color.black.opacity(0.15) }
                        }
                case .empty:
                    ProgressView()
                case .failure:
                    placeholderPoster
                @unknown default:
                    placeholderPoster
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(usesAspectFit && !blendsWithBackground ? Color.black : Color.clear)
            .clipped()
        } else {
            placeholderPoster
        }
    }

    @ViewBuilder
    private var placeholderPoster: some View {
        if blendsWithBackground {
            Color.clear
        } else if showsPlaceholderBadge {
            VStack(spacing: 12) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: mode == .lightbox ? 52 : 38, weight: .bold))
                    .foregroundStyle(accentColor)
                Text("Loading video")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                LinearGradient(
                    colors: [accentColor.opacity(0.35), .black.opacity(0.82)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        } else {
            LinearGradient(
                colors: [accentColor.opacity(0.2), .black.opacity(0.7)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

struct LoopingVideoPlayerView: UIViewRepresentable {
    let url: URL
    let isMuted: Bool
    let shouldPlay: Bool
    let videoGravity: AVLayerVideoGravity
    var onReady: (() -> Void)? = nil

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.onReady = onReady
        view.configure(with: url, muted: isMuted, videoGravity: videoGravity)
        view.setPlaying(shouldPlay)
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.onReady = onReady
        uiView.configure(with: url, muted: isMuted, videoGravity: videoGravity)
        uiView.setPlaying(shouldPlay)
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: ()) {
        uiView.cleanup()
    }

    final class PlayerContainerView: UIView {
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var currentURL: URL?
        private var isMuted = true
        private let audioOwner = UUID()
        var onReady: (() -> Void)?
#if DEBUG && targetEnvironment(simulator)
        private var progressObserver: Any?
#endif
        private var readyObservation: NSKeyValueObservation?
        private var didReportReady = false

        override static var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        private var playerLayer: AVPlayerLayer {
            guard let layer = layer as? AVPlayerLayer else {
                fatalError("Expected AVPlayerLayer.")
            }
            return layer
        }

        func configure(with url: URL, muted: Bool, videoGravity: AVLayerVideoGravity) {
            playerLayer.videoGravity = videoGravity
            guard currentURL != url else {
                isMuted = muted
                return
            }
            cleanup()
            currentURL = url
            isMuted = muted

            let item = AVPlayerItem(url: url)
            let queuePlayer = AVQueuePlayer()
            // Do not expose audio until the selected, foreground player has
            // successfully acquired its short-lived playback audio session.
            queuePlayer.isMuted = true
            queuePlayer.audiovisualBackgroundPlaybackPolicy = .pauses
            let looper = AVPlayerLooper(player: queuePlayer, templateItem: item)

            playerLayer.player = queuePlayer
            playerLayer.videoGravity = videoGravity

            self.player = queuePlayer
            self.looper = looper
#if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--road-memory-uitest") {
                progressObserver = queuePlayer.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 3),
                    queue: .main) { [weak self, weak queuePlayer] time in
                        MainActor.assumeIsolated {
                            guard let self, let queuePlayer, self.player === queuePlayer,
                                  let duration = queuePlayer.currentItem?.duration.seconds,
                                  duration.isFinite, duration > 0, time.seconds.isFinite else { return }
                            self.accessibilityValue = "\(Int(min(1, max(0, time.seconds / duration)) * 100))%"
                        }
                    }
            }
#endif
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentURL == url, !self.didReportReady else { return }
                    self.didReportReady = true
                    self.onReady?()
                }
            }
        }

        func setPlaying(_ shouldPlay: Bool) {
            guard let player else { return }
            if shouldPlay {
                if isMuted {
                    if !player.isMuted { player.pause() }
                    player.isMuted = true
                    VideoPlaybackAudioSession.shared.release(owner: audioOwner)
                } else {
                    let acquired = VideoPlaybackAudioSession.shared.acquire(owner: audioOwner) { [weak self] in
                        self?.setPlaying(false)
                    }
                    player.isMuted = !acquired
                }
                player.play()
            } else {
                player.pause()
                player.isMuted = true
                VideoPlaybackAudioSession.shared.release(owner: audioOwner)
            }
        }

        func cleanup() {
#if DEBUG && targetEnvironment(simulator)
            if let progressObserver { player?.removeTimeObserver(progressObserver) }
            progressObserver = nil
#endif
            readyObservation?.invalidate()
            readyObservation = nil
            didReportReady = false
            player?.pause()
            player?.isMuted = true
            VideoPlaybackAudioSession.shared.release(owner: audioOwner)
            playerLayer.player = nil
            player = nil
            looper = nil
            currentURL = nil
        }
    }
}

struct EmptyGalleryPlaceholder: View {
    let accentColor: Color

    var body: some View {
        VStack(spacing: 10) {
            Text("No media yet")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
            Text("Add a photo or video to bring this spot to life.")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: ExperienceMediaGalleryLayout.carouselHeight)
        .padding(.horizontal, 16)
        .background(
            LinearGradient(
                colors: [accentColor.opacity(0.4), .black.opacity(0.85)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.1), lineWidth: 1)
        }
    }
}
}

extension ExperienceDetailView {
    static func mediaCounts(for items: [MediaDisplayItem]) -> (photos: Int, videos: Int, emojis: Int) {
        items.reduce(into: (0, 0, 0)) { result, item in
            switch item.content {
            case .photo:
                result.0 += 1
            case .video:
                result.1 += 1
            case .emoji:
                result.2 += 1
            }
        }
    }
}
