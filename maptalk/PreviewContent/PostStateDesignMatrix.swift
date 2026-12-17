#if DEBUG && targetEnvironment(simulator)
import MapKit
import SwiftUI
import UIKit

enum PostMatrixDesign: String, CaseIterable {
    case page = "A · Page", roll = "B · Roll", dispatch = "C · Dispatch", gallery = "D · Gallery", fit = "E · Fit", inlineAlbum = "F · Album"

    var usesFit: Bool { self == .fit || self == .inlineAlbum }
    var usesGallery: Bool { self == .gallery || usesFit }
}

struct PostMatrixPhoto: Identifiable, Equatable {
    var id = UUID()
    var asset = ""
    var data: Data? = nil
    var movie: PostMatrixMovie? = nil
    static let examples = [PostMatrixPhoto(asset: "beach"), PostMatrixPhoto(asset: "lake")]
    var image: UIImage? {
        if let data { return UIImage(data: data) }
        if let movie { return movie.thumbnail }
        guard !asset.isEmpty else { return nil }
        return UIImage(named: asset + ".jpg")
    }
    static let comparisonAssets = ["falls", "beach", "flowers", "lake", "city", "beach", "lake", "flowers", "falls"]
}

/// Copies from the picker belong to the lab until its last draft/undo reference goes away.
@Observable final class PostMatrixMovie: Equatable {
    let url: URL
    let poster: URL?
    private(set) var thumbnail: UIImage?
    @ObservationIgnored private var loading: Task<UIImage?, Never>?
    private let imported: MapEditablePostPhoto?
    init(url: URL, imported: MapEditablePostPhoto? = nil) {
        self.url = url
        self.imported = imported
        self.poster = imported?.posterURL
    }
    nonisolated static func == (lhs: PostMatrixMovie, rhs: PostMatrixMovie) -> Bool { lhs === rhs }
    func loadThumbnail() async {
        guard thumbnail == nil else { return }
        if let loading { _ = await loading.value; return }
        let task = Task { [url, poster] in await Self.readFrame(url: url, poster: poster) }
        loading = task
        thumbnail = await task.value
        loading = nil
    }

    @concurrent private static func readFrame(url: URL, poster: URL?) async -> UIImage? {
        if let poster, let image = UIImage(contentsOfFile: poster.path) { return image }
        guard let jpeg = try? await PublishVideoNormalizer.posterJPEG(at: url) else { return nil }
        return UIImage(data: jpeg)
    }
    deinit {
        if let imported {
            Task { await MapEditablePostMediaImport.discardUnaccepted(imported, retainingIn: nil) }
        }
    }
}

struct PostMatrixStop: Identifiable, Hashable {
    let id: String
    let name: String
    let symbol: String
    private let latitude: Double
    private let longitude: Double

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var tint: Color {
        switch id {
        case "pier": .teal
        case "market": .orange
        default: .indigo
        }
    }

    static let samples: [Self] = [
        .init(id: "pier", name: "Pier 62", symbol: "water.waves", latitude: 47.6099, longitude: -122.3469),
        .init(id: "market", name: "Pike Place Market", symbol: "cup.and.saucer.fill", latitude: 47.6094, longitude: -122.3400),
        .init(id: "park", name: "Olympic Sculpture Park", symbol: "leaf.fill", latitude: 47.6166, longitude: -122.3553)
    ]
}

struct PostMatrixDraft {
    var title = ""
    var body = ""
    var photos: [PostMatrixPhoto] = []
    var bubble: [PostMatrixStop] = []
    var isPublished = false
    var previewLiked = false
    var previewComments: [String] = []
    var canPublish: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !photos.isEmpty || !bubble.isEmpty
    }
}

private enum PostMatrixTextLength: String, CaseIterable {
    case none = "0", one = "1", two = "2", long, note, repeated

    static let originalGalleryText = "We took the long way home and stopped whenever something caught our eye. The waterfall was loud enough that we had to lean in to talk. By the lake we forgot to talk at all. I want to remember both parts."

    var label: String {
        switch self {
        case .none: "No text"
        case .one: "1 line"
        case .two: "2 lines"
        case .long: "Long text"
        case .note: "Full note"
        case .repeated: "Long × 2"
        }
    }

    // Short, explicit lines keep these comparisons reproducible without assuming
    // that every simulator/font configuration wraps a paragraph at the same word.
    var body: String {
        switch self {
        case .none: ""
        case .one: "The coast was quiet."
        case .two: "The coast was quiet.\nWe stayed past sunset."
        case .long: "The coast was quiet.\nWe stayed past sunset.\nThe last ferry crossed the bay.\nI wanted to remember the light."
        case .repeated: [Self.long.body, Self.long.body].joined(separator: " ")
        case .note:
            """
            We missed the ferry by a minute. Anna took two bruised peaches out of her bag, so we sat on the steps by the water and ate them over a paper napkin.

            A boy on the next step was trying to whistle through a blade of grass. Every time he got it wrong, his dog turned around. Eventually the dog gave up and went to sleep on his shoe.

            When the next boat came in, neither of us got up right away. I took the napkin home in my coat pocket. Still smells like peaches.
            """
        }
    }

    static func current(_ text: String) -> Self? {
        if text == originalGalleryText { return .long }
        return allCases.first { $0.body == text }
    }
}

private enum PostMatrixExample: String, CaseIterable {
    case gallery = "Photo gallery", waterfront = "Photos + Bubble", portrait = "Single photo", note = "Text only",
         movie = "Single video", itinerary = "Bubble only", empty = "Blank Post"

    var initial: PostMatrixDraft {
        switch self {
        case .gallery:
            .init(title: "A weekend outside", body: PostMatrixTextLength.originalGalleryText,
                  photos: ["falls", "beach", "flowers", "lake", "city"].map { PostMatrixPhoto(asset: $0) },
                  bubble: Array(PostMatrixStop.samples.prefix(2)))
        case .waterfront:
            .init(title: "Last light on the water", body: "We stayed until the light slipped off the water.",
                  photos: PostMatrixPhoto.examples, bubble: Array(PostMatrixStop.samples.prefix(2)))
        case .portrait: .init(photos: [PostMatrixPhoto.examples[1]])
        case .movie:
            .init(title: "A moment in motion", body: "Glad I caught this on video.",
                  photos: RecordedRoadStore.sampleVideoURL.map { [.init(movie: .init(url: $0))] } ?? [],
                  bubble: Array(PostMatrixStop.samples.prefix(2)), isPublished: true)
        case .note: .init(title: "The long way home", body: "Took the slow ferry today. I want to remember how quiet the city sounded from out here.")
        case .itinerary: .init(bubble: PostMatrixStop.samples)
        case .empty: .init()
        }
    }
}

/// A comparison lab, not a new account screen. Each sample is held only in memory;
/// choosing a different design changes the renderer, never the draft being compared.
struct PostStateDesignMatrix: View {
    let onClose: () -> Void
    @State private var design: PostMatrixDesign
    @State private var sample: PostMatrixExample
    @State private var drafts: [PostMatrixExample: PostMatrixDraft]
    @State private var comparisonPhotos: [PostMatrixExample: [PostMatrixPhoto]] = [:]
    @State private var showsCard = true
    @State private var isExpanded = false
    private var compact: PresentationDetent {
        // F reserves two complete square rows above its fixed footer, even with a two-line caption.
        if design == .inlineAlbum { return .fraction(ProfileCardPagingLayout.postFraction) }
        return design.usesGallery ? .fraction(0.487) : .fraction(0.46)
    }
    private var expanded: PresentationDetent { design.usesGallery ? .large : .fraction(0.67) }
    private var selectedDetent: Binding<PresentationDetent> {
        Binding(get: { isExpanded ? expanded : compact }, set: { value in
            if value == expanded { isExpanded = true }
            else if value == compact { isExpanded = false }
        })
    }
    @State private var position = MapCameraPosition.region(.init(
        center: .init(latitude: 47.6092, longitude: -122.346),
        latitudinalMeters: 2400, longitudinalMeters: 2400))

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        let arguments = ProcessInfo.processInfo.arguments
        let startsWithPage = arguments.contains("--post-studio-waterfront")
        var samples = Dictionary(uniqueKeysWithValues: PostMatrixExample.allCases.map { ($0, $0.initial) })
        if arguments.contains("--post-studio-empty-caption") {
            samples[.gallery]?.body = ""
            samples[.gallery]?.photos = PostMatrixPhoto.comparisonAssets.prefix(6).map { PostMatrixPhoto(asset: $0) }
        }
        if arguments.contains("--post-studio-published-gallery") { samples[.gallery]?.isPublished = true }
        if arguments.contains("--post-studio-text-only") { samples[.gallery]?.photos = [] }
        if let i = arguments.firstIndex(of: "--studio-photos"), arguments.indices.contains(i + 1),
           let n = Int(arguments[i + 1]), (0...9).contains(n) {
            let media = PostMatrixPhoto.comparisonAssets.prefix(n).map { PostMatrixPhoto(asset: $0) }
            if arguments.contains("--post-studio-video"), let movie = samples[.movie]?.photos.first {
                samples[.movie]?.photos = n == 0 ? [] : [movie] + media.dropFirst()
            } else { samples[.gallery]?.photos = media }
        }
        if let i = arguments.firstIndex(of: "--studio-text"), arguments.indices.contains(i + 1),
           let length = PostMatrixTextLength(rawValue: arguments[i + 1]) {
            samples[.gallery]?.body = length.body
        }
        _drafts = State(initialValue: samples)
        let galleryDesign: PostMatrixDesign = arguments.contains("--post-studio-album") ? .inlineAlbum :
            (arguments.contains("--post-studio-fit") ? .fit : .gallery)
        _design = State(initialValue: startsWithPage ? .page : galleryDesign)
        _sample = State(initialValue: arguments.contains("--post-studio-video") ? .movie : (startsWithPage ? .waterfront : .gallery))
    }

    private var draft: Binding<PostMatrixDraft> {
        let key = sample
        return Binding(get: { drafts[key] ?? key.initial }, set: { drafts[key] = $0 })
    }

    /// Keep the discarded suffix in this lab only, so a quick 9 → 3 → 9
    /// comparison also restores imported photos in their original order.
    private func setPhotoCount(_ requested: Int) {
        let count = min(max(requested, 0), 9)
        var photos = draft.wrappedValue.photos
        guard count != photos.count else { return }
        var spare = comparisonPhotos[sample] ?? []
        if count < photos.count {
            spare = Array(photos[count...]) + spare
            photos.removeLast(photos.count - count)
        } else {
            let restoring = min(count - photos.count, spare.count)
            photos.append(contentsOf: spare.prefix(restoring))
            spare.removeFirst(restoring)
            while photos.count < count {
                photos.append(PostMatrixPhoto(asset: PostMatrixPhoto.comparisonAssets[photos.count]))
            }
        }
        comparisonPhotos[sample] = spare
        draft.wrappedValue.photos = photos
    }

    private var galleryControls: some View {
        let length = PostMatrixTextLength.current(draft.wrappedValue.body)
        let count = draft.wrappedValue.photos.count
        let lengths = PostMatrixTextLength.allCases.filter {
            switch $0 {
            case .note: design == .inlineAlbum && count == 0 && draft.wrappedValue.isPublished
            case .repeated: design == .inlineAlbum && count == 3 && draft.wrappedValue.isPublished
            default: true
            }
        }
        return HStack(spacing: 20) {
            Menu {
                ForEach(lengths, id: \.self) { option in
                    Button {
                        draft.wrappedValue.body = option.body
                    } label: {
                        if option == length { Label(option.label, systemImage: "checkmark") }
                        else { Text(option.label) }
                    }
                    .accessibilityIdentifier("post-matrix.textLength.\(option.rawValue)")
                }
            } label: {
                axisLabel("Text", value: length?.label ?? "Custom")
            }
            .accessibilityLabel("Text length")
            .accessibilityValue(length?.label ?? "Custom")
            .accessibilityIdentifier("post-matrix.textLength")
            Menu {
                ForEach(0...9, id: \.self) { n in
                    let name = "\(n) " + (n == 1 ? "photo" : "photos")
                    Button { setPhotoCount(n) } label: {
                        if n == count { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                    .accessibilityIdentifier("post-matrix.photoCount.\(n)")
                }
            } label: {
                axisLabel(draft.wrappedValue.photos.contains { $0.movie != nil } ? "Media" : "Photos", value: "\(count)")
            }
            .accessibilityLabel("Photo count")
            .accessibilityValue("\(count)")
            .accessibilityIdentifier("post-matrix.photoCount")
        }
    }

    private func axisLabel(_ name: String, value: String) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(.secondary)
            Text(value).foregroundStyle(.primary)
            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
        }
        .font(.footnote.weight(.medium))
        .frame(minHeight: 30).contentShape(Rectangle())
    }

    var body: some View {
        ZStack(alignment: .top) {
            Map(position: $position, interactionModes: [.pan, .zoom]) {
                Annotation("Waterfront", coordinate: PostMatrixStop.samples[0].coordinate) {
                    Image(systemName: "photo.stack.fill").foregroundStyle(.white)
                        .padding(9).background(.teal.gradient, in: .rect(cornerRadius: 11))
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                }
                .annotationTitles(.hidden)
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("Post studio").font(.title3.weight(.semibold))
                    Text(design.rawValue).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        showsCard = false
                        onClose()
                    } label: {
                        Image(systemName: "xmark").font(.subheadline.weight(.medium)).frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Close studio")
                }
                Picker("Concept", selection: $design) {
                    ForEach(PostMatrixDesign.allCases, id: \.self) { variant in
                        Text(String(variant.rawValue.prefix(1)))
                            .accessibilityLabel(variant.rawValue).accessibilityIdentifier(variant.rawValue).tag(variant)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Menu {
                        Picker("Sample", selection: $sample) {
                            ForEach(PostMatrixExample.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(sample.rawValue)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .frame(minHeight: 30)
                    }
                    .accessibilityLabel("Sample: " + sample.rawValue)
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) { isExpanded.toggle() }
                    } label: {
                        Label(isExpanded ? "Compact" : "Expand", systemImage: "arrow.up.and.down")
                            .frame(minHeight: 30)
                    }
                }
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.plain)
                if design.usesGallery { galleryControls }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 12).padding(.top, 4)
        }
        .sheet(isPresented: $showsCard) {
            PostConceptCanvas(design: design, draft: draft, expanded: $isExpanded)
            .id(sample)
            .presentationDetents([compact, expanded], selection: selectedDetent)
            .presentationContentInteraction(design.usesGallery ? .resizes : .automatic)
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(30)
            .presentationBackgroundInteraction(.enabled)
            .interactiveDismissDisabled()
        }
    }
}
#endif
