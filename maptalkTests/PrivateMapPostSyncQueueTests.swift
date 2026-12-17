import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
struct PrivateMapPostSyncQueueTests {
    private func record(id: UUID = UUID(), locationID: UUID = UUID(), caption: String = "A moment") -> MapEditablePostRecord {
        .init(id: id, locationID: locationID, latitude: 47.61, longitude: -122.33,
            placeName: "Waterfront", caption: caption,
            photos: [.init(id: UUID(), url: URL(fileURLWithPath: "/owned/photo.jpg"))],
            audience: .privateOnly, createdAt: Date(timeIntervalSince1970: 1_792_670_400))
    }

    private func memory(_ record: MapEditablePostRecord, revision: Int) -> BackendMemory {
        let owner = BackendUser(id: UUID(), handle: "test")
        return .init(id: record.id, ownerId: owner.id, owner: owner, kind: "reel", visibility: "private",
            location: .init(latitude: record.latitude, longitude: record.longitude), caption: record.caption,
            media: [], createdAt: record.createdAt, publishedAt: nil, expiresAt: .distantFuture,
            locationName: record.placeName, locationId: record.locationID, editRevision: revision)
    }

    @Test
    func hydrationNeverBecomesAnAuthoredEdit() {
        let original = record()
        var hydrated = original
        hydrated.photos[0].url = URL(fileURLWithPath: "/new-container/Media/photo.jpg")
        #expect(PrivateMapPostSyncQueue.sameContent(original, hydrated))
        hydrated.caption = "Changed"
        #expect(!PrivateMapPostSyncQueue.sameContent(original, hydrated))
    }

    @Test
    func publishedProfileStartsOnItsOwnIDAndNeverIncludesAPrivateSibling() {
        let place = UUID(), owner = UUID()
        var first = record(locationID: place), second = record(locationID: place)
        let privateEntry = record(locationID: place)
        first.audience = .publicAll
        second.audience = .friends
        var start = first.mapPost(ownerID: owner)
        start.visibility = .publicAll
        let mixed = [privateEntry, second, first]
        let filtered = MapNotebookReaderScope.pages(mixed, all: false, starting: start, selectedID: first.id, retained: [])
        #expect(filtered.map(\.id) == [second.id, first.id])
        #expect(filtered.firstIndex(where: { $0.id == start.id }) == 1)
        #expect(MapNotebookReaderScope.pages(mixed, all: false, starting: privateEntry.mapPost(ownerID: owner),
                                              selectedID: privateEntry.id, retained: []).map(\.id) == [privateEntry.id])
        #expect(MapNotebookReaderScope.pages(mixed, all: true, starting: nil, selectedID: nil, retained: []) == mixed)
        first.audience = .privateOnly
        #expect(MapNotebookReaderScope.pages([privateEntry, second, first], all: false, starting: start,
                                              selectedID: first.id, retained: [first.id]).map(\.id) == [second.id, first.id])
    }

    @Test
    func independentTitlesAreConfirmedBeforeReceiptAndNeverDuplicatedInReader() throws {
        let baseline = record()
        var draft = baseline
        draft.title = "Harbor lights"
        var queue = PrivateMapPostSyncQueue()
        queue.acknowledged[draft.id] = .init(record: baseline, revision: 1)
        #expect(queue.needsSync(draft))
        #expect(!queue.samePublicationContent(baseline, draft))
        #expect(RealPost.readerMessage(title: draft.title, body: "Harbor lights\nSouth pier") == "Harbor lights\nSouth pier")
        let wire = BackendPrivatePostEdit(id: draft.id, expectedRevision: 1, location: .init(latitude: 0, longitude: 0),
            locationId: draft.locationID, locationName: draft.placeName, caption: draft.caption, mediaIds: [],
            capturedAt: "2026-10-22T00:00:00.000Z", title: draft.title)
        let mutation = PrivateMapPostSyncQueue.Mutation(id: UUID(), records: [draft], expectedRevisions: [draft.id: 1], posts: [wire])
        queue.inFlight = mutation
        var reply = memory(draft, revision: 2)
        #expect(throws: BackendClientError.self) { try queue.acknowledge(mutation, memories: [reply]) }
        #expect(queue.inFlight?.id == mutation.id && queue.acknowledged[draft.id]?.revision == 1)
        reply.title = draft.title
        try queue.acknowledge(mutation, memories: [reply])
        #expect(!queue.needsSync(draft) && queue.inFlight == nil)
    }

    @Test
    func acknowledgementAdvancesRevisionButRetainsLaterDesiredEdit() throws {
        let frozen = record()
        let mutation = PrivateMapPostSyncQueue.Mutation(id: UUID(), records: [frozen],
            expectedRevisions: [frozen.id: 4], posts: nil)
        var queue = PrivateMapPostSyncQueue()
        queue.inFlight = mutation
        var desired = frozen
        desired.caption = "Typed while the upload was running"
        try queue.acknowledge(mutation, memories: [memory(frozen, revision: 5)])
        #expect(queue.acknowledged[frozen.id]?.revision == 5)
        #expect(queue.inFlight == nil)
        #expect(!queue.needsSync(frozen))
        #expect(queue.needsSync(desired))
        #expect(desired.caption == "Typed while the upload was running")
    }

    @Test
    func replayOfLaterRevisionDoesNotRebaseAndOverwriteAnotherDevice() throws {
        let frozen = record()
        let mutation = PrivateMapPostSyncQueue.Mutation(id: UUID(), records: [frozen],
            expectedRevisions: [frozen.id: 4], posts: nil)
        var queue = PrivateMapPostSyncQueue()
        queue.inFlight = mutation
        do {
            try queue.acknowledge(mutation, memories: [memory(frozen, revision: 7)])
            Issue.record("A later server edit must require explicit recovery")
        } catch {
            #expect(queue.inFlight?.id == mutation.id)
            #expect(queue.acknowledged[frozen.id] == nil)
        }
    }

    @Test
    func relaunchKeepsExactFrozenBodyAndSeparateDesiredState() throws {
        let frozen = record()
        var desired = frozen
        desired.caption = "New text while disconnected"
        let edit = BackendPrivatePostEdit(id: frozen.id, expectedRevision: 2,
            location: .init(latitude: frozen.latitude, longitude: frozen.longitude),
            locationId: frozen.locationID, locationName: frozen.placeName, caption: frozen.caption,
            mediaIds: [UUID()], capturedAt: "2026-10-22T00:00:00.000Z")
        var queue = PrivateMapPostSyncQueue()
        queue.inFlight = .init(id: UUID(), records: [frozen], expectedRevisions: [frozen.id: 2],
            expectedSourceGroups: [.init(locationId: frozen.locationID, postIds: [frozen.id])], posts: [edit])
        queue.conflict = "Keep local changes"
        let saved = PrivateMapPostEditorDiskState(formatVersion: 1, namespace: "account.server",
            records: [desired], preferredRecordIDs: [desired.locationID: desired.id], queue: queue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let restored = try JSONDecoder().decode(PrivateMapPostEditorDiskState.self, from: encoder.encode(saved))
        #expect(restored.records[0].caption == desired.caption)
        #expect(restored.queue.inFlight?.records[0].caption == frozen.caption)
        #expect(try encoder.encode(restored.queue.inFlight) == encoder.encode(queue.inFlight))
        #expect(restored.queue.conflict == queue.conflict)
    }

    @Test
    func wholeGroupAssertionsUseServerBaselineAndNeverUnsyncedLocalIDs() {
        let location = UUID()
        let first = record(locationID: location)
        let second = record(locationID: location)
        let local = record(locationID: location)
        var queue = PrivateMapPostSyncQueue()
        queue.acknowledged[first.id] = .init(record: first, revision: 1)
        queue.acknowledged[second.id] = .init(record: second, revision: 2)
        queue.pendingWholeGroupRecordIDs = [first.id, second.id, local.id]
        let groups = queue.sourceGroups(for: [first.id, second.id, local.id])
        #expect(groups.count == 1)
        #expect(groups.first?.locationId == location)
        #expect(Set(groups.first?.postIds ?? []) == [first.id, second.id])
    }

    @Test
    func splittingOnePostDoesNotAssertTheWholeGroup() {
        let original = record()
        var queue = PrivateMapPostSyncQueue()
        queue.acknowledged[original.id] = .init(record: original, revision: 0)
        #expect(queue.sourceGroups(for: [original.id]).isEmpty)
    }

    @Test
    func batchesIndependentPlacesWithoutSplittingLargeMixedGroupOrLosingUnsentMembership() throws {
        let large = UUID()
        var queue = PrivateMapPostSyncQueue()
        var desired: [MapEditablePostRecord] = []
        for i in 0..<103 {
            var row = record(locationID: i < 101 ? large : UUID())
            if i.isMultiple(of: 2) { row.audience = .publicAll }
            queue.acknowledged[row.id] = .init(record: row, revision: 4)
            queue.pendingWholeGroupRecordIDs.insert(row.id)
            row.latitude += 0.01
            desired.append(row)
        }
        try queue.freezeNext(available: desired, changed: desired, supportsSpatial: true)
        #expect(Set(queue.inFlight?.spatialPosts?.map(\.id) ?? []) == Set(desired.suffix(2).map(\.id)))
        #expect(queue.pendingWholeGroupRecordIDs == Set(desired.prefix(101).map(\.id)))
    }

    @Test
    func waitingForSpatialSupportDoesNotBlockAnUnrelatedPrivateCaption() throws {
        var queue = PrivateMapPostSyncQueue()
        var publicPost = record()
        publicPost.audience = .publicAll
        var privatePost = record()
        for row in [publicPost, privatePost] { queue.acknowledged[row.id] = .init(record: row, revision: 2) }
        publicPost.longitude += 0.01
        privatePost.caption = "An independent note"
        queue.pendingWholeGroupRecordIDs = [publicPost.id]
        try queue.freezeNext(available: [publicPost, privatePost], changed: [publicPost, privatePost], supportsSpatial: false)
        #expect(queue.inFlight?.records.map(\.id) == [privatePost.id] && queue.inFlight?.spatialPosts == nil)
        #expect(queue.pendingWholeGroupRecordIDs == [publicPost.id])
    }

    @Test
    func aLongDraftDoesNotBlockItsValidSiblingAndCanBeCorrected() throws {
        let group = UUID()
        var local = record(locationID: group, caption: String(repeating: "🌊", count: 1_101))
        let sibling = record(locationID: group, caption: "Another moment")
        var queue = PrivateMapPostSyncQueue()
        try queue.freezeNext(available: [local, sibling], changed: [local, sibling], supportsSpatial: true)
        #expect(queue.inFlight?.records.map(\.id) == [sibling.id])
        #expect(local.caption.utf16.count == 2_202)
        queue.inFlight = nil
        #expect(throws: PrivatePostTextIssue.self) {
            try queue.freezeNext(available: [local], changed: [local], supportsSpatial: true)
        }
        #expect(queue.inFlight == nil)
        local.caption = "Surf at dusk"
        try queue.freezeNext(available: [local], changed: [local], supportsSpatial: true)
        #expect(queue.inFlight?.records.first?.id == local.id)
    }

    @Test
    func moreThanOneHundredContentOnlyEditsAtOnePinCanSyncInBatches() throws {
        let group = UUID()
        let rows = (0..<101).map { _ in record(locationID: group) }
        var queue = PrivateMapPostSyncQueue()
        try queue.freezeNext(available: rows, changed: rows, supportsSpatial: true)
        #expect(queue.inFlight?.records.map(\.id) == Array(rows.prefix(100)).map(\.id))
        #expect(queue.inFlight?.expectedSourceGroups.isEmpty == true)
    }

    @Test
    func legacyNilLocationIdentityIsNotInventedAsAServerGroup() {
        let original = record()
        var queue = PrivateMapPostSyncQueue()
        queue.acknowledged[original.id] = .init(record: original, revision: 0, hasServerLocationIdentity: false)
        queue.pendingWholeGroupRecordIDs = [original.id]
        #expect(queue.sourceGroups(for: [original.id]).isEmpty)
    }

    @Test
    func spatialMembershipIncludesLegacyPinAfterAnotherPostJoinsIt() {
        var origin = record()
        origin.locationID = origin.id
        let joined = record(locationID: origin.id)
        var queue = PrivateMapPostSyncQueue()
        queue.acknowledged[origin.id] = .init(record: origin, revision: 0, hasServerLocationIdentity: false)
        queue.acknowledged[joined.id] = .init(record: joined, revision: 1)
        queue.pendingWholeGroupRecordIDs = [origin.id, joined.id]
        let groups = queue.sourceGroups(for: [origin.id, joined.id], includingLegacySpatial: true)
        #expect(groups.count == 1 && groups.first?.locationId == origin.id)
        #expect(Set(groups.first?.postIds ?? []) == [origin.id, joined.id])
    }

    @Test
    func privateMediaContainerRecoveryNeverCrossesAccountOrServer() {
        let filename = "3F218EDC-E117-46C9-8E26-019B44796D19-poster.jpg"
        let old = URL(fileURLWithPath: "/old/Library/Application Support/PrivateMapPostEditors/account.server/Media/\(filename)")
        let current = URL(fileURLWithPath: "/new/Library/Application Support/PrivateMapPostEditors/account.server/Media")
        let expected = current.appendingPathComponent(filename)
        #expect(MapEditablePostMediaPaths.recoveredPrivateURL(old, in: current, fileExists: { $0 == expected }) == expected)
        let foreign = URL(fileURLWithPath: "/new/Library/Application Support/PrivateMapPostEditors/another.server/Media")
        #expect(MapEditablePostMediaPaths.recoveredPrivateURL(old, in: foreign, fileExists: { _ in
            Issue.record("Cross-account recovery must not touch the file system")
            return true
        }) == old)
    }

    @Test
    func formalStoreNeverImportsMockAndRetainsNamedEmptyAndUnnamedMediaAcrossAccounts() throws {
        let account = User(id: UUID(), handle: "private-editor-test", avatarURL: nil)
        let defaultsName = "private-editor-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: defaultsName))
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let backend = BackendStore(user: account, api: BackendAPI(baseURL: URL(string: "https://editor-a.invalid")!),
            storageDirectory: temporary.appendingPathComponent("a"), automaticallySync: false, observesConnectivity: false)
        let other = BackendStore(user: account, api: BackendAPI(baseURL: URL(string: "https://editor-b.invalid")!),
            storageDirectory: temporary.appendingPathComponent("b"), automaticallySync: false, observesConnectivity: false)
        // An inactive transport gives a deterministic offline disk-only test.
        backend.clearLocalMedia()
        other.clearLocalMedia()
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrivateMapPostEditors")
        let store = MapEditablePostPreviewStore(defaults: defaults)
        defer {
            store.configure(accountID: UUID())
            defaults.removePersistentDomain(forName: defaultsName)
            try? FileManager.default.removeItem(at: temporary)
            try? FileManager.default.removeItem(at: root.appendingPathComponent(backend.privateMapEditorNamespace))
            try? FileManager.default.removeItem(at: root.appendingPathComponent(other.privateMapEditorNamespace))
        }
        store.configure(accountID: account.id)
        store.seedDemoIfNeeded(at: .init(latitude: 47.61, longitude: -122.33), name: "Mock only")
        store.close()
        #expect(!store.records.isEmpty)
        store.configure(backend: backend)
        #expect(store.records.isEmpty)
        store.seedDemoIfNeeded(at: .init(latitude: 47.61, longitude: -122.33), name: "Must not seed")
        #expect(store.records.isEmpty)
        store.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var named = try #require(store.selectedRecord)
        named.placeName = "My private place"
        store.update(named)
        store.close()
        store.openNew(at: .init(latitude: 47.62, longitude: -122.33))
        var media = try #require(store.selectedRecord)
        media.photos = [.init(url: URL(fileURLWithPath: "/owned/durable-test.jpg"))]
        store.update(media)
        store.close()
        store.configure(backend: other)
        #expect(store.records.isEmpty)
        store.configure(backend: backend)
        #expect(Set(store.records.map(\.id)) == [named.id, media.id])
        #expect(store.records.first { $0.id == media.id }?.photos == media.photos)
        #expect(store.records.allSatisfy { $0.audience == .privateOnly })
    }
}
