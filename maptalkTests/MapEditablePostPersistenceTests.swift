#if DEBUG && targetEnvironment(simulator)
import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
struct MapEditablePostPersistenceTests {
    private let accountID = UUID(uuidString: "00000000-0000-0000-0000-000000000009")!
    private let locationID = UUID(uuidString: "00000000-0000-0000-0000-000000043500")!
    private let coordinate = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)

    @Test func bubbleOnlyDraftSurvivesCloseAndRelaunchWithoutTurningIntoATextPost() throws {
        let fixture = try makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        var item = try #require(store.selectedRecord)
        let bubbles = [MapPostInlineBubble(offset: 0, memberIds: [UUID(), UUID()])]
        item.inlineBubbles = bubbles
        store.update(item)
        store.close()
        let reopened = MapPostStore(defaults: fixture.defaults)
        reopened.configure(accountID: accountID)
        let saved = try #require(reopened.records.first { $0.id == item.id })
        #expect(saved.caption.isEmpty)
        #expect(saved.inlineBubbles == bubbles)
        #expect(!saved.isPlacementOnly)
    }

    @Test
    func legacyAudiencesBecomePrivateWithoutChangingOtherSavedFields() throws {
        var friends = record(id: 1, time: 100, caption: "Friends legacy copy", mediaCount: 2)
        friends.audience = .friends
        var published = record(id: 2, time: 200, caption: "Public legacy copy", mediaCount: 1)
        published.audience = .publicAll
        let fixture = try makeStore(records: [friends, published])
        defer { fixture.cleanup() }
        let expected = [friends, published].map { record in
            var copy = record
            copy.audience = .privateOnly
            return copy
        }
        #expect(try encoded(fixture.store.records) == encoded(expected))
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded(expected))
    }

    @Test
    func onlyMyMapCanRepositionImportedPublishedHistoryWithoutEditingContent() throws {
        let originals = [record(id: 1, time: 100, mediaCount: 1), record(id: 2, time: 200, mediaCount: 2)]
        var sources = originals.map { $0.mapPost(ownerID: accountID) }
        sources[0].visibility = .friendsOnly
        sources[1].visibility = .publicAll
        let history = MapTalkPostLocationChoice(id: "private-copy",
            selection: .init(coordinate: coordinate, title: originals[0].placeName,
                             locationName: originals[0].placeName, locationID: locationID),
            distanceMeters: 0, category: nil, previousPosts: sources)
        let fixture = try makeStore()
        defer { fixture.cleanup() }
        #expect(fixture.store.importHistory(history) == sources[1].id)
        #expect(fixture.store.records.map(\.audience) == [.publicAll, .friends])
        #expect(fixture.store.records.map(\.id) == sources.reversed().map(\.id))
        let original = try #require(fixture.store.records.first)
        var edit = original
        edit.caption = "Should not be written"
        edit.audience = .privateOnly
        fixture.store.update(edit)
        #expect(!fixture.store.canDeleteEntry(original.id))
        #expect(!fixture.store.deleteNotebookEntry(original.id))
        let point = CLLocationCoordinate2D(latitude: 47.608, longitude: -122.34)
        fixture.store.movePost(original.id, to: point)
        #expect(fixture.store.records.first { $0.id == original.id } == original)
        let moved = try #require(fixture.store.movePost(original.id, to: point, isDraft: false))
        #expect(moved.caption == original.caption && moved.audience == .publicAll)
        #expect(moved.createdAt == original.createdAt && moved.photos == original.photos)
        #expect(moved.latitude == point.latitude && moved.locationID != original.locationID)
        #expect(fixture.store.records.first { $0.id == original.id } == moved)
        #expect(history.previousPosts[0].visibility == .friendsOnly)
        #expect(history.previousPosts[1].visibility == .publicAll)
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded(fixture.store.records))
    }

    @Test
    func attemptedAudienceChangesAndLegacyRenderProjectionsStayPrivate() throws {
        let original = record(id: 1, time: 100, caption: "Keep the content", mediaCount: 1)
        let fixture = try makeStore(records: [original])
        defer { fixture.cleanup() }
        fixture.store.select(original.id)
        for audience in [MapEditablePostAudience.friends, .publicAll] {
            var edited = try #require(fixture.store.selectedRecord)
            edited.audience = audience
            #expect(edited.mapPost(ownerID: accountID).visibility == .privateOnly)
            fixture.store.update(edited)
            #expect(try encoded(fixture.store.records) == encoded([original]))
        }
        fixture.store.commitPendingEdits()
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([original]))
    }

    @Test
    func closingAndRelaunchingKeepsEachPostAndItsOwnMedia() throws {
        let photoPost = record(id: 1, time: 100, mediaCount: 9)
        let textPost = record(id: 2, time: 200, caption: "Text-only post")
        let newerEmptyPost = record(id: 3, time: 300)
        let original = [photoPost, textPost, newerEmptyPost]
        let fixture = try makeStore(records: original)
        defer { fixture.cleanup() }
        let store = fixture.store

        #expect(store.mapObservation.snapshot.recordIDs == Set(original.map(\.id)))
        store.select(photoPost.id)
        store.close()
        #expect(store.mapObservation.snapshot.records.first { $0.id == photoPost.id }?.photos.count == 9)
        let reopened = MapPostStore(defaults: fixture.defaults)
        reopened.configure(accountID: accountID)
        #expect(reopened.mapObservation.snapshot.recordIDs == Set(original.map(\.id)))
        #expect(reopened.records.map(\.createdAt) == original.map(\.createdAt))
        #expect(reopened.records.map(\.photos.count) == [9, 0, 0])

        reopened.select(textPost.id)
        reopened.close()
        let textReopened = MapPostStore(defaults: fixture.defaults)
        textReopened.configure(accountID: accountID)
        #expect(textReopened.mapObservation.snapshot.recordIDs.contains(textPost.id))
        #expect(textReopened.records.map(\.createdAt) == original.map(\.createdAt))
    }

    @Test
    func mediaMutationPersistsImmediatelyWithoutClosingTheEditor() throws {
        let fixture = try makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        var draft = try #require(store.selectedRecord)
        draft.placeName = "  \n "
        draft.photos = [.init(url: URL(string: "https://example.com/chosen-photo.jpg")!)]
        store.update(draft)

        // No close, delay, run-loop tick, or Save action occurs before reload.
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        let saved = try #require(reloaded.records.first(where: { $0.id == draft.id }))
        #expect(saved.photos == draft.photos)
        #expect(saved.placeName.isEmpty)
        #expect(saved.createdAt == draft.createdAt)
        #expect(saved.latitude == draft.latitude)
        #expect(saved.longitude == draft.longitude)
        #expect(store.selectedID == draft.id)
    }

    @Test
    func unnamedContentSurvivesWhileWhollyEmptyPinsAreDiscarded() throws {
        let fixture = try makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        var mediaDraft = try #require(store.selectedRecord)
        mediaDraft.photos = [.init(url: URL(string: "https://example.com/photo.jpg")!)]
        store.update(mediaDraft)
        store.close()

        store.openNew(at: coordinate)
        var textDraft = try #require(store.selectedRecord)
        textDraft.caption = "A note without a place name"
        store.update(textDraft)
        store.close()

        store.openNew(at: coordinate)
        var emptyDraft = try #require(store.selectedRecord)
        emptyDraft.placeName = " \n "
        emptyDraft.caption = "  "
        store.update(emptyDraft)
        store.close()

        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(Set(reloaded.records.map(\.id)) == [mediaDraft.id, textDraft.id])
        #expect(reloaded.records.first(where: { $0.id == mediaDraft.id })?.photos == mediaDraft.photos)
        #expect(reloaded.records.first(where: { $0.id == textDraft.id })?.caption == textDraft.caption)
    }

    @Test
    func samePlacePagingStopsAtExistingPostsWithoutCreatingAnything() throws {
        let older = record(id: 1, time: 100, mediaCount: 9)
        var newer = record(id: 2, time: 200, caption: "Another moment")
        newer.audience = .publicAll
        let fixture = try makeStore(records: [older, newer])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(older.id)
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: 1))
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.selectedID == newer.id)
        #expect(store.records.count == 2)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: 1))
        #expect(store.selectedID == older.id)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.selectedID == newer.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [newer.id, older.id])
        #expect(store.mapObservation.snapshot.records.count == 2)
        store.close()
        #expect(store.records.count == 2)
    }

    @Test
    func mapOpeningUsesTappedPostAndEditingDoesNotReorderExistingPosts() throws {
        let older = record(id: 1, time: 100, mediaCount: 9)
        let newer = record(id: 2, time: 200, caption: "Newer")
        let newest = record(id: 3, time: 300)
        let fixture = try makeStore(records: [older, newer, newest])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(older.id)
        store.close()
        store.select(older.id)
        #expect(store.selectedID == older.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [newest.id, newer.id, older.id])

        var edited = try #require(store.selectedRecord)
        edited.caption = "Edited today without changing publication time"
        edited.createdAt = .distantFuture
        store.update(edited)
        store.commitPendingEdits()
        #expect(store.selectedRecord?.createdAt == older.createdAt)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [newest.id, newer.id, older.id])
        #expect(store.selectedID == older.id)

        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        reloaded.select(older.id)
        #expect(reloaded.selectedID == older.id)
        #expect(reloaded.records.first(where: { $0.id == older.id })?.caption == edited.caption)
        #expect(reloaded.records.first(where: { $0.id == older.id })?.photos == older.photos)
        #expect(reloaded.records.first(where: { $0.id == older.id })?.createdAt == older.createdAt)
    }

    @Test
    func historyOpeningKeepsTheImportedSelection() throws {
        let older = record(id: 1, time: 100, mediaCount: 1)
        let newer = record(id: 2, time: 200, caption: "Newer source Post")
        let latestLocal = record(id: 3, time: 300, caption: "Newest local Post")
        let fixture = try makeStore(records: [older, newer, latestLocal])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(older.id)
        store.close()
        let history = MapTalkPostLocationChoice(id: "history",
            selection: .init(coordinate: coordinate, title: older.placeName,
                             locationName: older.placeName, locationID: locationID),
            distanceMeters: 0, category: nil,
            previousPosts: [older.mapPost(ownerID: accountID), newer.mapPost(ownerID: accountID)])
        let imported = try #require(store.importHistory(history))
        store.select(imported)
        #expect(store.selectedID == newer.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [latestLocal.id, newer.id, older.id])
        #expect(store.records.count == 3)
    }

    @Test
    func longPressCreatesOnlyOneEmptyLocation() throws {
        let fixture = try makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        #expect(store.selectedID != nil)
        #expect(store.records.count == 1)
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: 1))
        store.close()
        #expect(store.records.isEmpty)
    }

    @Test
    func movingOnePostSplitsItsGroupWithoutMovingSibling() throws {
        let moved = record(id: 1, time: 100, caption: "Keep this moment", mediaCount: 2)
        let sibling = record(id: 2, time: 200, mediaCount: 1)
        let fixture = try makeStore(records: [moved, sibling])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(moved.id)
        let destination = CLLocationCoordinate2D(latitude: 47.62, longitude: -122.35)
        store.movePost(moved.id, to: destination)
        let result = try #require(store.selectedRecord)
        #expect(result.id == moved.id && result.locationID != moved.locationID)
        var expected = moved
        expected.locationID = result.locationID
        expected.latitude = destination.latitude
        expected.longitude = destination.longitude
        #expect(try encoded([result]) == encoded([expected]))
        #expect(try encoded(store.records.filter { $0.id == sibling.id }) == encoded([sibling]))
        #expect(store.mapObservation.snapshot.records.count == 2)
        #expect(store.mapObservation.snapshot.recordIDs == [moved.id, sibling.id])
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([expected, sibling]))
    }

    @Test
    func singletonMoveKeepsIdentityAndMetadata() throws {
        var original = record(id: 1, time: 100, caption: "Original caption", mediaCount: 3)
        original.photos[1].videoURL = URL(string: "https://example.com/original-video.mp4")!
        original.audience = .friends
        let fixture = try makeStore(records: [original])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(original.id)
        let destination = CLLocationCoordinate2D(latitude: 21.276, longitude: -157.826)
        store.movePost(original.id, to: destination)
        var expected = original
        expected.audience = .privateOnly
        expected.latitude = destination.latitude
        expected.longitude = destination.longitude
        #expect(try encoded(store.records.filter { $0.id == original.id }) == encoded([expected]))
        #expect(store.selectedID == original.id)
        #expect(store.records.count == 1)
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([expected]))
    }

    @Test
    func invalidMovesAndEmptyPinsAreIgnored() throws {
        let original = record(id: 1, time: 100, mediaCount: 1)
        let fixture = try makeStore(records: [original])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(original.id)
        let before = try encoded(store.records)
        store.movePost(UUID(), to: coordinate)
        store.movePost(original.id, to: .init(latitude: .nan, longitude: 0))
        store.movePost(original.id, to: .init(latitude: 91, longitude: 0))
        #expect(try encoded(store.records) == before)
        store.openNew(at: .init(latitude: 21, longitude: -157))
        let emptyPin = try #require(store.selectedRecord)
        let withEmptyPin = try encoded(store.records)
        store.movePost(emptyPin.id, to: coordinate)
        #expect(try encoded(store.records) == withEmptyPin)
    }

    @Test
    func historyImportCopiesAllOwnedPostsWithoutOpeningOrOverwritingLocalMoves() throws {
        let sources = (1...5).map { record(id: $0, time: Double($0 * 100), caption: "Source \($0)", mediaCount: 1) }
        var edited = sources[0]
        edited.caption = "Existing local edit"
        edited.placeName = "Only this local Post was renamed"
        var unrelated = record(id: 6, time: 600, caption: "Unrelated")
        unrelated.locationID = UUID()
        let fixture = try makeStore(records: [edited, unrelated])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(unrelated.id)
        let foreign = record(id: 7, time: 700).mapPost(ownerID: UUID())
        let history = MapTalkPostLocationChoice(id: "history",
            selection: .init(coordinate: coordinate, title: "Seattle Waterfront", locationID: locationID),
            distanceMeters: 0, category: nil,
            previousPosts: sources.map { $0.mapPost(ownerID: accountID) } + [sources[0].mapPost(ownerID: accountID), foreign])
        #expect(store.importHistory(history) == sources[4].id)
        #expect(store.selectedID == unrelated.id)
        #expect(store.records.count == 6)
        #expect(store.records.first(where: { $0.id == edited.id })?.caption == edited.caption)
        #expect(store.records.first(where: { $0.id == edited.id })?.placeName == edited.placeName)
        #expect(store.records.first(where: { $0.id == sources[1].id })?.placeName == sources[1].placeName)
        let destination = CLLocationCoordinate2D(latitude: 21.276, longitude: -157.826)
        store.movePost(sources[4].id, to: destination)
        let moved = try #require(store.records.first(where: { $0.id == sources[4].id }))
        #expect(store.importHistory(history) == moved.id)
        #expect(try encoded(store.records.filter { $0.id == moved.id }) == encoded([moved]))
        #expect(store.selectedID == unrelated.id)
        #expect(store.mapObservation.snapshot.recordIDs == Set(sources.map(\.id) + [unrelated.id]))
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(reloaded.records.count == 6)
        #expect(try encoded(reloaded.records.filter { $0.id == moved.id }) == encoded([moved]))
        #expect(try encoded(reloaded.records.filter { $0.id == unrelated.id }) == encoded([unrelated]))
    }

    @Test
    func movingPostPreservesMediaAndDoesNotMoveOtherPosts() throws {
        var first = record(id: 1, time: 100, caption: "First moment", mediaCount: 2)
        first.photos[1].videoURL = URL(string: "https://example.com/video.mp4")!
        var second = record(id: 2, time: 200, caption: "Second moment", mediaCount: 1)
        second.placeName = "Another name at this location"
        second.audience = .friends
        var unrelated = record(id: 3, time: 300, caption: "Other place", mediaCount: 1)
        unrelated.locationID = UUID()
        let fixture = try makeStore(records: [first, second, unrelated])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(first.id)
        let before = store.records
        let destination = CLLocationCoordinate2D(latitude: 21.276, longitude: -157.826)
        store.movePost(first.id, to: destination)
        var expected = before
        expected[0].locationID = try #require(store.selectedRecord?.locationID)
        #expect(expected[0].locationID != locationID)
        expected[0].latitude = destination.latitude
        expected[0].longitude = destination.longitude
        #expect(try encoded(store.records) == encoded(expected))
        #expect(store.mapObservation.snapshot.selectedID == first.id)
        #expect(store.mapObservation.snapshot.records.count == 3)
        let reloaded = MapPostStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded(expected))
    }

    @Test
    func unchangedAndInvalidPostMovesDoNotWrite() throws {
        let first = record(id: 1, time: 100, mediaCount: 1)
        let second = record(id: 2, time: 200, mediaCount: 1)
        let fixture = try makeStore(records: [first, second])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(second.id)
        let before = try encoded(store.records)
        let key = "maptalk.mock.inline-post-editor.v1.\(accountID.uuidString)"
        let savedBefore = fixture.defaults.data(forKey: key)
        store.movePost(second.id, to: coordinate)
        store.movePost(second.id, to: .init(latitude: .nan, longitude: 0))
        store.movePost(UUID(), to: coordinate)
        #expect(try encoded(store.records) == before)
        #expect(store.selectedID == second.id)
        #expect(fixture.defaults.data(forKey: key) == savedBefore)
    }

    private func encoded(_ records: [MapEditablePostRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(records)
    }


    private func record(id: Int, time: TimeInterval, caption: String = "", mediaCount: Int = 0) -> MapEditablePostRecord {
        .init(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", id))!,
            locationID: locationID, latitude: coordinate.latitude, longitude: coordinate.longitude,
            placeName: "Seattle Waterfront", caption: caption,
            photos: (0..<mediaCount).map { .init(url: URL(string: "https://example.com/photo-\($0).jpg")!) },
            audience: .privateOnly, createdAt: Date(timeIntervalSince1970: time))
    }

    private func makeStore(records: [MapEditablePostRecord] = []) throws ->
        (store: MapPostStore, defaults: UserDefaults, cleanup: () -> Void) {
        struct LegacyState: Encodable {
            let records: [MapEditablePostRecord]
            let didSeedDemo = false
        }
        let suite = "MapEditablePostPersistenceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        if !records.isEmpty {
            defaults.set(try JSONEncoder().encode(LegacyState(records: records)),
                         forKey: "maptalk.mock.inline-post-editor.v1.\(accountID.uuidString)")
        }
        let store = MapPostStore(defaults: defaults)
        store.configure(accountID: accountID)
        return (store, defaults, { defaults.removePersistentDomain(forName: suite) })
    }
}
#endif
