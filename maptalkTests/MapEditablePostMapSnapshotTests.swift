#if DEBUG && targetEnvironment(simulator)
import Combine
import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
struct MapEditablePostMapSnapshotTests {
    private let coordinate = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)

    @Test
    func textKeystrokesStayInEditorUntilNameIsCommitted() throws {
        let fixture = makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        var changes = 0
        let subscription = store.mapObservation.$snapshot.dropFirst().sink { _ in changes += 1 }
        defer { subscription.cancel() }

        var record = try #require(store.selectedRecord)
        for name in ["W", "Water", "Waterfront"] {
            record.placeName = name
            store.update(record)
        }
        for caption in ["A", "A quiet", "A quiet morning"] {
            record.caption = caption
            store.update(record)
        }

        #expect(changes == 0)
        #expect(store.selectedRecord?.caption == "A quiet morning")
        #expect(store.mapObservation.snapshot.places.first?.cover.placeName == "")
        store.close()
        #expect(changes > 0)
        #expect(store.mapObservation.snapshot.places.first?.cover.placeName == "Waterfront")
        #expect(store.mapObservation.snapshot.selectedID == nil)
        #expect(store.records.first?.caption == "A quiet morning")
    }

    @Test
    func mediaUpdatesImmediatelyWithoutLeakingAnUncommittedName() throws {
        let fixture = makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        var record = try #require(store.selectedRecord)
        record.placeName = "Original place"
        store.update(record)
        store.close()
        store.select(record.id)

        var changes = 0
        let subscription = store.mapObservation.$snapshot.dropFirst().sink { _ in changes += 1 }
        defer { subscription.cancel() }
        record.placeName = "New name being typed"
        record.photos = [.init(url: URL(string: "https://example.com/preview.jpg")!)]
        store.update(record)

        #expect(changes == 1)
        #expect(store.mapObservation.snapshot.places.first?.cover.photos == record.photos)
        #expect(store.mapObservation.snapshot.places.first?.cover.placeName == "Original place")
        #expect(store.mapObservation.snapshot.selectedID == record.id)
        store.close()
        #expect(store.mapObservation.snapshot.places.first?.cover.placeName == "New name being typed")
    }

    @Test
    func selectionAndUnnamedDraftRemovalReachMapImmediately() throws {
        let fixture = makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        var first = try #require(store.selectedRecord)
        first.placeName = "First place"
        store.update(first)
        store.close()
        store.openNew(at: .init(latitude: 47.61, longitude: -122.34))
        var second = try #require(store.selectedRecord)
        second.placeName = "Second place"
        store.update(second)
        store.close()

        store.select(first.id)
        #expect(store.mapObservation.snapshot.selectedID == first.id)
        #expect(store.mapObservation.snapshot.places.first(where: \.isSelected)?.cover.id == first.id)
        store.select(second.id)
        #expect(store.mapObservation.snapshot.selectedID == second.id)
        #expect(store.mapObservation.snapshot.places.filter(\.isSelected).count == 1)

        store.openNew(at: .init(latitude: 47.62, longitude: -122.35))
        let temporary = try #require(store.selectedRecord)
        #expect(store.mapObservation.snapshot.places.count == 3)
        #expect(store.mapObservation.snapshot.selectedID == temporary.id)
        store.close()
        #expect(store.mapObservation.snapshot.places.count == 2)
        #expect(!store.mapObservation.snapshot.locationIDs.contains(temporary.locationID))
        #expect(!store.mapObservation.snapshot.hasSelection)
    }

    private func makeStore() -> (store: MapEditablePostPreviewStore, cleanup: () -> Void) {
        let suite = "MapEditablePostMapSnapshotTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let store = MapEditablePostPreviewStore(defaults: defaults)
        store.configure(accountID: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!)
        return (store, { defaults.removePersistentDomain(forName: suite) })
    }
}
#endif
