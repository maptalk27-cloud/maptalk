#if DEBUG && targetEnvironment(simulator)
import MapKit
import UIKit

@MainActor
enum MapNotebookMergePreview {
    static let classicLayout = ["--mock-data", "--classic-post-layout-preview"]
        .allSatisfy(ProcessInfo.processInfo.arguments.contains)
    static let requested = classicLayout || ["--mock-data", "--map-inline-post-preview", "--map-recommendation-preview", "--preview-notebook-merge"]
        .allSatisfy(ProcessInfo.processInfo.arguments.contains)
    static var openingTitle: String { classicLayout ? "Last light on the water" : "Coffee stop" }

    // The store holds edits in memory. Its two metadata persistence calls are
    // deliberately inert for this demo; no writes go to the normal defaults.
    private final class DemoDefaults: UserDefaults, @unchecked Sendable {
        override func data(forKey defaultName: String) -> Data? { nil }
        override func set(_ value: Any?, forKey defaultName: String) {}
    }
    static func store() -> MapEditablePostPreviewStore {
        .init(defaults: DemoDefaults(), privateStorageContainer: FileManager.default.temporaryDirectory,
              observesConnectivity: false,
              previewsPublication: classicLayout || ProcessInfo.processInfo.arguments.contains("--preview-post-publication"))
    }

    static func seed(_ store: MapEditablePostPreviewStore, near visit: CLLocationCoordinate2D) -> MKCoordinateRegion? {
        if classicLayout { return seedClassicLayout(store) }
        let anchor = MKMapPoint(visit), unit = MKMapPointsPerMeterAtLatitude(visit.latitude)
        func point(_ east: Double) -> CLLocationCoordinate2D {
            MKMapPoint(x: anchor.x + east * unit, y: anchor.y + 1_200 * unit).coordinate
        }
        let left = point(-430), right = point(430)
        func note(_ title: String, _ text: String, _ photo: Int, at coordinate: CLLocationCoordinate2D) -> MapEditablePostRecord? {
            store.openNew(at: coordinate)
            guard var row = store.selectedRecord else { return nil }
            row.title = title
            row.caption = text
            row.photos = [MapEditablePostPreviewStore.samplePhotos[photo]]
            if title == "Coffee stop", let portraits = editHitPhotos() { row.photos = portraits }
            store.update(row)
            return row
        }
        guard let first = note("Boardwalk", "An afternoon by the water.", 0, at: right),
              let second = note("Trail", "Through the trees.", 1, at: right) else { return nil }
        store.movePost(second.id, to: right, joining: first.locationID)
        // Only this opt-in in-memory preview needs enough entries to cross
        // two page boundaries; keep the ordinary two-entry fixture intact.
        if requested && ProcessInfo.processInfo.arguments.contains("--preview-notebook-pages") {
            for index in 3...20 {
                guard let row = note("Moment \(index)", "Weekend memory \(index).", index % 4, at: right)
                else { return nil }
                store.movePost(row.id, to: right, joining: first.locationID)
            }
        }
        _ = store.renameNotebookCollection(first.locationID, to: "Weekend")
        guard note("Coffee stop", "Our morning coffee.", 3, at: left) != nil else { return nil }
        store.close()
        return MKCoordinateRegion(center: point(0), latitudinalMeters: 1_650, longitudinalMeters: 1_650)
    }

    private static func seedClassicLayout(_ store: MapEditablePostPreviewStore) -> MKCoordinateRegion? {
        // Copy Resources includes these existing DesignLabs stock images only in simulator Debug.
        guard let beach = Bundle.main.url(forResource: "beach", withExtension: "jpg"),
              let lake = Bundle.main.url(forResource: "lake", withExtension: "jpg") else { return nil }
        let point = CLLocationCoordinate2D(latitude: 47.6106, longitude: -122.3478)
        store.openNew(at: point)
        guard var older = store.selectedRecord else { return nil }
        older.placeName = "Pier 62"
        older.title = "A quiet morning"
        older.caption = "Just the gulls and the sound of the tide."
        store.update(older)
        store.openNew(at: point)
        guard var post = store.selectedRecord else { return nil }
        post.placeName = older.placeName
        post.title = openingTitle
        post.caption = "We stayed until the light slipped off the water."
        post.photos = [.init(url: beach), .init(url: lake)]
        if ProcessInfo.processInfo.arguments.contains("--compare-f-three") {
            post.caption = "The coast was quiet.\nWe stayed past sunset."
            post.photos.append(.init(url: beach))
            if ProcessInfo.processInfo.arguments.contains("--nine-photos") {
                post.photos.append(contentsOf: (0..<6).map { _ in MapEditablePostPhoto(url: lake) })
            }
        }
        // Existing, owned mock visits (Harbor Strata Steps and Neon Pier Park).
        post.inlineBubbles = [.init(offset: post.caption.utf16.count, memberIds: [
            UUID(uuidString: "00000000-0000-0000-0000-000000009202")!,
            UUID(uuidString: "00000000-0000-0000-0000-000000009201")!
        ])]
        if ProcessInfo.processInfo.arguments.contains("--preview-repeat-visit") {
            post.inlineBubbles = [.init(offset: post.caption.utf16.count, memberIds: [9202, 9203].map {
                UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))!
            })]
        }
        if ProcessInfo.processInfo.arguments.contains("--preview-empty-map") { post.inlineBubbles = [] }
        store.update(post)
        store.movePost(post.id, to: point, joining: older.locationID)
        store.close()
        return .init(center: .init(latitude: point.latitude - 0.0031, longitude: point.longitude),
                     latitudinalMeters: 1_500, longitudinalMeters: 1_500)
    }

    // A local, intentionally tall image puts real aspect-fill pixels outside the
    // square cell without relying on Photos permission or a network image.
    private static func editHitPhotos() -> [MapEditablePostPhoto]? {
        let args = ProcessInfo.processInfo.arguments
        let count = args.contains("--preview-notebook-edit-hit-grid") ? 3 :
            (args.contains("--preview-notebook-edit-hit-single") ? 1 : 0)
        guard count > 0 else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("edit-hit-portrait.png")
        if !FileManager.default.fileExists(atPath: url.path) {
            let size = CGSize(width: 100, height: 600)
            let renderer = UIGraphicsImageRenderer(size: size)
            let data = renderer.pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        }
        return (0..<count).map { _ in MapEditablePostPhoto(url: url) }
    }
}
#endif
