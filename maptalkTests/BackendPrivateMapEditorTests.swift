import Foundation
import Combine
import Testing
@testable import maptalk

@MainActor
@Suite(.serialized)
struct BackendPrivateMapEditorTests {
    @Test
    func createRevisionIsExplicitNullAndLegacyMemoryStillDecodes() throws {
        let fixture = PrivateMapFixture()
        let edit = fixture.edit(id: UUID(), revision: nil)
        let bytes = try JSONEncoder().encode(edit)
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(object["expectedRevision"] is NSNull)
        #expect(try JSONDecoder().decode(BackendPrivatePostEdit.self, from: bytes).expectedRevision == nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let restored = try decoder.decode(BackendMemory.self, from: encoder.encode(fixture.original))
        #expect(restored.editRevision == nil)
    }

    @Test func inlineGuestReaderRechecksParentAndEachExactMemberWithoutArchiveFallback() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let fixture = context.fixture, owner = BackendUser(id: UUID(), handle: "friend")
        let a = fixture.record(id: UUID(), visibility: "public", owner: owner)
        let revoked = fixture.record(id: UUID(), visibility: "friends", owner: owner)
        let other = fixture.record(id: UUID(), visibility: "public", owner: owner)
        var parent = fixture.record(id: UUID(), visibility: "public", owner: owner)
        parent.inlineBubbles = [.init(offset: 2, memberIds: [a.id, revoked.id]), .init(offset: 2, memberIds: [other.id])]
        // A local (stale) copy is not a grant. The selected member vanished
        // between GET parent and GET member.
        try await context.seed(mine: [parent, revoked, other])
        fixture.serveMemories([parent, a, other])
        let rows = try await context.store.readInlineBubbleMembers(parentID: parent.id, offset: 2, requestedIDs: [a.id, revoked.id])
        #expect(rows.map(\.id) == [a.id])
        #expect(!fixture.requests.contains { $0.path.lowercased().contains(other.id.uuidString.lowercased()) })
        #expect(fixture.requests.allSatisfy { $0.authorization == "Bearer private-map-test" })

        parent.inlineBubbles = nil // A new viewer-scoped parent read now hides this group entirely.
        fixture.serveMemories([parent, a])
        let before = fixture.requests.count
        let invisible = try await context.store.hydrateInlineBubbleMember(parentID: parent.id, offset: 2, memberID: a.id)
        #expect(invisible == nil)
        #expect(fixture.requests.count == before + 1, "Do not even probe the member when the parent no longer includes it")

        fixture.serveMemories([a]) // The parent itself was withdrawn. No cached read allowed.
        let requestCount = fixture.requests.count
        do {
            _ = try await context.store.readInlineBubbleMembers(parentID: parent.id, offset: 2, requestedIDs: [a.id])
            Issue.record("A cached Post must not authorize a withdrawn link.")
        } catch let BackendClientError.http(status, _, _) { #expect(status == 404) }
        #expect(fixture.requests.count == requestCount + 1)
    }

    @Test func publishedInlineReplayKeepsSeparateSamePlaceVisitsInAuthoredOrder() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let fixture = context.fixture
        let location = BackendCoordinate(latitude: 37.3, longitude: -122)
        let place = BackendPlace(id: UUID(), sourceId: nil, name: "Coffee", category: "coffee", coordinate: location)
        func visit() -> BackendMemory {
            .init(id: UUID(), ownerId: fixture.user.id, owner: fixture.user, kind: "poi", visibility: "public",
                  location: location, caption: "", place: place, media: [], createdAt: fixture.date,
                  publishedAt: fixture.date, expiresAt: fixture.date.addingTimeInterval(86400))
        }
        let first = visit(), last = visit(), post = fixture.record(id: UUID(), visibility: "public")
        let ids = [first.id, post.id, last.id]
        var parent = fixture.record(id: UUID(), visibility: "public")
        parent.inlineBubbles = [.init(offset: 0, memberIds: ids)]
        fixture.serveMemories([parent, last, post, first])
        let rows = try await context.store.readInlineBubbleMembers(parentID: parent.id, offset: 0, requestedIDs: ids)
        let scope = try #require(PublishedInlineReplayProjection.scope(id: UUID(), parent: parent, rows: rows,
            project: context.store.projectInlineBubbleMember, user: context.store.user(for:)))
        #expect(scope.storyItems.map(\.id) == ids)
        #expect(scope.sequenceItems.map(\.id) == ids)
        #expect(scope.journey.pois.map(\.id) == [place.id, place.id])
        #expect(scope.journey.pois.map { $0.checkIns.map(\.id) } == [[first.id], [last.id]])
        #expect(!scope.journey.isPublishedSnapshot)

        // A neighbor at the same text offset still references first; that
        // must not keep it on the original group's selected page.
        let extra = UUID()
        parent.inlineBubbles = [.init(offset: 0, memberIds: [post.id, last.id]),
                                .init(offset: 0, memberIds: [first.id, extra])]
        fixture.serveMemories([parent, first, post, last])
        let before = fixture.requests.count
        let removed = try await context.store.hydrateInlineBubbleMember(parentID: parent.id, offset: 0,
            memberID: first.id, matching: ids)
        #expect(removed == nil)
        #expect(fixture.requests.count == before + 1)
    }

    @Test
    func sourceSnapshotExcludesPublicForeignClusterAndOldOutboxWithoutDroppingMediaIDs() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let fixture = context.fixture
        let media = BackendMedia(id: UUID(), mimeType: "image/jpeg", byteCount: 12, path: "/unused")
        let privateRecord = fixture.record(id: UUID(), media: [media])
        let publicRecord = fixture.record(id: UUID(), visibility: "public")
        let foreign = fixture.record(id: UUID(), owner: .init(id: UUID(), handle: "other"))
        var clustered = fixture.record(id: UUID())
        clustered.cluster = .init(id: UUID(), title: "Immutable snapshot", members: [])
        let queued = fixture.queued(id: UUID())
        try await context.seed(mine: [privateRecord, publicRecord, foreign, clustered], queued: [queued])
        let sources = context.store.privateMapEditorRecords
        #expect(sources.map(\.id) == [privateRecord.id])
        let source = try #require(sources.first)
        #expect(source.revision == 0)
        #expect(source.media.map(\.id) == [media.id])
        #expect(source.media.first?.localURL == nil)
        #expect(source.post.attachments.isEmpty)
        #expect(context.fixture.requests.isEmpty, "Reading the snapshot never fetches unsigned media URLs")
    }

    @Test
    func acceptedBatchUpdatesPrivateArchiveAndDurableCacheWithoutMutatingOldQueue() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let first = context.fixture.original
        let second = context.fixture.record(id: UUID())
        let queued = context.fixture.queued(id: UUID())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let queueBytes = try encoder.encode(queued)
        try await context.seed(mine: [first, second], queued: [queued])
        let locationID = UUID()
        let edits = [first, second].map {
            context.fixture.edit(id: $0.id, revision: 0, locationID: locationID, caption: "Moved privately")
        }
        let groups = [BackendPrivatePostSourceGroup(locationId: first.locationId!, postIds: [first.id]),
                      BackendPrivatePostSourceGroup(locationId: second.locationId!, postIds: [second.id])]
        let result = try await context.store.applyPrivateMapEdits(mutationID: UUID(), posts: edits,
                                                                 expectedSourceGroups: groups)
        #expect(Set(result.map(\.id)) == Set([first.id, second.id]))
        #expect(result.allSatisfy { $0.visibility == "private" && $0.editRevision == 1 })
        #expect(context.store.privateMapEditorRecords.allSatisfy { $0.post.locationID == locationID })
        #expect(context.store.ownedMemories[first.id]?.createdAt == first.createdAt)
        #expect(context.store.ownPublicReels.isEmpty)
        #expect(context.store.feedReels.value.isEmpty)
        #expect(context.store.pendingMemoryMutations.isEmpty)
        let saved = try #require(try await BackendLocalStateDisk(directory: context.directory).load())
        #expect(saved.mine.first { $0.id == first.id }?.editRevision == 1)
        let savedQueue = try #require(saved.queued.first)
        #expect(try encoder.encode(savedQueue) == queueBytes)
        #expect(context.fixture.requests.allSatisfy { $0.method == "PUT" && $0.path == "/v1/private-posts" })
        let request = try #require(context.fixture.requests.first)
        let sent = try JSONDecoder().decode(BackendPrivatePostEditsRequest.self, from: request.body)
        #expect(sent.expectedSourceGroups.map(\.locationId) == groups.map(\.locationId))
        #expect(sent.expectedSourceGroups.map(\.postIds) == groups.map(\.postIds))
    }

    @Test(arguments: PrivateMapFixture.Reply.allCases.filter { $0 != .valid })
    private func invalidServerConfirmationNeverChangesTheArchive(reply: PrivateMapFixture.Reply) async throws {
        let context = PrivateMapContext(reply: reply)
        defer { context.finish() }
        try await context.seed(mine: [context.fixture.original])
        do {
            _ = try await context.store.applyPrivateMapEdits(mutationID: UUID(),
                posts: [context.fixture.edit(id: context.fixture.original.id, revision: 0)])
            Issue.record("Invalid private edit confirmation must fail")
        } catch {
            #expect(context.store.ownedMemories[context.fixture.original.id]?.caption == "Original")
            #expect(context.store.pendingMemoryMutations.isEmpty)
        }
    }

    @Test
    func publicAndQueuedIDsAreRejectedBeforeTheRequest() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let publicRecord = context.fixture.record(id: UUID(), visibility: "public")
        let queued = context.fixture.queued(id: UUID())
        try await context.seed(mine: [publicRecord], queued: [queued])
        for id in [publicRecord.id, queued.id] {
            do {
                _ = try await context.store.applyPrivateMapEdits(mutationID: UUID(),
                    posts: [context.fixture.edit(id: id, revision: 0)])
                Issue.record("Public and legacy-queued Posts must not enter the private editor")
            } catch { }
        }
        #expect(context.fixture.requests.isEmpty)
    }

    @Test
    func newerPrivateRevisionSupersedesOlderPrivacyOverride() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        var older = context.fixture.original
        older.editRevision = 1
        var newer = older
        newer.editRevision = 2
        try await context.seed(mine: [newer], privateOverrides: [older])
        #expect(context.store.privateMapEditorRecords.map(\.revision) == [2])
    }

    @Test
    func capabilityReadIsExplicitAndDoesNotPublishOrUpload() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        #expect(context.store.supportsPrivateMapEditing == nil)
        #expect(try await context.store.preparePrivateMapEditor())
        #expect(context.store.supportsPrivateMapEditing == true)
        #expect(context.fixture.requests.map(\.path) == ["/health"])
        #expect(context.fixture.requests.allSatisfy { $0.method == "GET" })
    }

    @Test
    func identicalCreateRetryAcceptsCurrentRevisionReceiptWithoutRepublishing() async throws {
        let context = PrivateMapContext(reply: .valid, responseRevision: 3)
        defer { context.finish() }
        let mutationID = UUID()
        let edit = context.fixture.edit(id: UUID(), revision: nil)
        _ = try await context.store.applyPrivateMapEdits(mutationID: mutationID, posts: [edit])
        _ = try await context.store.applyPrivateMapEdits(mutationID: mutationID, posts: [edit])
        let requests = context.fixture.requests
        #expect(requests.count == 2)
        #expect(requests[0].body == requests[1].body)
        #expect(context.store.privateMapEditorRecords.map(\.revision) == [3])
        #expect(context.store.archive.privateReels.count == 1)
    }

    @Test
    func photoUploadUsesStableKeyAndPreservesOwnedSource() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let source = context.directory.appendingPathComponent("source.jpg")
        try FileManager.default.createDirectory(at: context.directory, withIntermediateDirectories: true)
        let bytes = Data([255, 216, 255, 224, 1, 2, 3, 255, 217])
        try bytes.write(to: source)
        let localID = UUID()
        let first = try await context.store.uploadPrivateMapMedia(localID: localID, url: source, videoURL: nil)
        let second = try await context.store.uploadPrivateMapMedia(localID: localID, url: source, videoURL: nil)
        #expect(first.id == second.id)
        #expect(try Data(contentsOf: source) == bytes)
        #expect(context.fixture.requests.map(\.idempotencyKey) == [localID.uuidString, localID.uuidString])
        #expect(context.fixture.requests.allSatisfy { $0.body == bytes && $0.authorization == "Bearer private-map-test" })
    }

    @Test
    func inactiveAccountCannotUploadOrApplyAndNamespacesIncludeServer() async throws {
        let context = PrivateMapContext()
        defer { context.finish() }
        let otherAPI = BackendAPI(baseURL: URL(string: "https://another-private-map.invalid")!)
        let other = BackendStore(user: context.fixture.user.user, api: otherAPI,
            storageDirectory: context.directory.appendingPathComponent("other"), automaticallySync: false, observesConnectivity: false)
        defer { other.clearLocalMedia() }
        #expect(context.store.privateMapEditorNamespace != other.privateMapEditorNamespace)
        context.store.clearLocalMedia()
        do {
            _ = try await context.store.applyPrivateMapEdits(mutationID: UUID(),
                posts: [context.fixture.edit(id: UUID(), revision: nil)])
            Issue.record("Signed-out account must not send an edit")
        } catch { }
        do {
            _ = try await context.store.uploadPrivateMapMedia(localID: UUID(),
                url: URL(fileURLWithPath: "/unused.jpg"), videoURL: nil)
            Issue.record("Signed-out account must not send media")
        } catch { }
        #expect(context.fixture.requests.isEmpty)
        #expect(context.store.privateMapEditorRecords.isEmpty)
    }
}

@MainActor
private final class PrivateMapContext {
    let fixture: PrivateMapFixture
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("private-map-\(UUID())")
    let session: URLSession
    let store: BackendStore

    init(reply: PrivateMapFixture.Reply = .valid, responseRevision: Int? = nil) {
        let fixture = PrivateMapFixture(reply: reply, responseRevision: responseRevision)
        self.fixture = fixture
        PrivateMapURLProtocol.install { [fixture] in fixture.respond(to: $0) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PrivateMapURLProtocol.self]
        session = URLSession(configuration: configuration)
        let api = BackendAPI(baseURL: URL(string: "https://private-map-test.invalid")!, session: session)
        api.token = "private-map-test"
        store = BackendStore(user: fixture.user.user, api: api, storageDirectory: directory,
            automaticallySync: false, observesConnectivity: false)
    }

    func seed(mine: [BackendMemory], queued: [QueuedPublication] = [], privateOverrides: [BackendMemory] = []) async throws {
        let state = BackendLocalState(ownerID: fixture.user.id, server: store.api.baseURL.absoluteString,
            user: fixture.user, mine: mine, queued: queued, privateOverrides: privateOverrides)
        try await BackendLocalStateDisk(directory: directory).save(state, revision: 1)
        #expect(await store.restoreCachedState())
    }

    func finish() {
        store.clearLocalMedia()
        session.invalidateAndCancel()
        PrivateMapURLProtocol.install(nil)
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class PrivateMapFixture: @unchecked Sendable {
    enum Reply: CaseIterable, Sendable { case valid, publicRecord, foreignOwner, missingRevision, duplicateRecord }
    struct Request: Sendable {
        let path: String
        let method: String
        let body: Data
        let idempotencyKey: String?
        let authorization: String?
    }
    let user = BackendUser(id: UUID(), handle: "private_map_owner")
    let date = Date(timeIntervalSince1970: 1_792_670_400)
    let originalID = UUID()
    private let lock = NSLock()
    private var captured: [Request] = []
    private var readerMemories: [UUID: BackendMemory] = [:]
    func serveMemories(_ rows: [BackendMemory]) {
        lock.withLock { readerMemories = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }) }
    }
    private let reply: Reply
    private let responseRevision: Int?
    var original: BackendMemory { record(id: originalID) }
    var requests: [Request] { lock.withLock { captured } }

    init(reply: Reply = .valid, responseRevision: Int? = nil) {
        self.reply = reply
        self.responseRevision = responseRevision
    }

    func record(id: UUID, visibility: String = "private", owner: BackendUser? = nil,
                media: [BackendMedia] = []) -> BackendMemory {
        let author = owner ?? user
        return .init(id: id, ownerId: author.id, owner: author, kind: "reel", visibility: visibility,
            location: .init(latitude: 37.3, longitude: -122), caption: "Original", media: media,
            createdAt: date, publishedAt: nil, expiresAt: date.addingTimeInterval(86400), locationId: UUID())
    }

    func edit(id: UUID, revision: Int?, locationID: UUID = UUID(), caption: String = "Edited") -> BackendPrivatePostEdit {
        .init(id: id, expectedRevision: revision, location: .init(latitude: 37.31, longitude: -122.01),
            locationId: locationID, locationName: "A private place", caption: caption, mediaIds: [],
            capturedAt: date.ISO8601Format())
    }

    func queued(id: UUID) -> QueuedPublication {
        .init(input: .init(id: id, kind: "reel", visibility: "private",
                          location: .init(latitude: 37.3, longitude: -122), caption: "Immutable queued"),
              record: record(id: id), photos: [], attemptedPost: true)
    }

    func respond(to operation: PrivateMapURLProtocol) {
        do {
            let request = operation.request
            let body = try Self.body(of: request)
            let captured = Request(path: request.url!.path, method: request.httpMethod ?? "GET", body: body,
                idempotencyKey: request.value(forHTTPHeaderField: "Idempotency-Key"),
                authorization: request.value(forHTTPHeaderField: "Authorization"))
            lock.withLock { self.captured.append(captured) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if captured.method == "GET", captured.path.hasPrefix("/v1/memories/"),
               let memoryID = UUID(uuidString: String(captured.path.dropFirst("/v1/memories/".count))) {
                guard let row = lock.withLock({ readerMemories[memoryID] }) else {
                    operation.respond(status: 404, data: Data(#"{"error":"not_found","message":"Missing"}"#.utf8))
                    return
                }
                operation.respond(data: try encoder.encode(row))
                return
            }
            if captured.path == "/health", captured.method == "GET" {
                operation.respond(data: Data("{\"features\":{\"privatePostEditing\":true}}".utf8))
                return
            }
            if captured.path == "/v1/media", captured.method == "POST" {
                let id = UUID(uuidString: captured.idempotencyKey ?? "") ?? UUID()
                let media = BackendMedia(id: id, mimeType: "image/jpeg", byteCount: body.count,
                    path: "/v1/media/\(id.uuidString.lowercased())")
                operation.respond(data: try encoder.encode(media))
                return
            }
            guard captured.path == "/v1/private-posts", captured.method == "PUT" else {
                operation.respond(status: 404, data: Data())
                return
            }
            let input = try JSONDecoder().decode(BackendPrivatePostEditsRequest.self, from: body)
            var records = input.posts.map { edit -> BackendMemory in
                let author = reply == .foreignOwner ? BackendUser(id: UUID(), handle: "wrong_owner") : user
                return .init(id: edit.id, ownerId: author.id, owner: author, kind: "reel",
                    visibility: reply == .publicRecord ? "public" : "private", location: edit.location,
                    caption: edit.caption, media: [], createdAt: date, publishedAt: nil,
                    expiresAt: date.addingTimeInterval(86400), locationName: edit.locationName, locationId: edit.locationId,
                    editRevision: reply == .missingRevision ? nil : (responseRevision ?? (edit.expectedRevision ?? 0) + 1))
            }
            if reply == .duplicateRecord, let first = records.first { records.append(first) }
            struct Response: Encodable { let posts: [BackendMemory] }
            operation.respond(data: try encoder.encode(Response(posts: records)))
        } catch { operation.client?.urlProtocol(operation, didFailWithError: error) }
    }

    private static func body(of request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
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

private final class PrivateMapURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (PrivateMapURLProtocol) -> Void)?
    static func install(_ value: (@Sendable (PrivateMapURLProtocol) -> Void)?) { lock.withLock { handler = value } }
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
