import Combine
import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
@Suite(.serialized)
struct PrivateMapPostEditorIntegrationTests {
    @Test(arguments: [PrivateEditorTransport.InlineACK.complete, .thin, .membersHidden, .detailOffline])
    func inlineBubblePublicationUsesAuthenticatedGroupsWithoutRepublishing(_ scenario: PrivateEditorTransport.InlineACK) async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.publicationAvailable = true
        c.fixture.inlineACK = scenario
        let member = c.fixture.record()
        var draft = c.fixture.record()
        draft.editRevision = 0
        let groups = [MapPostInlineBubble(offset: 0, memberIds: [member.id])]
        draft.inlineBubbles = groups
        draft.inlinePlaceCategories = [member.id.uuidString.lowercased(): "coffee"]
        try await c.seed([draft, member])

        let published = try await c.backend.changePostPublication(id: draft.id, expectedRevision: 0, visibility: "public")
        let permitted = scenario == .complete || scenario == .thin
        let expected = permitted ? groups : nil
        #expect(published.inlineBubbles == expected)
        #expect(c.backend.ownedMemories[draft.id]?.inlineBubbles == expected)
        let shown = try #require(c.backend.postFeedReels.value.first { $0.id == draft.id })
        #expect(shown.inlineBubbles == expected && shown.inlineBubbleBody == (permitted ? draft.caption : nil))
        let disk = try await BackendLocalStateDisk(directory: c.directory.appendingPathComponent("backend")).load()
        let stored = try #require(disk?.mine.first { $0.id == draft.id })
        #expect(stored.visibility == "public" && stored.inlineBubbles == expected && stored.editRevision == 1)
        #expect(c.fixture.inlineDetailReads == (scenario == .complete ? 0 : 1))
        #expect(c.fixture.publications.count == 1 && c.fixture.edits.isEmpty)

        let withdrawn = try await c.backend.changePostPublication(id: draft.id, expectedRevision: 1, visibility: "private")
        #expect(withdrawn.id == draft.id && withdrawn.createdAt == draft.createdAt && withdrawn.publishedAt == published.publishedAt)
        #expect(c.backend.postFeedReels.value.allSatisfy { $0.id != draft.id })
        #expect(c.fixture.publications.map(\.visibility) == ["public", "private"] && c.fixture.edits.isEmpty)
    }

    @Test
    func publicationUsesSavedContentAndUnpublishesTheSameOriginal() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let first = context.fixture.record(), untouched = context.fixture.record()
        context.fixture.publicationAvailable = true
        context.fixture.titlesAvailable = true
        try await context.seed([first, untouched])
        let editor = context.editor
        editor.select(first.id)
        var draft = try #require(editor.selectedRecord)
        draft.title = "Friday evening"
        draft.caption = "Final text, typed just before publishing."
        editor.update(draft)
        try await editor.changePublication(to: .publicAll, for: draft.id)
        #expect(context.fixture.edits.flatMap(\.posts).map(\.id) == [first.id])
        #expect(context.fixture.publications.map(\.expectedRevision) == [1])
        #expect(editor.selectedRecord?.id == first.id && editor.selectedRecord?.isPlacementOnly == true)
        let published = try #require(context.backend.postFeedReels.value.first { $0.id == first.id })
        #expect(published.message == "Friday evening\n" + draft.caption && published.visibility == .publicAll)
        #expect(context.backend.ownedMemories[first.id]?.title == draft.title)
        #expect(context.backend.ownedMemories[first.id]?.caption == draft.caption)
        #expect(context.backend.ownedMemories[first.id]?.locationName == first.locationName)
        #expect(context.backend.cachedRecords(for: [first.id], publicOnly: true).count == 1)
        try await editor.changePublication(to: .privateOnly, for: draft.id)
        #expect(context.fixture.publications.map(\.expectedRevision) == [1, 2])
        #expect(editor.selectedRecord?.id == first.id && editor.selectedRecord?.audience == .privateOnly)
        #expect(context.backend.postFeedReels.value.allSatisfy { $0.id != first.id })
        #expect(context.backend.cachedRecords(for: [first.id], publicOnly: true).isEmpty)
        #expect(context.backend.ownedMemories[first.id]?.publishedAt == published.publishedAt)
        #expect(editor.selectedRecord?.title == draft.title && editor.selectedRecord?.caption == draft.caption)
        #expect(context.backend.ownedMemories[first.id]?.createdAt == first.createdAt)
        #expect(try context.diskState().queue.acknowledged[first.id]?.revision == 3)
        #expect(context.fixture.records.count == 2)

        // Editing after withdrawal is not another publication or a new draft.
        var privateAgain = try #require(editor.selectedRecord)
        #expect(!privateAgain.isPlacementOnly)
        privateAgain.caption = "New private text on the original Post"
        editor.update(privateAgain)
        editor.commitPendingEdits()
        try await waitUntil { context.backend.ownedMemories[first.id]?.editRevision == 4 && !editor.isSyncing }
        editor.close()
        let reopenedEditor = context.makeEditor()
        reopenedEditor.configure(backend: context.backend)
        defer { reopenedEditor.configure(accountID: UUID()) }
        reopenedEditor.select(first.id)
        let reopened = try #require(reopenedEditor.selectedRecord)
        #expect(reopened.id == first.id && reopened.locationID == first.locationId)
        #expect(reopened.caption == privateAgain.caption && reopened.title == privateAgain.title)
        #expect(reopened.createdAt == first.createdAt && reopened.audience == .privateOnly)
        #expect(context.backend.ownedMemories[first.id]?.publishedAt == published.publishedAt)
        #expect(context.fixture.publications.map(\.visibility) == ["public", "private"])
        #expect(context.fixture.edits.flatMap(\.posts).map(\.id) == [first.id, first.id])
        #expect(context.fixture.records.count == 2)
    }

    @Test
    func legacyWithdrawalKeepsSameCardAndLoadsPrivatePhotoWithoutReopening() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.publicationAvailable = true
        let old = c.fixture.record(), photoID = UUID(), stamp = old.createdAt
        let asset = BackendMedia(id: photoID, mimeType: "image/jpeg", byteCount: 4,
                                 path: "/v1/media/\(photoID.uuidString.lowercased())")
        // Old caches can have neither revision nor location ID. The fixture's
        // live row has revision zero: this still uses the regular CAS endpoint.
        let legacy = BackendMemory(id: old.id, ownerId: old.ownerId, owner: old.owner, kind: "reel",
            visibility: "public", location: old.location, caption: "Island weekend", media: [asset],
            createdAt: stamp, publishedAt: stamp, expiresAt: stamp.addingTimeInterval(86_400), locationName: "Lānaʻi")
        try await c.seed([legacy], projectedPublic: [legacy])
        var server = legacy
        server.editRevision = 0
        c.fixture.seed([server])
        c.editor.select(legacy.id)
        await c.editor.preparePublicationActionsIfNeeded()
        #expect(c.editor.selectedID == legacy.id)
        var unrelatedPlaceUpdates = 0
        let observation = c.backend.feedPOIs.dropFirst().sink { _ in unrelatedPlaceUpdates += 1 }
        defer { observation.cancel() }
        try await c.editor.changePublication(to: .privateOnly, for: legacy.id)
        #expect(c.editor.changingPublicationID == nil && c.editor.selectedID == legacy.id)
        #expect(c.editor.selectedRecord?.audience == .privateOnly && c.editor.selectedRecord?.createdAt == stamp)
        #expect(c.fixture.publications.map(\.expectedRevision) == [0] && c.fixture.edits.isEmpty)
        #expect(c.backend.cachedSnapshot(for: [legacy.id], publicOnly: true).reels.isEmpty)
        #expect(unrelatedPlaceUpdates == 0)
        try await waitUntil {
            c.editor.selectedRecord?.photos.first?.url.deletingLastPathComponent().lastPathComponent == "Media"
        }
        #expect(c.editor.selectedRecord?.photos.map(\.id) == [photoID])
    }

    @Test
    func incapableServerAndMissingFriendsACLNeverPublishAnEntry() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        var original = context.fixture.record()
        original.editRevision = 3
        try await context.seed([original])
        context.editor.select(original.id)
        await #expect(throws: (any Error).self) { try await context.editor.changePublication(to: .publicAll, for: original.id) }
        context.fixture.publicationAvailable = true
        await #expect(throws: (any Error).self) { try await context.editor.changePublication(to: .friends, for: original.id) }
        #expect(context.fixture.publications.isEmpty && context.fixture.edits.isEmpty)
        #expect(context.editor.selectedRecord?.audience == .privateOnly)
        #expect(context.backend.ownedMemories[original.id]?.editRevision == 3)
    }

    @Test
    func unsupportedTitleStaysLocalAndCannotSilentlyPublishWithoutIt() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        let original = c.fixture.record()
        c.fixture.publicationAvailable = true
        try await c.seed([original])
        c.editor.select(original.id)
        var draft = try #require(c.editor.selectedRecord)
        draft.title = "Never discard this title"
        c.editor.update(draft)
        await #expect(throws: (any Error).self) { try await c.editor.changePublication(to: .publicAll, for: original.id) }
        #expect(c.fixture.edits.isEmpty && c.fixture.publications.isEmpty)
        #expect(c.editor.hasUnconfirmedChanges(draft) && c.editor.syncIssue?.contains("title") == true)
        #expect(try c.diskState().records.first { $0.id == draft.id }?.title == draft.title)
        c.fixture.titlesAvailable = true
        c.editor.retrySync()
        try await waitUntil { c.fixture.records.first?.title == draft.title && !c.editor.isSyncing }
        #expect(c.fixture.records.first?.visibility == "private" && c.fixture.publications.isEmpty)
    }

    @Test
    func publishedBubbleWithdrawsWithoutChangingSnapshotsAndCannotRepublishFromOrganizer() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        let member = c.fixture.record(), now = Date(timeIntervalSince1970: 1_792_670_400)
        let parentID = UUID()
        let bubble = BackendMemory(id: parentID, ownerId: c.fixture.user.id, owner: c.fixture.user, kind: "reel",
            visibility: "public", location: member.location, caption: "Our day", media: [], createdAt: now,
            publishedAt: now, expiresAt: now.addingTimeInterval(86400),
            cluster: .init(id: parentID, title: "Weekend", members: [member]), locationId: UUID(), editRevision: 2)
        c.fixture.publicationAvailable = true
        try await c.seed([bubble], projectedPublic: [bubble])
        c.editor.select(bubble.id)
        await c.editor.preparePublicationActionsIfNeeded()
        let row = try #require(c.editor.selectedRecord)
        #expect(c.editor.publicationAudience(for: row) == .publicAll)
        try await c.editor.changePublication(to: .privateOnly, for: bubble.id)
        let withdrawn = try #require(c.editor.selectedRecord)
        #expect(withdrawn.id == bubble.id && withdrawn.audience == .privateOnly && withdrawn.isPlacementOnly)
        #expect(c.editor.publicationAudience(for: withdrawn) == nil)
        let stored = try #require(c.backend.ownedMemories[bubble.id])
        #expect(stored.publishedAt == now && stored.cluster?.id == bubble.cluster?.id && stored.cluster?.members.map(\.id) == [member.id])
        #expect(c.backend.archive.privateBubbleCatalog.contains { $0.id == parentID })
        #expect(!c.backend.archive.publicBubbleCatalog.contains { $0.id == parentID })
        await #expect(throws: (any Error).self) { try await c.editor.changePublication(to: .publicAll, for: bubble.id) }
        #expect(c.fixture.publications.map(\.visibility) == ["private"] && c.fixture.edits.isEmpty)
    }

    @Test
    func privateMapCanReadOwnCachedOriginalBeforeEditCapabilitiesAreAvailable() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        let member = c.fixture.record()
        var parent = c.fixture.record()
        parent.cluster = .init(id: parent.id, title: "Saved trip", members: [member])
        try await c.seed([parent])
        let env = AppEnvironment.connected(to: c.backend)
        let post = try #require(c.backend.cachedSnapshot(for: [parent.id]).reels.first)
        let entry = ProfileEntry(id: "post:" + parent.id.uuidString, kind: .post, title: "Saved trip",
            subtitle: "", date: parent.createdAt, coordinate: post.center, placeID: nil, thumbnailURL: nil,
            isPrivate: true, post: post)
        #expect(!c.backend.supportsLegacyBubbleEditing)
        let grant = try #require(OwnerMapPostBubbleRead(entry: entry, guestView: false, in: env))
        #expect(grant.original(for: post, in: env)?.2 == [member.id])
        #expect(c.backend.editableLegacyMemberIDs(in: parent) == nil)
    }

    @Test
    func withdrawnLegacyBubbleEditsOriginalAndSurvivesPublishWithdrawAndReopen() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.publicationAvailable = true
        c.fixture.titlesAvailable = true
        c.fixture.legacyBubbleEditing = true
        let added = c.fixture.record(), removed = c.fixture.record()
        let created = added.createdAt, published = created.addingTimeInterval(3600)
        let parentID = UUID()
        func photo() -> BackendMedia {
            let id = UUID()
            return .init(id: id, mimeType: "image/jpeg", byteCount: 4, path: "/v1/media/\(id.uuidString.lowercased())")
        }
        let cover = photo(), oldPhoto = photo()
        // Its live source was deleted years ago. Only this frozen copy still exists.
        let frozen = BackendMemory(id: UUID(), ownerId: c.fixture.user.id, owner: c.fixture.user, kind: "reel",
            visibility: "public", location: .init(latitude: 20.73, longitude: -156.90), caption: "Original page",
            media: [oldPhoto], createdAt: created, publishedAt: created, expiresAt: created.addingTimeInterval(86400))
        var parent = BackendMemory(id: parentID, ownerId: c.fixture.user.id, owner: c.fixture.user, kind: "reel",
            visibility: "private", location: frozen.location, caption: "First trip", media: [cover], createdAt: created,
            publishedAt: published, expiresAt: published.addingTimeInterval(86400),
            cluster: .init(id: parentID, title: "Island collection", members: [frozen, removed]),
            locationName: "Island", locationId: nil, editRevision: 5)
        parent.title = "Holiday"
        try await c.seed([parent, added])
        await c.editor.preparePublicationActionsIfNeeded()
        let environment = AppEnvironment.connected(to: c.backend)
        let post = try #require(c.backend.cachedSnapshot(for: [parentID]).reels.first)
        c.editor.select(post.id)
        var edited = try #require(c.editor.selectedRecord)
        #expect(edited.id == parentID && !edited.isPlacementOnly)
        #expect(edited.legacyBubbleMemberIDs == [frozen.id, removed.id])
        // A private mixed-map projection need not carry a generic journey pointer.
        // Its original must still replay the owner's frozen or locally edited IDs,
        // never reinstate a cleared group or grant a guest access to those rows.
        var projected = post
        projected.capsuleId = nil
        var mapEntry = ProfileEntry(id: parentID.uuidString, kind: .post, title: "Holiday",
            subtitle: "", date: created, coordinate: post.center, placeID: nil, thumbnailURL: nil,
            isPrivate: true, post: projected)
        func mapIDs() -> [UUID]? {
            OwnerMapPostBubbleRead(entry: mapEntry, guestView: false, in: environment)?
                .original(for: projected, in: environment)?.2
        }
        #expect(mapIDs() == [frozen.id, removed.id])
        mapEntry.ownerOriginalBubbleIDs = [added.id, frozen.id]
        #expect(mapIDs() == [added.id, frozen.id])
        #expect(OwnerMapPostBubbleRead(entry: mapEntry, guestView: true, in: environment) == nil)
        mapEntry.ownerOriginalBubbleIDs = []
        #expect(mapIDs() == nil)
        #expect(edited.photos.map(\.id) == [cover.id] && edited.caption == parent.caption)
        #expect(c.editor.canShareOriginalBubble(edited))
        let available = c.backend.ownerLegacyBubbleItems(parentID: parentID)
        #expect(Set(available.map(\.id)) == [frozen.id, removed.id], "The actual owner picker must include a snapshot whose live row is gone")

        edited.legacyBubbleMemberIDs = [added.id, frozen.id]
        c.editor.update(edited)
        c.editor.commitPendingEdits()
        try await waitUntil { c.backend.ownedMemories[parentID]?.editRevision == 6 && !c.editor.isSyncing }
        #expect(c.fixture.publications.isEmpty)
        let beforeSharing = try #require(c.backend.ownedMemories[parentID])
        #expect(beforeSharing.cluster?.members.map(\.id) == [added.id, frozen.id])
        #expect(beforeSharing.media.map(\.id) == [cover.id] && beforeSharing.visibility == "private")
        let oldPage = try #require(beforeSharing.cluster?.members.last)
        #expect(oldPage.caption == frozen.caption && oldPage.createdAt == frozen.createdAt)
        #expect(oldPage.location.latitude == frozen.location.latitude && oldPage.location.longitude == frozen.location.longitude)
        #expect(oldPage.media.map(\.id) == [oldPhoto.id] && oldPage.media.first?.path == oldPhoto.path)
        #expect(c.backend.ownedMemories[frozen.id] == nil, "The historical source must not be recreated")

        try await c.editor.changePublication(to: .publicAll, for: parentID)
        #expect(c.editor.selectedRecord?.isPlacementOnly == true)
        #expect(c.editor.selectedRecord?.id == parentID)
        try await c.editor.changePublication(to: .privateOnly, for: parentID)
        let secondEdit = try #require(c.editor.selectedRecord)
        #expect(!secondEdit.isPlacementOnly && secondEdit.id == parentID)
        #expect(secondEdit.legacyBubbleMemberIDs == [added.id, frozen.id])
        var privateAgain = secondEdit
        privateAgain.caption = "An updated memory"
        c.editor.update(privateAgain)
        c.editor.commitPendingEdits()
        try await waitUntil { c.backend.ownedMemories[parentID]?.editRevision == 9 && !c.editor.isSyncing }
        c.editor.close()
        let reopened = c.makeEditor()
        reopened.configure(backend: c.backend)
        defer { reopened.configure(accountID: UUID()) }
        reopened.select(parentID)
        let final = try #require(reopened.selectedRecord)
        let server = try #require(c.backend.ownedMemories[parentID])
        #expect(final.id == parentID && final.locationID == parentID && !final.isPlacementOnly)
        #expect(server.locationId == nil && server.locationName == "Island")
        #expect(final.legacyBubbleMemberIDs == [added.id, frozen.id] && server.cluster?.id == parentID)
        #expect(server.cluster?.title == "Island collection" && server.cluster?.members.last?.media.first?.id == oldPhoto.id)
        #expect(final.title == parent.title && final.caption == privateAgain.caption && final.photos.map(\.id) == [cover.id])
        #expect(server.publishedAt == published && server.createdAt == created && server.visibility == "private")
        #expect(c.fixture.edits.flatMap(\.posts).map(\.id) == [parentID, parentID])
        #expect(c.fixture.publications.map(\.visibility) == ["public", "private"])
        #expect(Set(c.fixture.records.map(\.id)) == [parentID, added.id])
    }

    @Test
    func removingLastOriginalBubbleMemberKeepsThePostAndAllowsAddingAgain() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.publicationAvailable = true
        c.fixture.legacyBubbleEditing = true
        let member = c.fixture.record(), parentID = UUID()
        let parent = BackendMemory(id: parentID, ownerId: c.fixture.user.id, owner: c.fixture.user, kind: "reel",
            visibility: "private", location: member.location, caption: "", media: [], createdAt: member.createdAt,
            publishedAt: member.createdAt, expiresAt: member.createdAt.addingTimeInterval(86400),
            cluster: .init(id: parentID, title: "Empty is still my Bubble", members: [member]), editRevision: 2)
        try await c.seed([parent, member])
        await c.editor.preparePublicationActionsIfNeeded()
        c.editor.select(parentID)
        var draft = try #require(c.editor.selectedRecord)
        draft.legacyBubbleMemberIDs = []
        c.editor.update(draft)
        c.editor.commitPendingEdits()
        try await waitUntil { c.backend.ownedMemories[parentID]?.editRevision == 3 && !c.editor.isSyncing }
        #expect(c.backend.ownedMemories[parentID]?.cluster?.members.isEmpty == true)
        c.editor.close()
        let reopened = c.makeEditor()
        reopened.configure(backend: c.backend)
        defer { reopened.configure(accountID: UUID()) }
        reopened.select(parentID)
        var empty = try #require(reopened.selectedRecord)
        #expect(empty.id == parentID && empty.legacyBubbleMemberIDs == [] && !empty.isPlacementOnly)
        empty.legacyBubbleMemberIDs = [member.id]
        reopened.update(empty)
        reopened.commitPendingEdits()
        try await waitUntil { c.backend.ownedMemories[parentID]?.editRevision == 4 && !reopened.isSyncing }
        let restored = try #require(c.backend.ownedMemories[parentID])
        #expect(restored.cluster?.id == parentID && restored.cluster?.members.map(\.id) == [member.id])
        #expect(restored.visibility == "private" && restored.createdAt == parent.createdAt && restored.publishedAt == parent.publishedAt)
        #expect(c.fixture.publications.isEmpty && Set(c.fixture.records.map(\.id)) == [parentID, member.id])
    }

    @Test
    func stalePublicationNeverOverwritesRemoteEditsOrFlipsTheDisplayedCard() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.fixture.publicationAvailable = true
        var stale = context.fixture.record()
        stale.editRevision = 3
        try await context.seed([stale])
        context.editor.select(stale.id)
        var newer = stale
        newer.editRevision = 4
        context.fixture.seed([newer])
        await #expect(throws: (any Error).self) { try await context.editor.changePublication(to: .publicAll, for: stale.id) }
        #expect(context.fixture.publications.count == 1 && context.fixture.records.first?.editRevision == 4)
        #expect(context.backend.ownedMemories[stale.id]?.editRevision == 4)
        #expect(context.editor.selectedRecord?.audience == .privateOnly && context.backend.postFeedReels.value.isEmpty)
    }

    @Test
    func swipingPastAnUntitledSavedPostKeepsSelection() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        var original = context.fixture.record()
        original.locationName = nil
        try await context.seed([original])
        let editor = context.editor
        editor.select(original.id)
        let saved = try #require(editor.selectedRecord)
        #expect(saved.title == nil && !saved.caption.isEmpty)
        #expect(!editor.selectNeighbor(in: editor.recordsAtSelectedPlace, offset: -1))
        #expect(editor.recordsAtSelectedPlace.map(\.id) == [saved.id])
        #expect(editor.selectedID == saved.id && context.fixture.edits.isEmpty)
        #expect(editor.mapObservation.snapshot.recordIDs.contains(saved.id) && saved.isDraft)
    }

    @Test
    func savingTitleKeepsTheSameDraftWithoutPublishing() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.fixture.titlesAvailable = true
        context.fixture.publicationAvailable = true
        let editor = context.editor
        editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var draft = try #require(editor.selectedRecord)
        #expect(draft.title == nil && draft.caption.isEmpty)
        #expect(editor.selectedID == draft.id && draft.isDraft)
        #expect(context.fixture.edits.isEmpty && context.fixture.publications.isEmpty)

        draft.title = "Only a title"
        editor.update(draft)
        editor.commitPendingEdits()
        let preview = try #require(editor.selectedRecord)
        #expect(preview.id == draft.id && preview.locationID == draft.locationID)
        #expect(preview.title == draft.title && preview.audience == .privateOnly)
        let local = try context.diskState()
        #expect(local.records.first { $0.id == preview.id } == preview && preview.isDraft)

        try await waitUntil { context.backend.ownedMemories[draft.id]?.title == draft.title && !editor.isSyncing }
        #expect(editor.selectedID == draft.id)
        editor.close()
        editor.select(draft.id)
        let reopened = try #require(editor.selectedRecord)
        #expect(reopened.id == draft.id && reopened.title == draft.title)
        #expect(reopened.isDraft)
        #expect(context.backend.ownedMemories[draft.id]?.visibility == "private")
        #expect(context.fixture.publications.isEmpty && context.backend.postFeedReels.value.isEmpty)
    }

    @Test
    func samePinNewTitleStaysWithItsPostThroughSyncAndReopen() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let editor = context.editor
        let location = UUID()
        let first = context.fixture.record(locationID: location)
        var sibling = context.fixture.record(locationID: location)
        sibling.locationName = nil
        context.fixture.titlesAvailable = true
        try await context.seed([first, sibling])
        let addedID = sibling.id
        editor.select(addedID)
        var added = try #require(editor.selectedRecord)
        #expect(added.placeName.isEmpty)
        added.title = "Sunday walk"
        editor.update(added)
        editor.close()
        try await waitUntil { context.backend.ownedMemories[addedID]?.title == "Sunday walk" }
        #expect(context.fixture.edits.flatMap(\.posts).map(\.id) == [addedID])
        #expect(context.backend.ownedMemories[first.id]?.locationName == first.locationName)
        let copy = context.makeEditor()
        copy.configure(backend: context.backend)
        defer { copy.configure(accountID: UUID()) }
        copy.select(addedID)
        let restored = try #require(copy.selectedRecord)
        #expect(restored.locationID == first.locationId && restored.title == "Sunday walk" && restored.placeName.isEmpty)
        #expect(copy.canDeleteEntry(restored.id))
        #expect(copy.recordsAtSelectedPlace.count == 2)
    }

    @Test
    func autosaveDoesNotEatTheSpaceBeforeTheNextWord() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.titlesAvailable = true
        let first = c.fixture.record()
        try await c.seed([first])
        c.editor.select(first.id)
        var row = try #require(c.editor.selectedRecord)
        row.title = "New "
        c.editor.update(row)
        try await waitUntil { c.backend.ownedMemories[first.id]?.title == "New" && !c.editor.isSyncing }
        row = try #require(c.editor.selectedRecord)
        #expect(row.title == "New " && !c.editor.hasUnconfirmedChanges(row))
        row.title?.append("York")
        c.editor.update(row)
        c.editor.close()
        try await waitUntil { c.backend.ownedMemories[first.id]?.title == "New York" }
    }

    @Test
    func clearedOptionalTitleKeepsBodyAndReopensInReadingMode() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.fixture.titlesAvailable = true
        var first = context.fixture.record()
        first.title = "Past title"
        try await context.seed([first])
        context.editor.select(first.id)
        var entry = try #require(context.editor.selectedRecord)
        entry.title = nil
        context.editor.update(entry)
        context.editor.close()
        try await waitUntil { context.fixture.edits.flatMap(\.posts).contains { $0.id == first.id && $0.title == "" } }
        let persisted = try #require(context.diskState().records.first { $0.id == first.id })
        #expect(persisted.title == nil && persisted.caption == first.caption && persisted.placeName == first.locationName)
        context.editor.select(first.id)
        let reopened = try #require(context.editor.selectedRecord)
        #expect(context.editor.canDeleteEntry(reopened.id))
    }

    @Test
    func legacyLabelsSurviveEditsWithoutAffectingPosts() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let group = UUID()
        let first = context.fixture.record(locationID: group), second = context.fixture.record(locationID: group)
        try await context.seed([first, second])
        var disk = try context.diskState()
        disk.notebookCollections = [group: .init(createdAt: first.createdAt, title: "Old label")]
        try JSONEncoder().encode(disk).write(to: context.editorFile, options: .atomic)

        let restored = context.makeEditor()
        restored.configure(backend: context.backend)
        restored.select(first.id)
        #expect(Set(restored.recordsAtSelectedPlace.map(\.id)) == [first.id, second.id])
        var edited = try #require(restored.selectedRecord)
        edited.caption = "Updated caption"
        restored.update(edited)
        restored.commitPendingEdits()
        let saved = try context.diskState()
        #expect(saved.notebookCollections == disk.notebookCollections)
        #expect(saved.records.first { $0.id == first.id }?.caption == edited.caption)
        restored.configure(accountID: UUID())
        #expect(restored.records.isEmpty)
    }

    @Test
    func profileOpensTheExactPrivateSiblingAndCommitsToItsOriginalID() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let group = UUID()
        let previous = context.fixture.record(locationID: group)
        let requested = context.fixture.record(locationID: group)
        try await context.seed([previous, requested])
        let environment = AppEnvironment.connected(to: context.backend)
        let archive = environment.myMapArchive.privateReels
        let row = try #require(archive.first { $0.id == requested.id })
        context.editor.select(previous.id)
        context.editor.select(row.id)
        var editable = try #require(context.editor.selectedRecord)
        #expect(editable.id == requested.id && editable.locationID == group)
        editable.caption = "Edited from the profile"
        context.editor.update(editable)
        context.editor.close()
        try await waitUntil { context.backend.ownedMemories[requested.id]?.caption == editable.caption }
        #expect(context.fixture.edits.flatMap(\.posts).map(\.id) == [requested.id])
        #expect(context.backend.ownedMemories[previous.id]?.caption == previous.caption)
        #expect(context.backend.ownedMemories[requested.id]?.visibility == "private")
        #expect(context.backend.ownedMemories[requested.id]?.createdAt == requested.createdAt)
    }

    @Test
    func profileOpensConfirmedPublishedOriginalWithoutImportingItAsAPrivateCopy() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let writable = context.fixture.record()
        let publicMemory = BackendMemory(id: UUID(), ownerId: writable.ownerId, owner: writable.owner,
            kind: "reel", visibility: "public", location: writable.location, caption: "Already published",
            media: [], createdAt: writable.createdAt, publishedAt: writable.createdAt, expiresAt: .distantFuture, editRevision: 0)
        try await context.seed([writable, publicMemory])
        let environment = AppEnvironment.connected(to: context.backend)
        let rows = environment.myMapArchive.privateReels
        var publicRow = try #require(rows.first { $0.id == publicMemory.id })
        context.editor.select(writable.id)
        context.editor.select(publicRow.id)
        #expect(context.editor.selectedRecord?.id == publicMemory.id && context.editor.selectedRecord?.isPlacementOnly == true)
        #expect(context.editor.publishedOrganizerPost(publicMemory.id, in: environment)?.id == publicMemory.id)
        context.editor.select(writable.id)
        // A stale or mislabeled list row never overrides server authority.
        publicRow.visibility = .privateOnly
        #expect(context.editor.publishedOrganizerPost(publicRow.id, in: environment)?.visibility == .publicAll)
        context.editor.select(UUID())
        #expect(MapPostStore.layoutRecord(publicRow, at: UUID(), owner: UUID()) == nil)
        #expect(context.editor.selectedID == writable.id)
        #expect(Set(context.editor.records.map(\.id)) == [writable.id, publicMemory.id])
        #expect(context.editor.records.first { $0.id == publicMemory.id }?.isPlacementOnly == true)
        #expect(context.fixture.edits.isEmpty)
    }

    @Test
    func switchingAndClosingImmediatelyKeepsTheLastEdit() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        let first = c.fixture.record(), second = c.fixture.record()
        try await c.seed([first, second])
        c.editor.select(first.id)
        var row = try #require(c.editor.selectedRecord)
        row.caption = "First draft"
        c.editor.update(row)
        c.editor.select(second.id)
        #expect(c.editor.selectedID == second.id)
        c.editor.select(first.id)
        #expect(c.editor.selectedRecord?.caption == row.caption)
        row.caption = "Last edit"
        c.editor.update(row)
        c.editor.close()
        #expect(c.editor.selectedID == nil)
        try await waitUntil { c.backend.ownedMemories[first.id]?.caption == "Last edit" && !c.editor.isSyncing }
        let saved = try c.diskState()
        #expect(saved.records.first { $0.id == first.id }?.caption == "Last edit")
    }

    @Test
    func unfinishedNameIsLocalOnlyAndErasingItBeforeCloseRemovesThePin() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var draft = try #require(context.editor.selectedRecord)
        draft.placeName = "A name still being typed"
        context.editor.update(draft)
        // Let the production text-autosave debounce run; it must not be a create.
        try await Task.sleep(for: .milliseconds(550))
        let saved = try context.diskState()
        #expect(saved.records.first?.placeName == draft.placeName)
        #expect(saved.unsettledLocationIDs.contains(draft.locationID))
        #expect(saved.queue.inFlight == nil)
        #expect(context.fixture.edits.isEmpty)
        draft.placeName = ""
        context.editor.update(draft)
        context.editor.close()
        #expect(context.editor.records.isEmpty)
        try await waitUntil { (try? context.diskState().records.isEmpty) == true }
        #expect(context.fixture.edits.isEmpty)
    }

    @Test
    func relaunchedUnfinishedNameDoesNotAutomaticallyUploadThePartialName() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var draft = try #require(context.editor.selectedRecord)
        draft.placeName = "Partly typed"
        context.editor.update(draft)
        try await Task.sleep(for: .milliseconds(550))
        let restored = context.makeEditor()
        restored.configure(backend: context.backend)
        defer { restored.configure(accountID: UUID()) }
        #expect(restored.records.first?.id == draft.id)
        #expect(!restored.isSyncing)
        #expect(context.fixture.edits.isEmpty)
        restored.select(draft.id)
        restored.close()
        try await waitUntil { !restored.isSyncing && context.fixture.records.count == 1 }
        #expect(context.fixture.records.first?.locationName == draft.placeName)
    }

    @Test
    func namedEmptyPlaceSyncsAndTypingDuringRequestGetsTheNextRevision() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.fixture.holdNext = true
        let editor = context.editor
        let environment = AppEnvironment.connected(to: context.backend)
        environment.mapPostNotebook = editor
        let profile = ProfileArchiveSource(environment: environment)
        editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var desired = try #require(editor.selectedRecord)
        desired.placeName = "An empty place is worth keeping"
        editor.update(desired)
        editor.commitPendingEdits()
        try await waitUntil { context.fixture.hasHeldRequest }
        #expect(editor.mapObservation.snapshot.recordIDs.contains(desired.id))
        #expect(!profile.entries.contains { $0.post?.id == desired.id })
        #expect(!profile.guestEntries.contains { $0.post?.id == desired.id })
        let savedBeforeRequest = try context.diskState()
        #expect(savedBeforeRequest.queue.inFlight?.posts?.first?.expectedRevision == nil)
        #expect(savedBeforeRequest.queue.inFlight?.posts?.first?.caption == "")
        desired.caption = "Written while the first save is in flight"
        editor.update(desired)
        editor.commitPendingEdits()
        #expect(context.fixture.edits.count == 1)
        context.fixture.releaseHeld()
        try await waitUntil { !editor.isSyncing && context.backend.ownedMemories[desired.id]?.caption == desired.caption }
        let edits = context.fixture.edits
        #expect(edits.count == 2)
        #expect(edits[0].posts.first?.expectedRevision == nil)
        #expect(edits[1].posts.first?.expectedRevision == 1)
        #expect(edits.allSatisfy { $0.posts.first?.id == desired.id })
        #expect(context.backend.ownedMemories[desired.id]?.visibility == "private")
        #expect(context.backend.feedReels.value.isEmpty)
        #expect(try context.diskState().queue.inFlight == nil)
    }

    @Test
    func waitingSiblingDoesNotInheritActiveRequestOrItsFailure() async throws {
        let c = PrivateEditorContext()
        defer { c.fixture.releaseHeld(); c.finish() }
        let first = c.fixture.record(), second = c.fixture.record()
        try await c.seed([first, second])
        let editor = c.editor
        editor.select(first.id)
        var a = try #require(editor.selectedRecord)
        a.caption = "In flight"
        c.fixture.holdNext = true
        c.fixture.failNextAfterCommit = true
        editor.update(a)
        editor.commitPendingEdits()
        try await waitUntil { c.fixture.hasHeldRequest }
        editor.select(second.id)
        var b = try #require(editor.selectedRecord)
        b.caption = "Queued behind first Post"
        editor.update(b)
        editor.commitPendingEdits()
        #expect(editor.isSyncing(first.id))
        #expect(editor.hasUnconfirmedChanges(b) && !editor.isSyncing(second.id))
        c.fixture.releaseHeld()
        try await waitUntil { editor.syncIssue != nil && !editor.isSyncing }
        #expect(editor.syncIssue(for: first.id) != nil)
        #expect(editor.syncIssue(for: second.id) == nil)
    }

    @Test
    func lostAcknowledgementRelaunchReplaysTheExactDurableMutation() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.fixture.failNextAfterCommit = true
        context.editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var desired = try #require(context.editor.selectedRecord)
        desired.caption = "No name, but never lose my note"
        context.editor.update(desired)
        context.editor.commitPendingEdits()
        try await waitUntil { context.editor.syncIssue != nil && !context.editor.isSyncing }
        let frozen = try #require(context.diskState().queue.inFlight)
        #expect(frozen.records.first?.id == desired.id)
        #expect(frozen.posts?.first?.locationName == "")
        context.editor.configure(accountID: UUID()) // Close this account without clearing its disk state.
        let restored = context.makeEditor()
        restored.configure(backend: context.backend)
        defer { restored.configure(accountID: UUID()) }
        try await waitUntil { !restored.isSyncing && context.backend.ownedMemories[desired.id] != nil }
        let edits = context.fixture.edits
        #expect(edits.count == 2)
        #expect(edits[0].mutationId == edits[1].mutationId)
        #expect(edits[0].mutationId == frozen.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(edits[0]) == encoder.encode(edits[1]))
        #expect(context.fixture.records.count == 1)
        #expect(restored.records.first?.caption == desired.caption)
        #expect(try context.diskState().queue.inFlight == nil)
    }

    @Test
    func singlePostMoveLeavesAnUnchangedLegacyMemberOutOfTheBatch() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let locationID = UUID()
        let first = context.fixture.record(locationID: locationID, latitude: 47.61)
        let alreadyAtDestination = context.fixture.record(locationID: locationID, latitude: 47.62)
        try await context.seed([first, alreadyAtDestination])
        context.fixture.holdNext = true
        context.editor.movePost(first.id, to: .init(latitude: 47.62, longitude: -122.33))
        try await waitUntil { context.fixture.hasHeldRequest }
        let request = try #require(context.fixture.edits.first)
        #expect(request.posts.map(\.id) == [first.id])
        #expect(request.expectedSourceGroups.isEmpty)
        #expect(context.editor.records.first { $0.id == alreadyAtDestination.id }?.locationID == locationID)
        #expect(request.posts.allSatisfy { $0.location.latitude == 47.62 })
        context.fixture.releaseHeld()
        try await waitUntil { !context.editor.isSyncing && context.backend.ownedMemories[first.id]?.editRevision == 1 }
        #expect(context.editor.syncIssue == nil)
    }

    @Test
    func conflictRecoveryCreatesPrivateCopiesAndDoesNotOverwriteTheOriginal() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        var original = context.fixture.record()
        original.editRevision = 2
        try await context.seed([original])
        context.fixture.forceConflict = true
        context.editor.select(original.id)
        var desired = try #require(context.editor.selectedRecord)
        desired.caption = "Keep this local version too"
        context.editor.update(desired)
        context.editor.commitPendingEdits()
        try await waitUntil { context.editor.hasSyncConflict && !context.editor.isSyncing }
        let oldMutation = try #require(context.diskState().queue.inFlight?.id)
        context.fixture.forceConflict = false
        context.editor.resolveSyncConflictKeepingCopies()
        try await waitUntil { !context.editor.isSyncing && context.fixture.records.count == 2 }
        let records = context.fixture.records
        let copy = try #require(records.first { $0.id != original.id })
        #expect(copy.caption == desired.caption)
        #expect(copy.createdAt == original.createdAt)
        #expect(copy.locationId != original.locationId)
        #expect(copy.visibility == "private")
        #expect(records.first { $0.id == original.id }?.caption == original.caption)
        #expect(records.first { $0.id == original.id }?.editRevision == 2)
        #expect(!context.editor.hasSyncConflict)
        let state = try context.diskState()
        #expect(state.queue.inFlight == nil)
        #expect(state.queue.recoveredMutations.first?.id == oldMutation)
        #expect(context.backend.feedReels.value.isEmpty)
    }

    @Test
    func emptyAlbumCannotFinishEvenWhileAnOldPublicationMenuIsOpen() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        let env = AppEnvironment.connected(to: c.backend)
        env.mapPostNotebook = c.editor
        c.editor.openNew(at: .init(latitude: 47, longitude: -122))
        let row = try #require(c.editor.selectedRecord)
        #expect(c.editor.publicationAudience(for: row) == nil)
        for audience in [MapEditablePostAudience.privateOnly, .friends] {
            await #expect(throws: (any Error).self) { try await c.editor.publish(row.id, to: audience, in: env) }
        }
        #expect(c.editor.selectedRecord?.isDraft == true)
        #expect(c.fixture.publications.isEmpty)
    }

    @Test
    func failedPrivateSaveRetainsBaselineForRetry() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        var post = c.fixture.record()
        post.postCompleted = true
        try await c.seed([post])
        let env = AppEnvironment.connected(to: c.backend)
        env.mapPostNotebook = c.editor
        let original = try #require(c.editor.records.first)
        var edit = original
        edit.caption = "Revised"
        let disk = FileManager.default
        let backup = c.directory.appendingPathComponent("before.json")
        try disk.moveItem(at: c.editorFile, to: backup)
        try disk.createDirectory(at: c.editorFile, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await c.editor.saveRevision(edit, original: original, in: env) }
        #expect(c.editor.records.first == original)
        try disk.removeItem(at: c.editorFile)
        try disk.moveItem(at: backup, to: c.editorFile)
        try await c.editor.saveRevision(edit, original: original, in: env)
        #expect(try c.diskState().records.first?.caption == edit.caption)
    }

    @Test
    func newVideoAndAlbumOrderBelongToTheRevisionNotThePager() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        try await c.seed([c.fixture.record()])
        var row = try #require(c.editor.records.first)
        let owner = c.fixture.user.id
        let old = MapEditablePostPhoto(url: c.editorFile)
        let photo = MapEditablePostPhoto(url: c.editorFile)
        row.photos = [old, photo]
        let pager = MapPostStore.layoutSession(owner: owner, records: [row], selected: row.id)
        let previous = row.mapPost(ownerID: owner)
        let replacement = MapEditablePostPhoto(url: c.editorFile, videoURL: c.editorFile)
        row.photos = [photo, replacement]
        let url = await c.editor.playbackURL(for: replacement, in: row.id, selection: pager)
        #expect(url == replacement.videoURL)
        let updated = row.applyingContent(to: previous, owner: owner)
        #expect(updated.resolvingAlbum(from: previous.attachments).map(\.id) == [photo.id, replacement.id])
        pager.refreshLayout([row])
        #expect(pager.selectedID == row.id)
    }

    @Test
    func sharedEditKeepsIdentityAudienceAndPublicationTime() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.publicationAvailable = true
        c.fixture.titlesAvailable = true
        var post = c.fixture.record()
        post.editRevision = 0
        try await c.seed([post])
        await c.editor.preparePublicationActionsIfNeeded()
        let env = AppEnvironment.connected(to: c.backend)
        env.mapPostNotebook = c.editor
        c.editor.select(post.id)
        try await c.editor.publish(post.id, to: .friends, in: env)
        c.editor.close()
        let original = try #require(c.editor.records.first)
        let published = c.fixture.records.first?.publishedAt
        var edit = original
        edit.title = "A new title"
        edit.caption = "Updated"
        try await c.editor.saveRevision(edit, original: original, in: env)
        let saved = try #require(c.fixture.records.first)
        #expect(saved.title == edit.title && saved.caption == edit.caption)
        #expect(saved.id == original.id && saved.publishedAt == published && saved.visibility == "friends")
        #expect(c.fixture.publications.count == 1 && c.fixture.records.count == 1)
        #expect(c.editor.mapObservation.snapshot.recordIDs.isEmpty)
        try await c.editor.changeVisibility(post.id, from: .friends, to: .privateOnly, in: env)
        await #expect(throws: (any Error).self) { try await c.editor.saveRevision(edit, original: original, in: env) }
        try await c.editor.changeVisibility(post.id, from: .privateOnly, to: .friends, in: env)
        #expect(c.editor.records.first?.title == edit.title)
    }

    @Test
    func privateCompletionAndSharingStayInMyMapOnLegacyServer() async throws {
        let c = PrivateEditorContext()
        defer { c.finish() }
        c.fixture.publicationAvailable = true
        c.fixture.legacyCompletion = true
        let post = c.fixture.record(), draft = c.fixture.record()
        try await c.seed([post, draft])
        let env = AppEnvironment.connected(to: c.backend)
        env.mapPostNotebook = c.editor
        let profile = ProfileArchiveSource(environment: env)
        c.editor.select(post.id)
        try await c.editor.publish(post.id, to: .privateOnly, in: env)
        c.editor.close()
        try await waitUntil { !c.fixture.edits.isEmpty && !c.editor.isSyncing }
        #expect(c.fixture.edits.first?.posts.first?.postCompleted == nil)
        #expect(c.fixture.publications.isEmpty)
        for next in [MapEditablePostAudience.friends, .privateOnly, .friends] {
            let current = try #require(c.editor.records.first { $0.id == post.id })
            #expect(!current.isDraft)
            #expect(profile.ownerPostGrid.compactMap { $0.post?.id } == [post.id])
            #expect(c.editor.mapObservation.snapshot.recordIDs == [draft.id])
            try await c.editor.changeVisibility(post.id, from: current.audience, to: next, in: env)
        }
        #expect(c.fixture.publications.map(\.visibility) == ["friends", "private", "friends"])
        #expect(c.fixture.records.count == 2)
    }

    @Test
    func privateCompletionSeparatesHomeAndProfileAcrossSyncAndRelaunch() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let group = UUID()
        let first = context.fixture.record(locationID: group), second = context.fixture.record(locationID: group)
        try await context.seed([first, second])
        let editor = context.editor
        let environment = AppEnvironment.connected(to: context.backend)
        environment.mapPostNotebook = editor
        let profile = ProfileArchiveSource(environment: environment)
        #expect(editor.mapObservation.snapshot.recordIDs == [first.id, second.id])
        #expect(profile.ownerPostGrid.isEmpty)
        editor.select(first.id)
        try await editor.publish(first.id, to: .privateOnly, in: environment)
        #expect(editor.mapObservation.snapshot.recordIDs == [second.id])
        #expect(profile.ownerPostGrid.compactMap { $0.post?.id } == [first.id])
        try await waitUntil { !editor.isSyncing && context.backend.ownedMemories[first.id]?.postCompleted == true }
        #expect(context.fixture.publications.isEmpty && context.backend.feedReels.value.isEmpty)
        editor.close()
        let restored = context.makeEditor()
        restored.configure(backend: context.backend)
        defer { restored.configure(accountID: UUID()) }
        #expect(restored.mapObservation.snapshot.recordIDs == [second.id])
        restored.select(second.id)
        #expect(restored.recordsAtSelectedPlace.map(\.id) == [second.id])
    }

    @Test
    func legacyProfilePositionMigratesOnceAndRetriesWithoutRepublishing() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.editor.configure(accountID: UUID())
        let source = context.fixture.record()
        let shared = BackendMemory(id: UUID(), ownerId: source.ownerId, owner: source.owner, kind: "reel",
            visibility: "public", location: source.location, caption: "Original", media: [],
            createdAt: source.createdAt, publishedAt: source.createdAt, expiresAt: .distantFuture,
            locationName: "Shared spot", locationId: source.locationId)
        let file = context.directory.appending(path: "ProfilePostLayouts/\(context.backend.privateMapEditorNamespace).json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = MapPostStore.OwnerProfileSnapshot.Placement(locationID: UUID(), latitude: 47.63, longitude: -122.34)
        try JSONEncoder().encode(["placements": [shared.id: old, source.id: old]]).write(to: file)
        context.fixture.spatialAvailable = true
        context.fixture.failNextAfterCommit = true
        try await context.seed([source, shared], projectedPublic: [shared])
        #expect(context.editor.records.first { $0.id == shared.id }?.latitude == old.latitude)
        #expect(context.editor.records.first { $0.id == source.id }?.latitude == source.location.latitude)
        try await waitUntil { context.editor.syncIssue != nil && !context.editor.isSyncing }
        let state = try context.diskState()
        #expect(state.queue.importedProfileLayout == true)
        #expect(state.queue.inFlight?.spatialPosts?.map(\.id) == [shared.id])
        context.editor.retrySync()
        try await waitUntil { !context.editor.isSyncing && context.backend.ownedMemories[shared.id]?.editRevision == 1 }
        #expect(context.fixture.spatialBodies.count == 2)
        #expect(context.fixture.spatialBodies.first == context.fixture.spatialBodies.last)
        let newer = CLLocationCoordinate2D(latitude: 47.64, longitude: -122.33)
        context.editor.movePost(shared.id, to: newer, isDraft: false)
        try await waitUntil { !context.editor.isSyncing && context.backend.ownedMemories[shared.id]?.editRevision == 2 }
        context.editor.configure(accountID: UUID())
        context.editor.configure(backend: context.backend)
        #expect(context.editor.records.first { $0.id == shared.id }?.latitude == newer.latitude)
        #expect(context.fixture.edits.isEmpty && context.fixture.publications.isEmpty)
    }

    @Test
    func offlineMixedGroupMovesOnlyDraftsAndReplaysFrozenPositions() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let group = UUID()
        let privatePost = context.fixture.record(locationID: group)
        let published = BackendMemory(id: UUID(), ownerId: privatePost.ownerId, owner: privatePost.owner,
            kind: "reel", visibility: "public", location: privatePost.location, caption: "My original Post",
            media: [], createdAt: privatePost.createdAt, publishedAt: privatePost.createdAt.addingTimeInterval(42),
            expiresAt: privatePost.expiresAt, cluster: .init(id: UUID(), title: "Frozen", members: [privatePost]),
            locationName: nil, locationId: group)
        try await context.seed([published, privatePost], projectedPublic: [published])
        var withdrawn = Set<UUID>()
        let subscription = context.backend.publicContentChanges.sink { withdrawn.formUnion($0) }
        defer { subscription.cancel() }
        let target = CLLocationCoordinate2D(latitude: 47.7102, longitude: -122.22)
        context.editor.movePost(privatePost.id, to: target)
        #expect(context.editor.records.first { $0.id == privatePost.id }?.latitude == target.latitude)
        #expect(context.editor.records.first { $0.id == published.id }?.latitude == published.location.latitude)
        try await waitUntil { context.editor.syncIssue != nil && !context.editor.isSyncing }
        let offline = try context.diskState()
        #expect(offline.queue.inFlight == nil)
        #expect(offline.records.first { $0.id == privatePost.id }?.locationID != group)
        #expect(offline.queue.pendingWholeGroupRecordIDs.isEmpty)
        #expect(context.fixture.edits.isEmpty && context.fixture.spatialBodies.isEmpty)
        context.editor.configure(accountID: UUID())
        context.fixture.spatialAvailable = true
        context.fixture.failNextAfterCommit = true
        let restored = context.makeEditor()
        restored.configure(backend: context.backend)
        defer { restored.configure(accountID: UUID()) }
        try await waitUntil { restored.syncIssue != nil && !restored.isSyncing }
        let frozen = try #require(context.diskState().queue.inFlight)
        #expect(frozen.spatialPosts?.map(\.id) == [privatePost.id])
        #expect(context.fixture.spatialBodies.count == 1)
        #expect(restored.records.first { $0.id == published.id }?.audience == .publicAll)
        restored.retrySync()
        try await waitUntil { !restored.isSyncing && context.backend.ownedMemories[privatePost.id]?.editRevision == 1 }
        #expect(context.fixture.spatialBodies.count == 2)
        #expect(context.fixture.spatialBodies.first == context.fixture.spatialBodies.last)
        let bytes = try #require(context.fixture.spatialBodies.first)
        let wire = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let rows = try #require(wire["posts"] as? [[String: Any]])
        #expect(rows.count == 1 && rows.allSatisfy { Set($0.keys) == ["id", "expectedRevision", "location", "locationId"] })
        let request = try JSONDecoder().decode(BackendPostSpatialEditsRequest.self, from: bytes)
        #expect(request.mutationId == frozen.id)
        #expect(request.expectedSourceGroups.isEmpty)
        #expect(context.fixture.edits.isEmpty)
        #expect(context.fixture.records.count == 2 && context.fixture.records.first { $0.id == privatePost.id }?.location.latitude == target.latitude)
        let live = try #require(context.backend.ownedMemories[published.id])
        #expect(live.visibility == "public" && live.caption == published.caption && live.publishedAt == published.publishedAt)
        #expect(live.cluster?.members.first?.location.latitude == privatePost.location.latitude)
        #expect(context.backend.ownPublicReels.map(\.id) == [published.id])
        #expect(context.backend.feedReels.value.map(\.id) == [published.id])
        #expect(withdrawn.isEmpty, "Moving a public Post is not a withdrawal event")
        #expect(context.backend.postFeedReels.value.first?.center.latitude == published.location.latitude)
        #expect(try context.diskState().queue.inFlight == nil)
    }

    @Test
    func mixedFolderReadsTheSelectedOriginalWithTheSameCompactAndExpandedPublishedCard() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let note = context.fixture.record()
        let original = BackendMemory(id: UUID(), ownerId: note.ownerId, owner: note.owner, kind: "reel",
            visibility: "public", location: note.location, caption: "Exactly as published", media: [],
            createdAt: note.createdAt, publishedAt: note.createdAt.addingTimeInterval(60),
            expiresAt: note.expiresAt, locationName: "Original label", locationId: note.locationId)
        try await context.seed([note, original])
        let environment = AppEnvironment.connected(to: context.backend)
        context.editor.select(original.id)
        #expect(context.editor.recordsAtSelectedPlace.map(\.id) == [original.id])
        var readonly = try #require(context.editor.selectedRecord)
        readonly.caption = "Must not replace original"
        context.editor.update(readonly)
        let post = try #require(context.editor.publishedOrganizerPost(original.id, in: environment))
        for expanded in [false, true] {
            let card = ExperienceDetailView.postPreview(post, author: environment.currentUser, isExpanded: expanded,
                onExpand: {}, onJourney: { _ in }, journeyProvider: { _ in nil }, userProvider: { _ in nil })
            guard case let .real(shown, author)? = card.standaloneMode else {
                Issue.record("The published reader must receive the original RealPost."); return
            }
            #expect(card.isExpanded == expanded && card.usesClassicPostPreview && card.recordsActiveCompactViewportOnly)
            #expect(shown.id == original.id && author?.id == original.ownerId && shown.visibility == .publicAll)
            #expect(shown.message == original.caption && shown.publishedAt == original.publishedAt)
        }
        context.editor.select(note.id)
        #expect(context.editor.publishedOrganizerPost(note.id, in: environment) == nil)
        #expect(context.fixture.edits.isEmpty && context.fixture.spatialBodies.isEmpty)
    }

    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw BackendClientError.message("The isolated editor operation did not settle")
    }
}

@MainActor
final class PrivateEditorContext {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("private-editor-\(UUID())")
    let fixture = PrivateEditorTransport()
    let backend: BackendStore
    let session: URLSession
    let editor: MapPostStore

    init() {
        PrivateEditorProtocol.install { [fixture] operation in fixture.respond(operation) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PrivateEditorProtocol.self]
        session = URLSession(configuration: configuration)
        let api = BackendAPI(baseURL: URL(string: "https://private-editor-tests.invalid")!, session: session)
        api.token = "isolated-private-editor"
        backend = BackendStore(user: fixture.user.user, api: api,
            storageDirectory: directory.appendingPathComponent("backend"), automaticallySync: false, observesConnectivity: false)
        editor = MapPostStore(privateStorageContainer: directory, observesConnectivity: false)
        editor.configure(backend: backend)
    }

    func makeEditor() -> MapPostStore {
        MapPostStore(privateStorageContainer: directory, observesConnectivity: false)
    }

    func seed(_ records: [BackendMemory], projectedPublic: [BackendMemory] = []) async throws {
        fixture.seed(records)
        var state = BackendLocalState(ownerID: fixture.user.id, server: backend.api.baseURL.absoluteString,
            user: fixture.user, mine: records)
        state.profile = projectedPublic
        state.feed = projectedPublic
        state.posts = projectedPublic
        try await BackendLocalStateDisk(directory: directory.appendingPathComponent("backend")).save(state, revision: 1)
        #expect(await backend.restoreCachedState())
        editor.configure(backend: backend)
    }

    var editorFile: URL {
        directory.appendingPathComponent("PrivateMapPostEditors")
            .appendingPathComponent(backend.privateMapEditorNamespace).appendingPathComponent("editor.json")
    }

    func diskState() throws -> PrivateMapPostEditorDiskState {
        try JSONDecoder().decode(PrivateMapPostEditorDiskState.self, from: Data(contentsOf: editorFile))
    }

    func finish() {
        editor.configure(accountID: UUID())
        backend.clearLocalMedia()
        session.invalidateAndCancel()
        PrivateEditorProtocol.install(nil)
        try? FileManager.default.removeItem(at: directory)
    }
}

final class PrivateEditorTransport: @unchecked Sendable {
    struct AudienceChange: Decodable { let visibility: String; let expectedRevision: Int }
    enum InlineACK: Sendable { case complete, thin, membersHidden, detailOffline }
    let user = BackendUser(id: UUID(), handle: "private_editor")
    private let lock = NSLock()
    private var stored: [UUID: BackendMemory] = [:]
    private var captured: [BackendPrivatePostEditsRequest] = []
    private var receipts: [UUID: [UUID]] = [:]
    private var held: (PrivateEditorProtocol, BackendPrivatePostEditsRequest)?
    private var _holdNext = false
    private var _failNextAfterCommit = false
    private var _forceConflict = false
    private var _spatialAvailable = false
    private var _publicationAvailable = false
    private var _legacyCompletion = false
    var legacyCompletion: Bool { get { lock.withLock { _legacyCompletion } } set { lock.withLock { _legacyCompletion = newValue } } }
    private var _titlesAvailable = false
    var titlesAvailable: Bool { get { lock.withLock { _titlesAvailable } } set { lock.withLock { _titlesAvailable = newValue } } }
    private var _legacyBubbleEditing = false
    var legacyBubbleEditing: Bool { get { lock.withLock { _legacyBubbleEditing } } set { lock.withLock { _legacyBubbleEditing = newValue } } }
    private var _publications: [AudienceChange] = []
    var publicationAvailable: Bool { get { lock.withLock { _publicationAvailable } } set { lock.withLock { _publicationAvailable = newValue } } }
    var publications: [AudienceChange] { lock.withLock { _publications } }
    private var _inlineACK: InlineACK?
    private var _inlineDetailReads = 0
    var inlineACK: InlineACK? { get { lock.withLock { _inlineACK } } set { lock.withLock { _inlineACK = newValue } } }
    var inlineDetailReads: Int { lock.withLock { _inlineDetailReads } }
    private var _spatialBodies: [Data] = []
    var spatialAvailable: Bool { get { lock.withLock { _spatialAvailable } } set { lock.withLock { _spatialAvailable = newValue } } }
    var spatialBodies: [Data] { lock.withLock { _spatialBodies } }
    private var _deleteStatus = 204
    private var _deleteURLs: [URL] = []
    var deleteStatus: Int { get { lock.withLock { _deleteStatus } } set { lock.withLock { _deleteStatus = newValue } } }
    var deleteURLs: [URL] { lock.withLock { _deleteURLs } }
    var holdNext: Bool { get { lock.withLock { _holdNext } } set { lock.withLock { _holdNext = newValue } } }
    var failNextAfterCommit: Bool { get { lock.withLock { _failNextAfterCommit } } set { lock.withLock { _failNextAfterCommit = newValue } } }
    var forceConflict: Bool { get { lock.withLock { _forceConflict } } set { lock.withLock { _forceConflict = newValue } } }
    var hasHeldRequest: Bool { lock.withLock { held != nil } }
    var edits: [BackendPrivatePostEditsRequest] { lock.withLock { captured } }
    var records: [BackendMemory] { lock.withLock { Array(stored.values) } }

    func record(locationID: UUID = UUID(), latitude: Double = 47.61) -> BackendMemory {
        let date = Date(timeIntervalSince1970: 1_792_670_400)
        return .init(id: UUID(), ownerId: user.id, owner: user, kind: "reel", visibility: "private",
            location: .init(latitude: latitude, longitude: -122.33), caption: "Original", media: [],
            createdAt: date, publishedAt: nil, expiresAt: date.addingTimeInterval(86400),
            locationName: "A place", locationId: locationID)
    }

    func seed(_ records: [BackendMemory]) { lock.withLock { stored = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }) } }

    fileprivate func respond(_ operation: PrivateEditorProtocol) {
        do {
            if operation.request.httpMethod == "DELETE", let url = operation.request.url,
               url.path.hasPrefix("/v1/memories/"), let id = UUID(uuidString: url.lastPathComponent) {
                let status = lock.withLock {
                    _deleteURLs.append(url)
                    if _deleteStatus == 204 { stored.removeValue(forKey: id) }
                    return _deleteStatus
                }
                operation.respond(status: status, data: Data())
                return
            }
            if operation.request.url?.path == "/health" {
                operation.respond(data: try JSONSerialization.data(withJSONObject: ["features":
                    ["privatePostEditing": true, "postLocationOrganizing": spatialAvailable, "postPublication": publicationAvailable,
                     "bubblePostWithdrawal": publicationAvailable, "postTitles": titlesAvailable, "postCompletion": !legacyCompletion,
                     "postFriendsAudience": legacyCompletion || titlesAvailable, "sharedPostEditing": titlesAvailable,
                     "legacyBubbleEditing": legacyBubbleEditing, "inlinePostBubbles": inlineACK != nil]]))
                return
            }
            if let url = operation.request.url, operation.request.httpMethod == "GET",
               url.path.hasPrefix("/v1/media/"), let id = UUID(uuidString: url.lastPathComponent),
               lock.withLock({ stored.values.contains { $0.attachedMedia.contains { $0.id == id && $0.byteCount == 4 } } }) {
                operation.respond(data: Data([0xff, 0xd8, 0xff, 0xd9]))
                return
            }
            if let url = operation.request.url, operation.request.httpMethod == "GET", url.path.hasPrefix("/v1/memories/"),
               let id = UUID(uuidString: url.lastPathComponent), let latest = lock.withLock({ stored[id] }) {
                if let scenario = inlineACK {
                    lock.withLock { _inlineDetailReads += 1 }
                    if scenario == .detailOffline { operation.respond(status: 503, data: Data()); return }
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                operation.respond(data: try encoder.encode(latest))
                return
            }
            if let url = operation.request.url, operation.request.httpMethod == "PATCH", url.lastPathComponent == "publication",
               let id = UUID(uuidString: url.deletingLastPathComponent().lastPathComponent) {
                let change = try JSONDecoder().decode(AudienceChange.self, from: Self.body(operation.request))
                let row = lock.withLock { () -> BackendMemory? in
                    _publications.append(change)
                    guard let old = stored[id], old.editRevision == change.expectedRevision else { return nil }
                    let first = old.publishedAt ?? Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
                    var saved = BackendMemory(id: id, ownerId: old.ownerId, owner: old.owner, kind: old.kind,
                        visibility: change.visibility, location: old.location, caption: old.caption, media: old.media,
                        createdAt: old.createdAt, publishedAt: first, expiresAt: first.addingTimeInterval(86400),
                        cluster: old.cluster, locationName: old.locationName, locationId: old.locationId,
                        editRevision: change.expectedRevision + 1)
                    saved.title = old.title
                    saved.postCompleted = change.visibility == "private" && !_legacyCompletion ? true : nil
                    saved.inlineBubbles = old.inlineBubbles
                    saved.inlinePlaceCategories = old.inlinePlaceCategories
                    if _inlineACK == .membersHidden { saved.inlineBubbles = nil; saved.inlinePlaceCategories = nil }
                    stored[id] = saved
                    if _inlineACK == .thin || _inlineACK == .detailOffline { saved.inlineBubbles = nil; saved.inlinePlaceCategories = nil }
                    return saved
                }
                guard let row else { operation.respond(status: 409, data: Data()); return }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                operation.respond(data: try encoder.encode(row))
                return
            }
            if operation.request.url?.path == "/v1/post-locations", operation.request.httpMethod == "PUT" {
                let body = try Self.body(operation.request)
                let input = try JSONDecoder().decode(BackendPostSpatialEditsRequest.self, from: body)
                let (output, fail) = lock.withLock { () -> ([BackendMemory], Bool) in
                    _spatialBodies.append(body)
                    if let ids = receipts[input.mutationId] { return (ids.compactMap { stored[$0] }, false) }
                    let updated = input.posts.compactMap { edit -> BackendMemory? in
                        guard let old = stored[edit.id] else { return nil }
                        return .init(id: old.id, ownerId: old.ownerId, owner: old.owner, kind: old.kind,
                            visibility: old.visibility, location: edit.location, caption: old.caption, media: old.media,
                            createdAt: old.createdAt, publishedAt: old.publishedAt, expiresAt: old.expiresAt,
                            cluster: old.cluster, locationName: old.locationName, locationId: edit.locationId,
                            editRevision: edit.expectedRevision + 1)
                    }
                    for row in updated { stored[row.id] = row }
                    receipts[input.mutationId] = updated.map(\.id)
                    let fail = _failNextAfterCommit
                    _failNextAfterCommit = false
                    return (updated, fail)
                }
                if fail { operation.client?.urlProtocol(operation, didFailWithError: URLError(.networkConnectionLost)); return }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                operation.respond(data: try encoder.encode(["posts": output]))
                return
            }
            guard operation.request.url?.path == "/v1/private-posts", operation.request.httpMethod == "PUT" else {
                operation.respond(status: 404, data: Data())
                return
            }
            let input = try JSONDecoder().decode(BackendPrivatePostEditsRequest.self, from: Self.body(operation.request))
            let shouldHold = lock.withLock {
                captured.append(input)
                if _holdNext { _holdNext = false; held = (operation, input); return true }
                return false
            }
            if !shouldHold { finish(operation, input: input) }
        } catch { operation.client?.urlProtocol(operation, didFailWithError: error) }
    }

    func releaseHeld() {
        let value = lock.withLock { let value = held; held = nil; return value }
        if let (operation, input) = value { finish(operation, input: input) }
    }

    private func finish(_ operation: PrivateEditorProtocol, input: BackendPrivatePostEditsRequest) {
        if forceConflict {
            operation.respond(status: 409, data: Data("{\"error\":{\"code\":\"edit_conflict\",\"message\":\"Changed elsewhere\"}}".utf8))
            return
        }
        let (output, fail) = lock.withLock { () -> ([BackendMemory], Bool) in
            if let ids = receipts[input.mutationId] { return (ids.compactMap { stored[$0] }, false) }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let output = input.posts.map { edit -> BackendMemory in
                let prior = stored[edit.id]
                let date = prior?.createdAt ?? formatter.date(from: edit.capturedAt)!
                let priorMedia = Dictionary(uniqueKeysWithValues: (prior?.media ?? []).map { ($0.id, $0) })
                var saved = BackendMemory(id: edit.id, ownerId: user.id, owner: user, kind: "reel", visibility: prior?.visibility ?? "private",
                    location: edit.location, caption: edit.caption, media: edit.mediaIds.compactMap { priorMedia[$0] }, createdAt: date,
                    publishedAt: prior?.publishedAt, expiresAt: date.addingTimeInterval(86400),
                    cluster: prior?.cluster, locationName: edit.locationName, locationId: edit.locationId,
                    editRevision: (prior?.editRevision ?? 0) + 1)
                saved.inlineBubbles = edit.inlineBubbles ?? prior?.inlineBubbles
                saved.postCompleted = edit.postCompleted ?? prior?.postCompleted
                // Deliberately don't derive the expected wire spelling from the app's DTO.
                // A retained reference can resolve from the snapshot without a live source row.
                if let priorCluster = prior?.cluster,
                   let payload = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as? [String: Any],
                   let memberIDs = payload["legacyBubbleMemberIds"] as? [String] {
                    let frozen = Dictionary(uniqueKeysWithValues: priorCluster.members.map { ($0.id, $0) })
                    saved.cluster = .init(id: priorCluster.id, title: priorCluster.title,
                        members: memberIDs.compactMap(UUID.init(uuidString:)).compactMap { frozen[$0] ?? stored[$0] })
                    // Older locations may have no identity. A content-only write must not invent one.
                    saved.locationId = prior?.locationId
                }
                if let title = edit.title {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    saved.title = trimmed.isEmpty ? nil : trimmed
                } else {
                    saved.title = prior?.title
                }
                return saved
            }
            for record in output { stored[record.id] = record }
            receipts[input.mutationId] = output.map(\.id)
            let fail = _failNextAfterCommit
            _failNextAfterCommit = false
            return (output, fail)
        }
        if fail { operation.client?.urlProtocol(operation, didFailWithError: URLError(.networkConnectionLost)); return }
        do {
            struct Response: Encodable { let posts: [BackendMemory] }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            operation.respond(data: try encoder.encode(Response(posts: output)))
        } catch { operation.client?.urlProtocol(operation, didFailWithError: error) }
    }

    private static func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeContentData) }
            if count == 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}

private final class PrivateEditorProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (PrivateEditorProtocol) -> Void)?
    static func install(_ value: (@Sendable (PrivateEditorProtocol) -> Void)?) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.handler }?(self) }
    override func stopLoading() {}
    func respond(status: Int = 200, data: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
