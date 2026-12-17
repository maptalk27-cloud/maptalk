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
        let reopened = MapEditablePostPreviewStore(defaults: fixture.defaults)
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
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded(expected))
    }

    @Test
    func importedPublishedHistoryKeepsItsAudienceAndCanMoveWithoutEditingTheOriginal() throws {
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
        let moved = try #require(fixture.store.records.first(where: { $0.id == original.id }))
        #expect(moved.caption == original.caption && moved.audience == .publicAll)
        #expect(moved.createdAt == original.createdAt && moved.photos == original.photos)
        #expect(moved.latitude == point.latitude && moved.locationID != original.locationID)
        #expect(history.previousPosts[0].visibility == .friendsOnly)
        #expect(history.previousPosts[1].visibility == .publicAll)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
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
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([original]))
    }

    @Test
    func closingAndRelaunchingKeepsNineMediaPostAsPreferredCover() throws {
        let photoPost = record(id: 1, time: 100, mediaCount: 9)
        let textPost = record(id: 2, time: 200, caption: "Text-only post")
        let newerEmptyPost = record(id: 3, time: 300)
        let original = [photoPost, textPost, newerEmptyPost]
        let fixture = try makeStore(records: original)
        defer { fixture.cleanup() }
        let store = fixture.store

        // Legacy data has no preference: a newer empty record must not hide
        // the actual nine-media Post that is still present at this place.
        #expect(store.mapObservation.snapshot.places.first?.cover.id == photoPost.id)
        store.select(photoPost.id)
        store.close()
        #expect(store.mapObservation.snapshot.places.first?.cover.id == photoPost.id)
        #expect(store.mapObservation.snapshot.places.first?.cover.photos.count == 9)
        let reopened = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reopened.configure(accountID: accountID)
        #expect(reopened.mapObservation.snapshot.places.first?.cover.id == photoPost.id)
        #expect(reopened.records.map(\.createdAt) == original.map(\.createdAt))
        #expect(reopened.records.map(\.photos.count) == [9, 0, 0])

        // Intentionally opening a text-only record still wins over the legacy
        // fallback and survives another close/relaunch without changing dates.
        reopened.select(textPost.id)
        reopened.close()
        let textReopened = MapEditablePostPreviewStore(defaults: fixture.defaults)
        textReopened.configure(accountID: accountID)
        #expect(textReopened.mapObservation.snapshot.places.first?.cover.id == textPost.id)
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
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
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

        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(Set(reloaded.records.map(\.id)) == [mediaDraft.id, textDraft.id])
        #expect(reloaded.records.first(where: { $0.id == mediaDraft.id })?.photos == mediaDraft.photos)
        #expect(reloaded.records.first(where: { $0.id == textDraft.id })?.caption == textDraft.caption)
    }

    @Test
    func samePlacePagingVisitsExistingSiblingsBeforeCreatingAPrivateDraft() throws {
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
        _ = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        let draft = try #require(store.selectedRecord)
        #expect(draft.id != newer.id)
        #expect(draft.locationID == newer.locationID)
        #expect(draft.latitude == newer.latitude)
        #expect(draft.longitude == newer.longitude)
        #expect(draft.placeName == newer.placeName)
        #expect(draft.audience == .privateOnly)
        #expect(draft.caption.isEmpty && draft.photos.isEmpty)
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.records.count == 3)
        #expect(store.records.first(where: { $0.id == older.id })?.photos == older.photos)
        #expect(store.records.first(where: { $0.id == newer.id })?.createdAt == newer.createdAt)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: 1))
        #expect(store.selectedID == newer.id)
        #expect(store.records.count == 3)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.selectedID == draft.id)
        store.close()
        #expect(store.records.count == 2)
    }

    @Test
    func untouchedAddedDraftClosesBackToOldCoverAndNeverPersists() throws {
        let old = record(id: 1, time: 100, mediaCount: 9)
        let legacyEmpty = record(id: 2, time: 50)
        let fixture = try makeStore(records: [legacyEmpty, old])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(old.id)
        _ = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        let draft = try #require(store.selectedRecord)
        var whitespaceDraft = draft
        whitespaceDraft.caption = " \n "
        store.update(whitespaceDraft)
        store.close()
        #expect(Set(store.records.map(\.id)) == [legacyEmpty.id, old.id])
        #expect(store.mapObservation.snapshot.places.first?.cover.id == old.id)
        #expect(store.mapObservation.snapshot.places.first?.cover.photos.count == 9)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(Set(reloaded.records.map(\.id)) == [legacyEmpty.id, old.id])
        #expect(reloaded.mapObservation.snapshot.places.first?.cover.id == old.id)
        #expect(!reloaded.records.contains(where: { $0.id == draft.id }))
    }

    @Test
    func addedDraftMediaPersistsImmediatelyAndTextCommitsOnNavigation() throws {
        let old = record(id: 1, time: 100, mediaCount: 9)
        let fixture = try makeStore(records: [old])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(old.id)
        _ = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        var mediaDraft = try #require(store.selectedRecord)
        mediaDraft.photos = [.init(url: URL(string: "https://example.com/new-photo.jpg")!)]
        store.update(mediaDraft)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(reloaded.records.first(where: { $0.id == mediaDraft.id })?.photos == mediaDraft.photos)
        #expect(reloaded.mapObservation.snapshot.places.first?.cover.id == mediaDraft.id)
        #expect(reloaded.records.first(where: { $0.id == old.id })?.photos == old.photos)

        _ = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        var textDraft = try #require(store.selectedRecord)
        textDraft.caption = "A new moment at the same place"
        store.update(textDraft)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: 1))
        #expect(store.selectedID == mediaDraft.id)
        let textReloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        textReloaded.configure(accountID: accountID)
        #expect(textReloaded.records.first(where: { $0.id == textDraft.id })?.caption == textDraft.caption)
        #expect(textReloaded.records.count == 3)
    }

    @Test
    func preparedPagerDraftRetainsItsIdentityWithoutChangingMapCoverCountOrOrder() throws {
        let old = record(id: 1, time: 100, mediaCount: 9)
        var otherPlace = record(id: 2, time: 200, mediaCount: 1)
        otherPlace.locationID = UUID()
        let fixture = try makeStore(records: [old, otherPlace])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(old.id)
        let mapOrder = store.mapObservation.snapshot.places.map(\.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        #expect(store.selectedID == old.id)
        #expect(store.isTransientDraft(draftID))
        let pageIDs = store.recordsAtSelectedPlace.map(\.id)
        #expect(pageIDs == [draftID, old.id])
        #expect(store.mapObservation.snapshot.places.map(\.id) == mapOrder)

        store.select(draftID)
        let selected = store.mapObservation.snapshot.places.first { $0.isSelected }
        let selectedPlace = try #require(selected)
        #expect(store.mapObservation.snapshot.selectedID == draftID)
        #expect(selectedPlace.id == old.locationID)
        #expect(selectedPlace.cover.id == old.id)
        #expect(selectedPlace.count == 1)
        #expect(store.mapObservation.snapshot.places.map(\.id) == mapOrder)
        store.select(old.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == pageIDs)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        store.select(draftID)
        #expect(store.recordsAtSelectedPlace.map(\.id) == pageIDs)

        let whileOpen = MapEditablePostPreviewStore(defaults: fixture.defaults)
        whileOpen.configure(accountID: accountID)
        #expect(!whileOpen.records.contains(where: { $0.id == draftID }))
        store.close()
        #expect(!store.records.contains(where: { $0.id == draftID }))
        #expect(store.mapObservation.snapshot.places.first(where: { $0.id == old.locationID })?.cover.id == old.id)
    }

    @Test
    func preparedDraftCommitsOnceAndNextPreparationDoesNotChangeSelection() throws {
        let old = record(id: 1, time: 100, mediaCount: 1)
        let fixture = try makeStore(records: [old])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(old.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        store.select(draftID)
        var draft = try #require(store.selectedRecord)
        draft.caption = "Another moment"
        store.update(draft)
        #expect(!store.isTransientDraft(draftID))
        #expect(store.mapObservation.snapshot.places.first?.count == 2)
        #expect(store.mapObservation.snapshot.places.first?.cover.id == draftID)
        let nextDraftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(nextDraftID != draftID)
        #expect(store.selectedID == draftID)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == nextDraftID)
        #expect(store.mapObservation.snapshot.places.first?.count == 2)
        store.close()
        #expect(Set(store.records.map(\.id)) == [old.id, draftID])
    }

    @Test
    func preparingAddsDistinctLeadingDraftBeforeLegacyEmptyPage() throws {
        let old = record(id: 1, time: 100, mediaCount: 1)
        let legacyEmpty = record(id: 2, time: 200)
        let fixture = try makeStore(records: [old, legacyEmpty])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(old.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(draftID != legacyEmpty.id)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        #expect(!store.isTransientDraft(legacyEmpty.id))
        #expect(store.isTransientDraft(draftID))
        #expect(store.recordsAtSelectedPlace.map(\.id) == [draftID, legacyEmpty.id, old.id])
        #expect(store.selectedID == old.id)
        #expect(store.mapObservation.snapshot.places.first?.count == 2)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.selectedID == legacyEmpty.id)
        #expect(store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.selectedID == draftID)
        #expect(store.selectedRecord?.audience == .privateOnly)
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        #expect(store.records.count == 3)
        store.close()
        #expect(Set(store.records.map(\.id)) == [old.id, legacyEmpty.id])
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(Set(reloaded.records.map(\.id)) == [old.id, legacyEmpty.id])
    }

    @Test
    func mapOpeningUsesNewestPostAndEditingDoesNotReorderExistingPosts() throws {
        let older = record(id: 1, time: 100, mediaCount: 9)
        let newer = record(id: 2, time: 200, caption: "Newer")
        let newest = record(id: 3, time: 300)
        let fixture = try makeStore(records: [older, newer, newest])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(older.id)
        store.close()
        #expect(store.mapObservation.snapshot.places.first?.cover.id == older.id)
        store.openLatestRecordAtPlace(containing: older.id)
        #expect(store.selectedID == newest.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [newest.id, newer.id, older.id])

        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        store.select(older.id)
        var edited = try #require(store.selectedRecord)
        edited.caption = "Edited today without changing publication time"
        edited.createdAt = .distantFuture
        store.update(edited)
        store.commitPendingEdits()
        #expect(store.selectedRecord?.createdAt == older.createdAt)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [draftID, newest.id, newer.id, older.id])
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        store.openLatestRecordAtPlace(containing: draftID)
        #expect(store.selectedID == newest.id)

        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        reloaded.openLatestRecordAtPlace(containing: older.id)
        #expect(reloaded.selectedID == newest.id)
        #expect(reloaded.records.first(where: { $0.id == older.id })?.caption == edited.caption)
        #expect(reloaded.records.first(where: { $0.id == older.id })?.photos == older.photos)
        #expect(reloaded.records.first(where: { $0.id == older.id })?.createdAt == older.createdAt)
        #expect(!reloaded.records.contains(where: { $0.id == draftID }))
    }

    @Test
    func historyOpeningSelectsNewestLocalPostInsteadOfRememberedOrSourceCover() throws {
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
        store.openLatestRecordAtPlace(containing: imported)
        #expect(store.selectedID == latestLocal.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [latestLocal.id, newer.id, older.id])
        #expect(store.records.count == 3)
    }

    @Test
    func leadingPreparationReusesFreshEmptyLocationWithoutDuplicatingIt() throws {
        let fixture = try makeStore()
        defer { fixture.cleanup() }
        let store = fixture.store
        store.openNew(at: coordinate)
        let originalID = try #require(store.selectedID)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == originalID)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == originalID)
        #expect(store.records.count == 1)
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: 1))
        store.close()
        #expect(store.records.isEmpty)
    }

    @Test
    func movingOnePostSplitsItsGroupWithoutMovingSiblingOrOldDraft() throws {
        let moved = record(id: 1, time: 100, caption: "Keep this moment", mediaCount: 2)
        let sibling = record(id: 2, time: 200, mediaCount: 1)
        let fixture = try makeStore(records: [moved, sibling])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(moved.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        let oldDraft = try #require(store.records.first(where: { $0.id == draftID }))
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
        #expect(try encoded(store.records.filter { $0.id == draftID }) == encoded([oldDraft]))
        #expect(store.mapObservation.snapshot.places.count == 2)
        #expect(store.mapObservation.snapshot.recordIDs == [moved.id, sibling.id])
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([expected, sibling]))
    }

    @Test
    func singletonMoveKeepsIdentityMetadataAndMovesItsPreparedPage() throws {
        var original = record(id: 1, time: 100, caption: "Original caption", mediaCount: 3)
        original.photos[1].videoURL = URL(string: "https://example.com/original-video.mp4")!
        original.audience = .friends
        let fixture = try makeStore(records: [original])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(original.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        let destination = CLLocationCoordinate2D(latitude: 21.276, longitude: -157.826)
        store.movePost(original.id, to: destination)
        var expected = original
        expected.audience = .privateOnly
        expected.latitude = destination.latitude
        expected.longitude = destination.longitude
        #expect(try encoded(store.records.filter { $0.id == original.id }) == encoded([expected]))
        #expect(store.selectedID == original.id)
        let draft = try #require(store.records.first(where: { $0.id == draftID }))
        #expect(draft.locationID == original.locationID)
        #expect(draft.latitude == destination.latitude && draft.longitude == destination.longitude)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([expected]))
    }

    @Test
    func joiningUsesTargetPinWithoutRenamingOrChangingChronologicalOrder() throws {
        let source = record(id: 1, time: 100, caption: "Source", mediaCount: 2)
        let sibling = record(id: 2, time: 200, mediaCount: 1)
        var target = record(id: 3, time: 300, caption: "Target", mediaCount: 1)
        target.locationID = UUID()
        target.latitude = 21.276
        target.longitude = -157.826
        target.placeName = "A different place name"
        let fixture = try makeStore(records: [source, sibling, target])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(source.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        store.movePost(source.id, to: .init(latitude: 48.8566, longitude: 2.3522), joining: target.locationID)
        var expected = source
        expected.locationID = target.locationID
        expected.latitude = target.latitude
        expected.longitude = target.longitude
        #expect(try encoded(store.records.filter { $0.id == source.id }) == encoded([expected]))
        #expect(try encoded(store.records.filter { $0.id == sibling.id || $0.id == target.id }) == encoded([sibling, target]))
        #expect(store.selectedID == source.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [target.id, source.id])
        #expect(store.records.first(where: { $0.id == draftID })?.locationID == sibling.locationID)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded([expected, sibling, target]))
    }

    @Test
    func singletonJoinRecreatesBlankPageAndKeepsAnUnnamedPostsOwnName() throws {
        var source = record(id: 1, time: 100, caption: "An unnamed note", mediaCount: 1)
        source.placeName = ""
        var target = record(id: 2, time: 200, mediaCount: 1)
        target.locationID = UUID()
        target.latitude = 21.276
        target.longitude = -157.826
        let fixture = try makeStore(records: [source, target])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(source.id)
        let oldDraftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        store.movePost(source.id, to: target.coordinate, joining: target.locationID)
        #expect(store.selectedID == source.id)
        #expect(store.selectedRecord?.placeName == "")
        #expect(!store.records.contains(where: { $0.id == oldDraftID }))
        let newDraftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        #expect(newDraftID != oldDraftID)
        #expect(store.records.first(where: { $0.id == newDraftID })?.locationID == target.locationID)
        #expect(store.mapObservation.snapshot.places.count == 1)
        #expect(store.mapObservation.snapshot.places.first?.count == 2)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(reloaded.records.first(where: { $0.id == source.id })?.placeName == "")
        #expect(try encoded(reloaded.records.filter { $0.id == target.id }) == encoded([target]))
    }

    @Test
    func invalidMovesAndTransientSourcesOrTargetsAreIgnored() throws {
        let original = record(id: 1, time: 100, mediaCount: 1)
        let fixture = try makeStore(records: [original])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(original.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        let before = try encoded(store.records)
        store.movePost(UUID(), to: coordinate)
        store.movePost(original.id, to: .init(latitude: .nan, longitude: 0))
        store.movePost(original.id, to: .init(latitude: 91, longitude: 0))
        store.movePost(original.id, to: coordinate, joining: UUID())
        store.movePost(draftID, to: .init(latitude: 21, longitude: -157))
        #expect(try encoded(store.records) == before)
        store.openNew(at: .init(latitude: 21, longitude: -157))
        let emptyPin = try #require(store.selectedRecord)
        let withEmptyPin = try encoded(store.records)
        store.movePost(original.id, to: emptyPin.coordinate, joining: emptyPin.locationID)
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
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        let foreign = record(id: 7, time: 700).mapPost(ownerID: UUID())
        let history = MapTalkPostLocationChoice(id: "history",
            selection: .init(coordinate: coordinate, title: "Seattle Waterfront", locationID: locationID),
            distanceMeters: 0, category: nil,
            previousPosts: sources.map { $0.mapPost(ownerID: accountID) } + [sources[0].mapPost(ownerID: accountID), foreign])
        #expect(store.importHistory(history) == sources[4].id)
        #expect(store.selectedID == unrelated.id)
        #expect(store.records.filter { !store.isTransientDraft($0.id) }.count == 6)
        #expect(store.records.contains(where: { $0.id == draftID }))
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
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(reloaded.records.count == 6)
        #expect(try encoded(reloaded.records.filter { $0.id == moved.id }) == encoded([moved]))
        #expect(try encoded(reloaded.records.filter { $0.id == unrelated.id }) == encoded([unrelated]))
    }

    @Test
    func movingWholePlaceKeepsEveryPostAndPreparedPageTogether() throws {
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
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        store.select(draftID)
        let before = store.records
        let destination = CLLocationCoordinate2D(latitude: 21.276, longitude: -157.826)
        store.movePlace(locationID, to: destination)
        let expected = before.map { record in
            var copy = record
            if copy.locationID == locationID {
                copy.latitude = destination.latitude
                copy.longitude = destination.longitude
            }
            return copy
        }
        #expect(try encoded(store.records) == encoded(expected))
        #expect(store.selectedID == draftID)
        #expect(store.ensureLeadingDraftAtSelectedPlace() == draftID)
        #expect(store.mapObservation.snapshot.places.count == 2)
        #expect(store.mapObservation.snapshot.places.first(where: { $0.id == locationID })?.count == 2)
        #expect(store.mapObservation.snapshot.places.first(where: { $0.id == locationID })?.isSelected == true)
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded(expected.filter { $0.id != draftID }))
    }

    @Test(arguments: [false, true])
    func mergingWholePlacesPreservesSelectionAndOneDisposableDraft(selectBlank: Bool) throws {
        let sourceFirst = record(id: 1, time: 100, caption: "First", mediaCount: 2)
        var sourceSecond = record(id: 2, time: 200, caption: "Second", mediaCount: 1)
        sourceSecond.placeName = "Source second name"
        sourceSecond.audience = .publicAll
        var targetFirst = record(id: 3, time: 300, caption: "Third", mediaCount: 1)
        targetFirst.locationID = UUID()
        targetFirst.latitude = 21.276
        targetFirst.longitude = -157.826
        targetFirst.placeName = "Target first name"
        var targetSecond = record(id: 4, time: 400, caption: "Fourth", mediaCount: 1)
        targetSecond.locationID = targetFirst.locationID
        targetSecond.latitude = targetFirst.latitude
        targetSecond.longitude = targetFirst.longitude
        targetSecond.placeName = "Target second name"
        let originals = [sourceFirst, sourceSecond, targetFirst, targetSecond]
        let fixture = try makeStore(records: originals)
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(sourceFirst.id)
        let sourceDraftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        // Keep both prepared pages alive to exercise merge reconciliation.
        store.selectedID = targetFirst.id
        let targetDraftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        let selectedID = selectBlank ? sourceDraftID : sourceSecond.id
        store.selectedID = selectedID
        store.movePlace(locationID, to: .init(latitude: 48.8566, longitude: 2.3522), joining: targetFirst.locationID)
        let expected = originals.map { record in
            var copy = record
            copy.audience = .privateOnly
            if copy.locationID == locationID {
                copy.locationID = targetFirst.locationID
                copy.latitude = targetFirst.latitude
                copy.longitude = targetFirst.longitude
            }
            return copy
        }
        #expect(try encoded(store.records.filter { !store.isTransientDraft($0.id) }) == encoded(expected))
        #expect(store.selectedID == selectedID)
        #expect(store.selectedRecord?.locationID == targetFirst.locationID)
        let retainedDraftID = selectBlank ? sourceDraftID : targetDraftID
        #expect(store.records.filter { store.isTransientDraft($0.id) }.map(\.id) == [retainedDraftID])
        #expect(store.ensureLeadingDraftAtSelectedPlace() == retainedDraftID)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [retainedDraftID, targetSecond.id, targetFirst.id, sourceSecond.id, sourceFirst.id])
        #expect(store.mapObservation.snapshot.places.count == 1)
        #expect(store.mapObservation.snapshot.places.first?.count == 4)
        #expect(store.mapObservation.snapshot.recordIDs == Set(originals.map(\.id)))
        let reloaded = MapEditablePostPreviewStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID)
        #expect(try encoded(reloaded.records) == encoded(expected))
    }

    @Test
    func wholePlaceSameSourceJoinAndInvalidMovesDoNotWrite() throws {
        let first = record(id: 1, time: 100, mediaCount: 1)
        let second = record(id: 2, time: 200, mediaCount: 1)
        let fixture = try makeStore(records: [first, second])
        defer { fixture.cleanup() }
        let store = fixture.store
        store.select(second.id)
        let draftID = try #require(store.ensureLeadingDraftAtSelectedPlace())
        let before = try encoded(store.records)
        let key = "maptalk.mock.inline-post-editor.v1.\(accountID.uuidString)"
        let savedBefore = fixture.defaults.data(forKey: key)
        store.movePlace(locationID, to: .init(latitude: 21, longitude: -157), joining: locationID)
        store.movePlace(locationID, to: coordinate)
        store.movePlace(locationID, to: .init(latitude: .nan, longitude: 0))
        store.movePlace(locationID, to: coordinate, joining: UUID())
        store.movePlace(UUID(), to: coordinate)
        #expect(try encoded(store.records) == before)
        #expect(store.selectedID == second.id)
        #expect(store.records.contains(where: { $0.id == draftID }))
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
        (store: MapEditablePostPreviewStore, defaults: UserDefaults, cleanup: () -> Void) {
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
        let store = MapEditablePostPreviewStore(defaults: defaults)
        store.configure(accountID: accountID)
        return (store, defaults, { defaults.removePersistentDomain(forName: suite) })
    }
}
#endif
