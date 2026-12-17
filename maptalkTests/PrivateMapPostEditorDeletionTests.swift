import CoreLocation
import Foundation
import Testing
@testable import maptalk

extension PrivateMapPostEditorIntegrationTests {
    @Test
    func mapDeleteSharedOriginalChecksOwnershipAndKeepsPrivateSibling() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let location = UUID()
        let sibling = context.fixture.record(locationID: location)
        let shared = BackendMemory(id: UUID(), ownerId: sibling.ownerId, owner: sibling.owner,
            kind: "reel", visibility: "public", location: sibling.location, caption: "Shared",
            media: [], createdAt: sibling.createdAt, publishedAt: sibling.createdAt,
            expiresAt: sibling.expiresAt, locationName: sibling.locationName, locationId: location)
        try await context.seed([sibling, shared], projectedPublic: [shared])
        let record = try #require(context.editor.records.first { $0.id == shared.id })
        await #expect(throws: BackendClientError.self) {
            try await context.editor.deleteMapOriginal(record, owner: UUID())
        }
        #expect(context.fixture.deleteURLs.isEmpty)
        context.fixture.deleteStatus = 409
        await #expect(throws: BackendClientError.self) {
            try await context.editor.deleteMapOriginal(record, owner: sibling.ownerId)
        }
        #expect(context.editor.records.count == 2)
        context.fixture.deleteStatus = 204
        try await context.editor.deleteMapOriginal(record, owner: sibling.ownerId)
        #expect(context.fixture.deleteURLs.count == 2)
        #expect(context.fixture.deleteURLs.allSatisfy { UUID(uuidString: $0.lastPathComponent) == shared.id })
        #expect(context.backend.privateMapEditorDeletedIDs.contains(shared.id))
        #expect(try context.diskState().records.map(\.id) == [sibling.id])
    }

    @Test
    func deleteUnselectedFolderChildUsesItsRevisionAndKeepsOtherChildAndSelection() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let location = UUID()
        let target = context.fixture.record(locationID: location)
        let sibling = context.fixture.record(locationID: location)
        try await context.seed([target, sibling])
        context.editor.select(sibling.id)
        #expect(context.editor.canDeleteEntry(target.id))
        let original = try #require(context.editor.records.first { $0.id == target.id })
        try await context.editor.deleteMapOriginal(original, owner: target.ownerId)
        let url = try #require(context.fixture.deleteURLs.onlyURL)
        #expect(UUID(uuidString: url.lastPathComponent) == target.id)
        #expect(url.query == "expectedPrivateEditRevision=0")
        #expect(context.backend.privateMapEditorDeletedIDs.contains(target.id))
        #expect(context.editor.selectedID == sibling.id)
        #expect(try context.diskState().records.map(\.id) == [sibling.id])
        #expect(try context.diskState().queue.acknowledged[target.id] == nil)
        context.editor.resumeSync()
        #expect(context.editor.records.map(\.id) == [sibling.id])
    }

    @Test
    func deleteDoesNotHideEntryOrFallBackOnConflictUnsupportedServerOrUnconfirmedResponse() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let target = context.fixture.record()
        try await context.seed([target])
        for status in [409, 422, 200] {
            context.fixture.deleteStatus = status
            await #expect(throws: BackendClientError.self) { try await context.editor.deleteEntry(target.id) }
            #expect(context.editor.records.contains { $0.id == target.id })
            #expect(try context.diskState().queue.acknowledged[target.id] != nil)
        }
        #expect(context.fixture.deleteURLs.count == 3)
        #expect(context.fixture.deleteURLs.allSatisfy { $0.query == "expectedPrivateEditRevision=0" })
        #expect(context.backend.privateMapEditorDeletedIDs.isEmpty)
    }

    @Test
    func deletingALocallyCreatedEntryBeforeSyncNeedsNoNetworkAndDoesNotReturnOnRelaunch() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var record = try #require(context.editor.selectedRecord)
        record.caption = "Unsent"
        context.editor.update(record)
        // movePlace queues whole-pin membership, even for a never-sent
        // singleton. This does not freeze a request or give it a server ID.
        context.editor.movePlace(record.locationID, to: .init(latitude: 47.62, longitude: -122.32))
        #expect(try context.diskState().queue.pendingWholeGroupRecordIDs == [record.id])
        try await context.editor.deleteEntry(record.id)
        #expect(context.fixture.deleteURLs.isEmpty)
        #expect(context.fixture.edits.isEmpty)
        #expect(try context.diskState().records.isEmpty)
        #expect(try context.diskState().queue.pendingWholeGroupRecordIDs.isEmpty)
        let restored = context.makeEditor()
        restored.configure(backend: context.backend)
        defer { restored.configure(accountID: UUID()) }
        #expect(restored.records.isEmpty)
    }

    @Test
    func deletingMovedDraftNeverQueuesOrDeletesItsPublishedSibling() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let group = UUID()
        let target = context.fixture.record(locationID: group)
        let sibling = BackendMemory(id: UUID(), ownerId: target.ownerId, owner: target.owner,
            kind: "reel", visibility: "public", location: target.location, caption: "Published sibling",
            media: [], createdAt: target.createdAt, publishedAt: target.createdAt,
            expiresAt: target.expiresAt, locationName: target.locationName, locationId: group)
        try await context.seed([target, sibling], projectedPublic: [sibling])
        context.editor.movePlace(group, to: .init(latitude: 47.62, longitude: -122.32))
        // The older server can't freeze the mixed spatial save. Private
        // deletion is an independent exact-ID, revision-checked operation.
        try await waitUntil { context.editor.syncIssue != nil && !context.editor.isSyncing }
        context.fixture.deleteStatus = 409
        await #expect(throws: BackendClientError.self) { try await context.editor.deleteEntry(target.id) }
        let pending = try context.diskState()
        #expect(pending.queue.pendingWholeGroupRecordIDs.isEmpty)
        #expect(pending.records.first { $0.id == target.id }?.latitude == 47.62)
        #expect(pending.records.first { $0.id == sibling.id }?.locationID == group)
        context.fixture.deleteStatus = 204
        try await context.editor.deleteEntry(target.id)
        let queue = try context.diskState().queue
        #expect(context.fixture.deleteURLs.count == 2)
        #expect(context.fixture.deleteURLs.allSatisfy { $0.query == "expectedPrivateEditRevision=0"
            && UUID(uuidString: $0.lastPathComponent) == target.id })
        #expect(queue.pendingWholeGroupRecordIDs.isEmpty)
        #expect(queue.sourceGroups(for: [sibling.id]).isEmpty)
        #expect(context.editor.records.first?.latitude == sibling.location.latitude)
        #expect(context.editor.records.map(\.id) == [sibling.id])
        #expect(!context.editor.canDeleteEntry(sibling.id))
    }

    @Test
    func unrelatedConflictDoesNotBlockDeletionOrChangeItsFrozenRequest() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let target = context.fixture.record(), other = context.fixture.record()
        try await context.seed([target, other])
        context.fixture.forceConflict = true
        context.editor.select(other.id)
        var desired = try #require(context.editor.selectedRecord)
        desired.caption = "Must keep this edit"
        context.editor.update(desired)
        context.editor.commitPendingEdits()
        try await waitUntil { context.editor.hasSyncConflict && !context.editor.isSyncing }
        let before = try #require(context.diskState().queue.inFlight)
        await #expect(throws: BackendClientError.self) { try await context.editor.deleteEntry(other.id) }
        try await context.editor.deleteEntry(target.id)
        let after = try #require(context.diskState().queue.inFlight)
        #expect(context.editor.hasSyncConflict)
        #expect(after.id == before.id && after.records == before.records)
        #expect(context.fixture.deleteURLs.count == 1)
        #expect(context.editor.selectedRecord?.caption == "Must keep this edit")
    }

    @Test
    func deleteDoesNotDiscardAFrozenCreateBeforeAcknowledgement() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        context.fixture.holdNext = true
        context.editor.openNew(at: .init(latitude: 47.61, longitude: -122.33))
        var record = try #require(context.editor.selectedRecord)
        record.caption = "Already being saved"
        context.editor.update(record)
        context.editor.commitPendingEdits()
        try await waitUntil { context.fixture.hasHeldRequest }
        let id = record.id
        await #expect(throws: BackendClientError.self) { try await context.editor.deleteEntry(id) }
        #expect(context.fixture.deleteURLs.isEmpty)
        #expect(try context.diskState().queue.inFlight?.records.map(\.id) == [id])
        context.fixture.releaseHeld()
        try await waitUntil { !context.editor.isSyncing }
        try await context.editor.deleteEntry(id)
        #expect(context.fixture.deleteURLs.onlyURL?.query == "expectedPrivateEditRevision=1")
    }
}

private extension Array where Element == URL {
    var onlyURL: URL? { count == 1 ? first : nil }
}
