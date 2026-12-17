import AVFoundation
import Combine
import MapKit
import SwiftUI
import UIKit

/// An explicitly separate, disposable notebook. A Settings preview must never
/// present simulated publication states against the signed-in user's records.
struct MapPostPublishingPreview: View {
    @StateObject private var sample = PublishingSample()
    @State private var showsCard = false
    @State private var detent: PresentationDetent = .fraction(ProfileCardPagingLayout.postFraction)

    var body: some View {
        Map(initialPosition: .region(PublishingSample.region)) {
            Annotation("Pier 62", coordinate: PublishingSample.coordinate) {
                Button {
                    guard sample.selectSample() else { return }
                    openCard()
                } label: {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open sample posts")
            }
            .annotationTitles(.hidden)
        }
        .mapStyle(.standard(elevation: .flat))
        .overlay(alignment: .top) {
            Text("Sample posts only · Nothing is shared")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 10)
                .allowsHitTesting(false)
        }
        .navigationTitle("Post publishing")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .task {
            guard !sample.didPrepare else { return }
            await sample.prepare()
            if !Task.isCancelled, sample.selectSample() { openCard() }
        }
        .sheet(isPresented: $showsCard, onDismiss: sample.store.close) {
            MapEditablePostCard(store: sample.store, isExpanded: detent == .large,
                onExpand: { detent = .large }, onClose: { showsCard = false })
                .mapNotebookSheet(detent: $detent)
        }
    }

    private func openCard() {
        detent = .fraction(ProfileCardPagingLayout.postFraction)
        showsCard = true
    }
}

@MainActor
private final class PublishingSample: ObservableObject {
    private final class DiscardingDefaults: UserDefaults, @unchecked Sendable {
        override func data(forKey defaultName: String) -> Data? { nil }
        override func set(_ value: Any?, forKey defaultName: String) {}
    }

    static let coordinate = CLLocationCoordinate2D(latitude: 47.6106, longitude: -122.3478)
    // Keep the sampled pin in the exposed map above the compact card.
    static let region = MKCoordinateRegion(
        center: .init(latitude: coordinate.latitude - 0.0031, longitude: coordinate.longitude),
        latitudinalMeters: 1_500, longitudinalMeters: 1_500)

    let store = MapEditablePostPreviewStore(defaults: DiscardingDefaults(),
        privateStorageContainer: FileManager.default.temporaryDirectory, observesConnectivity: false,
        previewsPublication: true)
    private let poster = FileManager.default.temporaryDirectory
        .appendingPathComponent("mapflick-sample-\(UUID().uuidString).jpg")
    private(set) var didPrepare = false
    private var openingID: UUID?

    deinit { try? FileManager.default.removeItem(at: poster) }

    func prepare() async {
        // Read only the clip we already ship; no remote image, Photos/library
        // access, location permission, archive, signed-in store, or upload.
        let video = MapEditablePostPreviewStore.sampleVideo?.videoURL
        var thumbnail: URL?
        if let video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 900, height: 900)
            if let result = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)),
               !Task.isCancelled, let data = UIImage(cgImage: result.image).jpegData(compressionQuality: 0.8) {
                do { try data.write(to: poster, options: .atomic); thumbnail = poster } catch { }
            }
        }
        guard !Task.isCancelled, !didPrepare else { return }
        didPrepare = true
        store.configure(accountID: UUID())

        func entry(_ title: String, body: String, media: [MapEditablePostPhoto]) -> MapEditablePostRecord? {
            store.openNew(at: Self.coordinate)
            guard var note = store.selectedRecord else { return nil }
            note.title = title
            note.caption = body
            note.photos = media
            store.update(note)
            return note
        }
        let older = entry("The usual spot", body: "Same pier, a different afternoon.", media: [])
        let media = video.map { [MapEditablePostPhoto(url: thumbnail ?? $0, videoURL: $0)] } ?? []
        let latest = entry("Friday with friends", body: "One of those small moments worth keeping.", media: media)
        if let older, let latest {
            store.movePost(latest.id, to: Self.coordinate, joining: older.locationID)
        }
        openingID = latest?.id ?? older?.id
        store.close()
    }

    func selectSample() -> Bool {
        let realEntries = store.records.filter { store.isNotebookEntry($0) }
        guard let id = realEntries.first(where: { $0.id == openingID })?.id ?? realEntries.first?.id else { return false }
        store.select(id)
        return true
    }
}
