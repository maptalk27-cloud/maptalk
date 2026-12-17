import Combine
import CoreLocation
import Foundation
import MapKit
import Testing
@testable import maptalk

@MainActor
@Suite(.serialized)
struct BackendMapCacheTests {
    @Test(.timeLimit(.minutes(1)))
    func correctingAPublicVisitReplacesOnlyThatMapEntryAndSurvivesAStaleRead() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        var visit = fixture.poiMemory(publishedAt: Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970)))
        visit.editRevision = 0
        var sibling = fixture.poiMemory()
        sibling.place = visit.place
        try await fixture.seed(mine: [visit, sibling], feed: [visit, sibling])
        let before = try #require(visit.place)
        let directoryPin = POI(id: UUID(), name: "Next door",
            coordinate: .init(latitude: 37.001, longitude: -122), category: .coffee)
        var saved = visit
        saved.place = .init(id: UUID(), sourceId: directoryPin.id, name: directoryPin.name, category: "coffee",
                            coordinate: .init(latitude: 37.001, longitude: -122))
        saved.feedback = .init(endorsement: "solid", comment: "")
        saved.editRevision = 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let response = try encoder.encode(saved)
        let path = "/v1/memories/\(visit.id.uuidString)/check-in"
        MapCacheProtocol.install { op in
            #expect(op.request.httpMethod == "PATCH")
            #expect(op.request.url?.path == path)
            op.respond(response)
        }
        var withdrawals: Set<UUID> = [], updates: Set<UUID> = []
        let a = fixture.store.publicContentChanges.sink { withdrawals.formUnion($0) }
        let b = fixture.store.updatedPublicCheckIns.sink { updates.formUnion($0) }
        defer { a.cancel(); b.cancel() }
        try await fixture.store.editCheckIn(visit, newPlace: directoryPin, visibility: "public", feeling: "solid")
        #expect(withdrawals.isEmpty && updates == [visit.id])
        fixture.replyMap([visit, sibling])
        let result = try await fixture.store.loadMap(fixture.region)
        #expect(result.pois.first { $0.id == before.id }?.checkIns.map(\.id) == [sibling.id])
        #expect(result.pois.first { $0.id == saved.place?.id }?.checkIns.map(\.id) == [visit.id])
        let reopened = fixture.makeStore()
        #expect(await reopened.restoreCachedState())
        #expect(reopened.ownedMemories[visit.id]?.place?.id == saved.place?.id)
        #expect(reopened.ownedMemories[visit.id]?.feedback?.endorsement == "solid")
    }

    @Test(.timeLimit(.minutes(1)))
    func publicMapPreviewUsesOnlySuppliedAuthorizedVisitsAndPreparedMediaWithoutNetwork() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let mediaID = UUID()
        let media = BackendMedia(id: mediaID, mimeType: "image/jpeg", byteCount: 3,
            path: "/v1/media/\(mediaID.uuidString.lowercased())")
        let visible = fixture.poiMemory(media: [media])
        let place = try #require(visible.place)
        var hidden = fixture.poiMemory(visibility: "private")
        var pending = fixture.poiMemory(moderation: "local_pending")
        var deleted = fixture.poiMemory()
        let blockedOwner = BackendUser(id: UUID(), handle: "blocked_preview")
        var blocked = fixture.poiMemory(owner: blockedOwner)
        var unsupplied = fixture.poiMemory()
        hidden.place = place
        pending.place = place
        deleted.place = place
        blocked.place = place
        unsupplied.place = place
        let otherPlace = fixture.poiMemory()
        let nonPOI = fixture.memory(latitude: 37)
        let all = [visible, hidden, pending, deleted, blocked, unsupplied, otherPlace, nonPOI]
        let state = BackendLocalState(ownerID: fixture.owner.id, server: fixture.api.baseURL.absoluteString,
            user: fixture.owner, mine: all.filter { $0.ownerId == fixture.owner.id }, feed: all,
            deleted: [deleted.id], blocked: [blockedOwner.id])
        try await BackendLocalStateDisk(directory: fixture.directory).save(state, revision: 0)
        #expect(await fixture.store.restoreCachedState())
        MapCacheProtocol.install { operation in
            #expect(operation.request.url?.path == media.path)
            operation.respond(Data([1, 2, 3]))
        }
        let prepared = try await fixture.store.ensureMedia(for: [visible.id])
        let expectedMedia = try #require(prepared.pois.first?.checkIns.first?.media.first)
        var supplied = fixture.mapPlace(all.filter { $0.id != unsupplied.id } + [visible], at: place)
        supplied.checkIns.append(.init(id: UUID(), userId: fixture.owner.id, createdAt: .now))
        MapCacheProtocol.install { _ in Issue.record("Immediate map preview must not request any metadata or media") }

        let preview = try #require(fixture.store.publicMapPlacePreview(supplied))
        #expect(preview.checkIns.map(\.id) == [visible.id])
        #expect(preview.checkIns.first?.media == [expectedMedia])
        #expect(preview.poi.name == place.name)
    }

    @Test(.timeLimit(.minutes(1)))
    func publicMapPreviewIsNewestTwelveAndNeverBecomesAnAuthoritativeHistoryPage() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let place = try #require(fixture.poiMemory().place)
        let now = Date.now
        let records = (0..<16).map { index in
            var record = fixture.poiMemory(publishedAt: now.addingTimeInterval(-Double(index + 1) * 3_600))
            record.place = place
            return record
        }
        var unsupplied = fixture.poiMemory()
        unsupplied.place = place
        try await fixture.seed(mine: records + [unsupplied], feed: records + [unsupplied])
        let supplied = fixture.mapPlace(Array(records.reversed()), at: place)
        MapCacheProtocol.install { _ in Issue.record("Preview must be synchronous and network-free") }
        let preview = try #require(fixture.store.publicMapPlacePreview(supplied))
        #expect(preview.checkIns.map(\.id) == records.prefix(12).map(\.id))
        #expect(!preview.checkIns.contains { $0.id == unsupplied.id })

        let authoritative = fixture.page([unsupplied], nextCursor: "earlier")
        MapCacheProtocol.install { operation in
            #expect(operation.request.url?.path == "/v1/places/\(place.id.uuidString)/memories")
            let query = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first { $0.name == "cursor" } == nil)
            #expect(query?.first { $0.name == "limit" }?.value == "12")
            operation.respond(authoritative)
        }
        let history = try await fixture.store.loadPlaceHistory(placeID: place.id, includeVideos: false)
        #expect(history.place?.checkIns.map(\.id) == [unsupplied.id])
        #expect(history.nextCursor == "earlier", "A partial map preview must not claim complete place history")
        #expect(fixture.store.feedRecords.value.count == 17)
    }

    @Test(.timeLimit(.minutes(1)))
    func coldHomePinCanLoadAVisitorsHistoryWithoutPublishingItsOwnersPrivateVisit() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let mine = fixture.poiMemory(visibility: "private")
        let place = try #require(mine.place)
        var other = fixture.poiMemory(owner: .init(id: UUID(), handle: "visitor"))
        other.place = place
        try await fixture.seed(mine: [mine], feed: [])
        let local = try #require(fixture.store.archive.privatePOIs.first { $0.id == place.id })
        #expect(fixture.store.publicMapPlacePreview(local) == nil)

        // Even if the server includes the owner's private visit alongside a
        // public visitor, the public card must not use it as a public memory.
        let result = fixture.page([other, mine])
        MapCacheProtocol.install { operation in
            #expect(operation.request.httpMethod == "GET")
            #expect(operation.request.url?.path == "/v1/places/\(place.id.uuidString)/memories")
            operation.respond(result)
        }
        let history = try await fixture.store.loadPlaceHistory(placeID: place.id, includeVideos: false)
        #expect(history.place?.checkIns.map(\.id) == [other.id])
        #expect(fixture.store.archive.privatePOIs.flatMap(\.checkIns).map(\.id) == [mine.id])
        #expect(fixture.store.feedRecords.value.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func publicMapPreviewRejectsRevokedRecordsAndInactiveAccount() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let visible = fixture.poiMemory()
        var survivor = fixture.poiMemory()
        survivor.place = visible.place
        try await fixture.seed(mine: [visible, survivor], feed: [visible, survivor])
        let supplied = fixture.mapPlace([visible, survivor], at: try #require(visible.place))
        #expect(fixture.store.publicMapPlacePreview(supplied)?.checkIns.count == 2)
        MapCacheProtocol.install { operation in
            #expect(operation.request.httpMethod == "DELETE")
            operation.respond(Data("{}".utf8))
        }
        try await fixture.store.deletePost(memoryID: visible.id, refreshAfterward: false)
        MapCacheProtocol.install { _ in Issue.record("Revalidating a preview must not fetch") }
        #expect(fixture.store.publicMapPlacePreview(supplied)?.checkIns.map(\.id) == [survivor.id])
        fixture.replyMap([])
        _ = try await fixture.store.loadMap(fixture.region)
        #expect(fixture.store.excludedMapMemoryIDs.contains(survivor.id))
        MapCacheProtocol.install { _ in Issue.record("A stale tapped map source must not refetch or revive excluded records") }
        #expect(fixture.store.publicMapPlacePreview(supplied) == nil)
        fixture.store.clearLocalMedia()
        #expect(!fixture.store.isActive)
        #expect(fixture.store.publicMapPlacePreview(supplied) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func selectedAuthorizedHistoricalPostKeepsItsMarkerButNeverRestoresUnselectedOrWithdrawnPosts() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let old = fixture.memory(latitude: 37, publishedAt: .now.addingTimeInterval(-30 * 86_400))
        let other = fixture.memory(latitude: 37, publishedAt: .now.addingTimeInterval(-40 * 86_400))
        try await fixture.seed(mine: [old, other], feed: [])
        let posts = fixture.page([old, other])
        MapCacheProtocol.install { $0.respond(posts) }
        try await fixture.store.refreshPosts()
        let selected = try #require(fixture.store.postFeedReels.value.first { $0.id == old.id })
        fixture.replyMap([])
        _ = try await fixture.store.loadMap(fixture.region)
        #expect(fixture.store.excludedMapMemoryIDs == [old.id, other.id])
        fixture.failMap()
        let repository = BackendPOIRepository(store: fixture.store)
        let environment = AppEnvironment(build: .init(configuration: .debug, featureFlags: []),
            location: MapCacheLocationService(), notifications: NotificationServiceImpl(),
            activePOIRepo: repository, poiRepo: repository,
            realRepo: BackendRealRepository(store: fixture.store),
            myMapArchive: fixture.store.archive, backend: fixture.store)
        let model = MapTalkViewModel(environment: environment)

        #expect(model.mapRenderReels(retaining: old.id, selectedMapReel: selected).map(\.id) == [old.id])
        #expect(model.mapRenderReels(retaining: nil, selectedMapReel: selected).isEmpty)
        #expect(model.mapRenderReels(retaining: other.id, selectedMapReel: selected).isEmpty)
        var privateSnapshot = selected
        privateSnapshot.visibility = .privateOnly
        #expect(model.mapRenderReels(retaining: old.id, selectedMapReel: privateSnapshot).isEmpty)
        let wrongOwner = RealPost(id: selected.id, userId: UUID(), center: selected.center,
            radiusMeters: selected.radiusMeters, message: selected.message, attachments: [],
            likes: [], comments: [], visibility: .publicAll, createdAt: selected.createdAt,
            expiresAt: selected.expiresAt, publishedAt: selected.publishedAt)
        #expect(model.mapRenderReels(retaining: old.id, selectedMapReel: wrongOwner).isEmpty)

        MapCacheProtocol.install { operation in
            if operation.request.httpMethod == "DELETE" { operation.respond(Data("{}".utf8)) }
            else { operation.respond(Data(), status: 503) }
        }
        try await fixture.store.deletePost(memoryID: old.id, refreshAfterward: false)
        #expect(model.withdrawnPublicMemoryIDs.contains(old.id))
        #expect(model.mapRenderReels(retaining: old.id, selectedMapReel: selected).isEmpty)
        #expect(model.mapRenderReels(retaining: nil).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func durablePostsAppendOldPagesWithoutChangingPOIStoriesAndRestoreOffline() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let poi = fixture.poiMemory()
        let first = fixture.memory(latitude: 37)
        let older = fixture.memory(latitude: 37, publishedAt: .now.addingTimeInterval(-30 * 86_400))
        try await fixture.seed(mine: [poi], feed: [poi])
        #expect(fixture.store.postFeedRecords.value.isEmpty, "An old cache must not turn archive records into Posts")
        let head = fixture.page([first], nextCursor: "older-posts")
        let tail = fixture.page([first, older])
        MapCacheProtocol.install { operation in
            #expect(operation.request.url?.path == "/v1/posts")
            let query = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first { $0.name == "limit" }?.value == "20")
            operation.respond(query?.first { $0.name == "cursor" }?.value == nil ? head : tail)
        }
        try await fixture.store.refreshPosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [first.id])
        #expect(fixture.store.hasMorePosts)
        try await fixture.store.loadMorePosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [first.id, older.id])
        #expect(fixture.store.postFeedReels.value.map(\.id) == [first.id, older.id])
        #expect(!fixture.store.hasMorePosts)
        #expect(fixture.store.feedRecords.value.map(\.id) == [poi.id])
        MapCacheProtocol.install { _ in Issue.record("Restoring or reaching the end must not request another page") }
        try await fixture.store.loadMorePosts()
        let restored = fixture.makeStore()
        defer { restored.clearLocalMedia() }
        #expect(await restored.restoreCachedState())
        #expect(restored.postFeedRecords.value.map(\.id) == [first.id, older.id])
        #expect(!restored.hasMorePosts)
        #expect(restored.archive.privatePOIs.first?.checkIns.map(\.id) == [poi.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func postScopeExcludesPrivatePendingAndPOIRecords() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let post = fixture.memory(latitude: 37)
        let hidden = fixture.memory(latitude: 37, visibility: "private")
        let pending = fixture.memory(latitude: 37, moderation: "pending")
        let poi = fixture.poiMemory()
        let page = fixture.page([post, hidden, pending, poi, post])
        MapCacheProtocol.install { $0.respond(page) }
        try await fixture.store.refreshPosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [post.id])
        #expect(fixture.store.postFeedReels.value.map(\.id) == [post.id])
        #expect(fixture.store.feedRecords.value.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func postRetryKeepsCursorAndRejectsRepeatedOrOversizedPages() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let post = fixture.memory(latitude: 37)
        let older = fixture.memory(latitude: 37, publishedAt: .now.addingTimeInterval(-86_400))
        let head = fixture.page([post], nextCursor: "next")
        MapCacheProtocol.install { $0.respond(head) }
        try await fixture.store.refreshPosts()
        do {
            try await fixture.store.loadMorePosts()
            Issue.record("A repeated cursor should fail, not loop")
        } catch {}
        #expect(fixture.store.postFeedIssue != nil)
        #expect(!fixture.store.isLoadingPosts)
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [post.id])
        let oversized = fixture.page(Array(repeating: older, count: 21))
        MapCacheProtocol.install { $0.respond(oversized) }
        do { try await fixture.store.loadMorePosts(); Issue.record("Expected the 20-record bound") } catch {}
        let tail = fixture.page([older])
        MapCacheProtocol.install { operation in
            let cursor = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            #expect(cursor == "next", "Failures must leave the retry at the same boundary")
            operation.respond(tail)
        }
        try await fixture.store.loadMorePosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [post.id, older.id])
        #expect(fixture.store.postFeedIssue == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func postHeadRefreshPreservesAlreadyLoadedPagesAndTheirCursor() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let first = fixture.memory(latitude: 37)
        let older = fixture.memory(latitude: 37, publishedAt: .now.addingTimeInterval(-86_400))
        let newest = fixture.memory(latitude: 37, publishedAt: .now.addingTimeInterval(100))
        let head = fixture.page([first], nextCursor: "page-two")
        MapCacheProtocol.install { $0.respond(head) }
        try await fixture.store.refreshPosts()
        let tail = fixture.page([older], nextCursor: "page-three")
        MapCacheProtocol.install { $0.respond(tail) }
        try await fixture.store.loadMorePosts()
        let updated = fixture.page([newest, first], nextCursor: "page-two")
        MapCacheProtocol.install { $0.respond(updated) }
        try await fixture.store.refreshPosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [newest.id, first.id, older.id])
        let empty = fixture.page([])
        MapCacheProtocol.install { operation in
            let cursor = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            #expect(cursor == "page-three")
            operation.respond(empty)
        }
        try await fixture.store.loadMorePosts()
        #expect(fixture.store.postFeedRecords.value.count == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func readerRechecksOnEachOpeningAndDoesNotRestoreForeignPostsFromDisk() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let author = BackendUser(id: UUID(), handle: "friend")
        let own = fixture.memory(latitude: 37)
        let post = fixture.memory(latitude: 37, visibility: "friends", author: author)
        try await fixture.seed(mine: [own], feed: [post, own])
        #expect(fixture.store.cachedRecords(for: [post.id]).isEmpty)
        #expect(fixture.store.cachedRecords(for: [own.id]).count == 1)
        let page = fixture.page([post])
        MapCacheProtocol.install { $0.respond(page) }
        try await fixture.store.refreshPosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [post.id])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(post)
        MapCacheProtocol.install { $0.respond(encoded) }
        #expect(try await fixture.store.authorizeSharedPost(post.id, ownerID: author.id))
        MapCacheProtocol.install { $0.respond(Data(), status: 404) }
        #expect(try await !fixture.store.authorizeSharedPost(post.id, ownerID: author.id))
        #expect(fixture.store.cachedRecords(for: [post.id]).isEmpty)
        #expect(fixture.store.postFeedRecords.value.isEmpty)
        #expect(try await fixture.store.authorizeSharedPost(own.id, ownerID: fixture.owner.id))
        MapCacheProtocol.install { $0.respond(encoded) }
        #expect(try await fixture.store.authorizeSharedPost(post.id, ownerID: author.id))
        #expect(fixture.store.cachedRecords(for: [post.id]).count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func publishedBubbleUsesConfirmedOwnerOrThisViewersOpeningNotTheFeedHint() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        var own = fixture.memory(latitude: 37)
        let mine = MapPostInlineBubble(offset: 0, memberIds: [UUID()])
        own.inlineBubbles = [mine]
        try await fixture.seed(mine: [own], feed: [])
        var myCard = try #require(fixture.store.cachedSnapshot(for: [own.id]).reels.first)
        myCard.inlineBubbles = nil  // an older list/compact projection
        #expect(PublishedPostBubbleAccess.parent(for: myCard, backend: fixture.store, grant: nil, snapshot: nil)?.inlineBubbles == [mine])
        #expect(PublishedPostBubbleAccess.parent(for: myCard, backend: nil, grant: nil, snapshot: nil) == nil)
        #expect(PublishedPostBubbleAccess.parent(for: myCard, backend: fixture.store, grant: nil,
                                                 snapshot: .init(id: UUID(), owner: own.ownerId)) == nil)

        let friend = BackendUser(id: UUID(), handle: "friend")
        var authorized = fixture.memory(latitude: 37, visibility: "friends", author: friend)
        let visible = MapPostInlineBubble(offset: 1, memberIds: [UUID()])
        authorized.inlineBubbles = [visible]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(authorized)
        MapCacheProtocol.install { $0.respond(data) }
        let row = try #require(try await fixture.store.readSharedPostForOpening(authorized.id, ownerID: friend.id))
        let grant = PublishedPostReadGrant(backend: fixture.store, row: row)
        var friendCard = try #require(fixture.store.cachedSnapshot(for: [row.id], publicOnly: true).reels.first)
        friendCard.inlineBubbles = nil
        #expect(PublishedPostBubbleAccess.parent(for: friendCard, backend: fixture.store, grant: grant, snapshot: nil)?.inlineBubbles == [visible])
        friendCard.inlineBubbles = [mine] // stale author or feed summary is never an access grant
        #expect(PublishedPostBubbleAccess.parent(for: friendCard, backend: fixture.store, grant: nil, snapshot: nil) == nil)
        #expect(PublishedPostBubbleAccess.parent(for: friendCard, backend: fixture.makeStore(), grant: grant, snapshot: nil) == nil)
        var hidden = row
        hidden.inlineBubbles = nil
        #expect(PublishedPostBubbleAccess.parent(for: friendCard, backend: fixture.store,
                                                 grant: .init(backend: fixture.store, row: hidden), snapshot: nil) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func unavailablePostIsWithdrawnWithoutErasingPrivateArchive() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let post = fixture.memory(latitude: 37)
        try await fixture.seed(mine: [post], feed: [])
        let page = fixture.page([post])
        MapCacheProtocol.install { $0.respond(page) }
        try await fixture.store.refreshPosts()
        var invalidated = Set<UUID>()
        let observation = fixture.store.publicContentChanges.sink { invalidated.formUnion($0) }
        defer { observation.cancel() }
        MapCacheProtocol.install { operation in
            #expect(operation.request.url?.path == "/v1/memories/\(post.id.uuidString)")
            operation.respond(Data(), status: 404)
        }
        try await fixture.store.verifyPost(memoryID: post.id)
        #expect(fixture.store.postFeedRecords.value.isEmpty)
        #expect(fixture.store.postFeedReels.value.isEmpty)
        #expect(invalidated == [post.id])
        #expect(fixture.store.archive.privateReels.map(\.id) == [post.id])
        #expect(fixture.store.ownedMemories[post.id] != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func latePostVerificationCannotUndoLocalDeletion() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let post = fixture.memory(latitude: 37)
        try await fixture.seed(mine: [post], feed: [])
        let page = fixture.page([post])
        MapCacheProtocol.install { $0.respond(page) }
        try await fixture.store.refreshPosts()
        let (requests, continuation) = AsyncStream<MapCacheProtocol>.makeStream()
        defer { continuation.finish() }
        MapCacheProtocol.install { operation in
            if operation.request.httpMethod == "DELETE" { operation.respond(Data("{}".utf8)) }
            else { continuation.yield(operation) }
        }
        let verification = Task { try await fixture.store.verifyPost(memoryID: post.id) }
        defer { verification.cancel() }
        var iterator = requests.makeAsyncIterator()
        let held = try #require(await iterator.next())
        try await fixture.store.deletePost(memoryID: post.id, refreshAfterward: false)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        held.respond(try encoder.encode(post))
        do { try await verification.value } catch is CancellationError {}
        #expect(fixture.store.postFeedRecords.value.isEmpty)
        #expect(fixture.store.postFeedReels.value.isEmpty)
        #expect(fixture.store.archive.privateReels.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func placeHistoryReadsOnePageThenExplicitlyAppendsWithoutChangingActiveFeedOrApplyingItsExpiry() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let active = fixture.poiMemory()
        var historical = fixture.poiMemory(publishedAt: .now.addingTimeInterval(-30 * 86_400))
        historical.place = active.place
        try await fixture.seed(mine: [active], feed: [active])
        let firstPage = fixture.page([active], nextCursor: "older-visits")
        let secondPage = fixture.page([historical])
        let expectedPath = "/v1/places/\(active.place!.id.uuidString)/memories"
        MapCacheProtocol.install { operation in
            #expect(operation.request.url?.path == expectedPath)
            let query = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first { $0.name == "limit" }?.value == "12")
            let cursor = query?.first { $0.name == "cursor" }?.value
            operation.respond(cursor == nil ? firstPage : secondPage)
        }
        var snapshots: [BackendStore.PlaceHistoryPage] = []
        let first = try await fixture.store.loadPlaceHistory(placeID: active.place!.id) { snapshots.append($0) }
        #expect(first.place?.checkIns.map(\.id) == [active.id])
        #expect(first.nextCursor == "older-visits")
        #expect(snapshots.count == 1)
        let result = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: first)
        #expect(Set(result.place?.checkIns.map(\.id) ?? []) == [active.id, historical.id])
        #expect(result.nextCursor == nil)
        #expect(first.place?.checkIns.map(\.id) == [active.id], "Appending must not mutate the verified prior page")
        MapCacheProtocol.install { _ in Issue.record("Exhausted history must not fetch again") }
        let exhausted = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: result)
        #expect(exhausted.place?.checkIns.count == 2)
        #expect(fixture.store.feedRecords.value.map(\.id) == [active.id])
        #expect(fixture.store.feedPOIs.value.first?.checkIns.map(\.id) == [active.id])
        #expect(fixture.store.excludedMapMemoryIDs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func earlierVisitFailureRetainsPriorPageAndRetryUsesTheSameCursor() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let active = fixture.poiMemory()
        var older = fixture.poiMemory(publishedAt: .now.addingTimeInterval(-30 * 86_400))
        older.place = active.place
        let initial = fixture.page([active], nextCursor: "older-visits")
        MapCacheProtocol.install { $0.respond(initial) }
        let first = try await fixture.store.loadPlaceHistory(placeID: active.place!.id)
        MapCacheProtocol.install { operation in
            let cursor = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            #expect(cursor == "older-visits")
            operation.respond(Data(), status: 503)
        }
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: first) { _ in
                Issue.record("Failed metadata cannot replace a verified page")
            }
            Issue.record("Expected a failed next page")
        } catch {
            #expect(BackendStore.canRetainVerifiedPlaceHistory(after: error, hasVerifiedMetadata: true,
                requestRevision: first.revision, currentRevision: fixture.store.publicContentRevision, isActive: true))
        }
        #expect(first.place?.checkIns.map(\.id) == [active.id])
        let retry = fixture.page([active, older]) // Deduplicate a record that straddles pages.
        MapCacheProtocol.install { operation in
            let cursor = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            #expect(cursor == "older-visits")
            operation.respond(retry)
        }
        let loaded = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: first)
        #expect(Set(loaded.place?.checkIns.map(\.id) ?? []) == [active.id, older.id])
        #expect(loaded.place?.checkIns.count == 2)
        #expect(loaded.nextCursor == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func placeHistoryRejectsUnboundedPagesAndRepeatedCursorsBeforeProjection() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let active = fixture.poiMemory()
        let initial = fixture.page([active], nextCursor: "older-visits")
        MapCacheProtocol.install { $0.respond(initial) }
        let first = try await fixture.store.loadPlaceHistory(placeID: active.place!.id)
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: first) { _ in
                Issue.record("Repeated cursors must not replace verified history")
            }
            Issue.record("Repeated cursor should fail without fetching infinitely")
        } catch {}
        let oversized = fixture.page(Array(repeating: active, count: 13))
        MapCacheProtocol.install { $0.respond(oversized) }
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id) { _ in
                Issue.record("Oversized metadata response must fail before preparing media")
            }
            Issue.record("Expected the 12-record bound to be enforced")
        } catch {}
        #expect(first.place?.checkIns.map(\.id) == [active.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func placeHistoryDownloadsOnlyTheRequestedPageAndKeepsItsVerifiedMetadataOnMediaFailure() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let firstMediaID = UUID()
        let secondMediaID = UUID()
        let firstMedia = BackendMedia(id: firstMediaID, mimeType: "video/mp4", byteCount: 20_000_000,
            path: "/v1/media/\(firstMediaID.uuidString.lowercased())")
        let secondMedia = BackendMedia(id: secondMediaID, mimeType: "video/mp4", byteCount: 20_000_000,
            path: "/v1/media/\(secondMediaID.uuidString.lowercased())")
        let active = fixture.poiMemory(media: [firstMedia])
        var older = fixture.poiMemory(publishedAt: .now.addingTimeInterval(-30 * 86_400), media: [secondMedia])
        older.place = active.place
        let firstData = fixture.page([active], nextCursor: "older-visits")
        MapCacheProtocol.install { operation in
            if operation.request.url?.path == firstMedia.path { operation.respond(Data(), status: 503) }
            else {
                let query = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?.queryItems
                #expect(query?.contains { $0.name == "cursor" } == false, "Initial load must not follow older cursors")
                operation.respond(firstData)
            }
        }
        var first: BackendStore.PlaceHistoryPage?
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id) { first = $0 }
            Issue.record("Expected simulated video download failure")
        } catch {}
        let verified = try #require(first)
        #expect(verified.place?.checkIns.map(\.id) == [active.id])
        #expect(verified.nextCursor == "older-visits")
        let secondData = fixture.page([older])
        MapCacheProtocol.install { operation in
            let path = operation.request.url?.path
            #expect(path != firstMedia.path, "Appending may prepare only the new page's media")
            if path == secondMedia.path || path == firstMedia.path { operation.respond(Data(), status: 503) }
            else { operation.respond(secondData) }
        }
        var appended: BackendStore.PlaceHistoryPage?
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: verified) { appended = $0 }
            Issue.record("Expected simulated video download failure")
        } catch {}
        #expect(Set(appended?.place?.checkIns.map(\.id) ?? []) == [active.id, older.id])
        #expect(appended?.nextCursor == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func placeHistoryCannotAppendAcrossStoreScopesOrWithdrawalRevisions() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let active = fixture.poiMemory()
        try await fixture.seed(mine: [active], feed: [active])
        let initial = fixture.page([active], nextCursor: "older-visits")
        MapCacheProtocol.install { $0.respond(initial) }
        let first = try await fixture.store.loadPlaceHistory(placeID: active.place!.id)
        let otherStore = fixture.makeStore()
        defer { otherStore.clearLocalMedia() }
        MapCacheProtocol.install { _ in Issue.record("A page from another login/store must not fetch") }
        do {
            _ = try await otherStore.loadPlaceHistory(placeID: active.place!.id, after: first)
            Issue.record("Expected scope invalidation")
        } catch { #expect(error is CancellationError) }
        MapCacheProtocol.install { $0.respond(Data()) }
        try await fixture.store.deletePost(memoryID: active.id, refreshAfterward: false)
        MapCacheProtocol.install { _ in Issue.record("An invalidated history page must not fetch") }
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id, after: first)
            Issue.record("Expected withdrawal revision invalidation")
        } catch { #expect(error is CancellationError) }
    }

    @Test(.timeLimit(.minutes(1)))
    func unavailableOrMalformedPlaceHistoryNeverClaimsAnEmptyCompleteResult() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let active = fixture.poiMemory()
        try await fixture.seed(mine: [active], feed: [active])
        MapCacheProtocol.install { $0.respond(Data("{\"error\":{\"code\":\"not_found\",\"message\":\"Not found\"}}".utf8), status: 404) }
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id)
            Issue.record("An older backend must not be represented as complete empty place history")
        } catch let error as BackendClientError {
            guard case let .http(status, _, _) = error else { Issue.record("Expected original HTTP error"); return }
            #expect(status == 404)
        }
        fixture.replyMap([fixture.poiMemory()])
        do {
            _ = try await fixture.store.loadPlaceHistory(placeID: active.place!.id)
            Issue.record("Wrong-place records must be rejected")
        } catch {}
        #expect(fixture.store.feedRecords.value.map(\.id) == [active.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func cachedFeedAndSelectedSnapshotsCannotRestoreExcludedMapContent() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let reel = fixture.memory(latitude: 37)
        let poi = fixture.poiMemory()
        let history = fixture.poiMemory(publishedAt: .now.addingTimeInterval(-90 * 3_600))
        let records = [reel, poi, history]
        try await fixture.seed(mine: records, feed: records)
        fixture.failMap()
        let repository = BackendPOIRepository(store: fixture.store)
        let environment = AppEnvironment(build: .init(configuration: .debug, featureFlags: []),
            location: MapCacheLocationService(), notifications: NotificationServiceImpl(),
            activePOIRepo: repository, poiRepo: repository,
            realRepo: BackendRealRepository(store: fixture.store),
            myMapArchive: fixture.store.archive, backend: fixture.store)
        let model = MapTalkViewModel(environment: environment)
        for _ in 0..<8 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        let selectedReel = try #require(fixture.store.feedReels.value.first)
        let selectedPOI = try #require(fixture.store.feedPOIs.value.first { $0.id == poi.place?.id })
        #expect(model.mapRenderReels(retaining: nil).contains { $0.id == reel.id })
        #expect(model.mapRenderPOIs(retaining: nil).contains { $0.id == poi.place?.id })

        fixture.replyMap([])
        _ = try await fixture.store.loadMap(fixture.region)
        #expect(fixture.store.excludedMapMemoryIDs == Set(records.map(\.id)))
        fixture.failMap()
        #expect(try await fixture.store.loadMap(fixture.region).reels.isEmpty)
        model.refreshFreshness(asOf: .now)
        #expect(model.mapRenderReels(retaining: reel.id, selectedMapReel: selectedReel).isEmpty)
        #expect(model.mapRenderPOIs(retaining: selectedPOI.id, selectedMapPOI: selectedPOI).isEmpty)
        #expect(model.friendFootprints.isEmpty)
        #expect(fixture.store.feedReels.value.map(\.id) == [reel.id],
                "Map absence must not destructively rewrite the independent feed cache")
        #expect(Set(fixture.store.feedRecords.value.map(\.id)) == Set(records.map(\.id)))
        #expect(Set(model.friendStoryRecords?.map(\.id) ?? []) == [reel.id, poi.id],
                "Person stories exclude expired records but must not disappear when the viewport changes")
        #expect(fixture.store.archive.privateReels.map(\.id) == [reel.id])
        #expect(fixture.store.archive.privatePOIs.count == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func storyMetadataNeverAdoptsPrivateQueuedDeletedOrBlockedCachedRecords() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let visible = fixture.memory(latitude: 37)
        let privatePost = fixture.memory(latitude: 37, visibility: "private")
        let pending = fixture.memory(latitude: 37, moderation: "local_pending")
        let deleted = fixture.memory(latitude: 37)
        let queued = fixture.memory(latitude: 37)
        let blockedID = UUID()
        let blocked = BackendMemory(id: UUID(), ownerId: blockedID, owner: .init(id: blockedID, handle: "blocked"),
            kind: "reel", visibility: "public", location: .init(latitude: 37, longitude: -122), caption: "", place: nil,
            media: [], createdAt: .now, publishedAt: .now, expiresAt: .now.addingTimeInterval(86_400))
        let input = BackendMemoryInput(id: queued.id, kind: "reel", visibility: "public", location: queued.location)
        let state = BackendLocalState(ownerID: fixture.owner.id, server: fixture.api.baseURL.absoluteString,
            user: fixture.owner, mine: [visible, privatePost, pending, deleted, queued],
            feed: [visible, privatePost, pending, deleted, queued, blocked],
            queued: [.init(input: input, record: queued, photos: [])], deleted: [deleted.id], blocked: [blockedID])
        try await BackendLocalStateDisk(directory: fixture.directory).save(state, revision: 0)
        #expect(await fixture.store.restoreCachedState())
        #expect(fixture.store.feedRecords.value.map(\.id) == [visible.id])
        fixture.replyMap([fixture.memory(latitude: 37)])
        _ = try await fixture.store.loadMap(fixture.region)
        #expect(fixture.store.feedRecords.value.map(\.id) == [visible.id], "A viewport is never a Feed source")
    }

    @Test(.timeLimit(.minutes(1)))
    func emptyAuthoritativeViewportDoesNotResurrectOfflineOrEraseArchive() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let inside = fixture.memory(latitude: 37)
        let outside = fixture.memory(latitude: 40)
        try await fixture.seed(mine: [inside, outside], feed: [inside, outside])
        fixture.replyMap([])
        #expect(try await fixture.store.loadMap(fixture.region).reels.isEmpty)
        #expect(Set(fixture.store.archive.privateReels.map(\.id)) == [inside.id, outside.id])
        #expect(Set(fixture.store.ownPublicReels.map(\.id)) == [inside.id, outside.id])
        fixture.failMap()
        #expect(try await fixture.store.loadMap(fixture.wideRegion).reels.map(\.id) == [outside.id])

        let restored = fixture.makeStore()
        defer { restored.clearLocalMedia() }
        #expect(await restored.restoreCachedState())
        #expect(restored.excludedMapMemoryIDs == [inside.id])
        #expect(try await restored.loadMap(fixture.wideRegion).reels.map(\.id) == [outside.id])
        #expect(Set(restored.archive.privateReels.map(\.id)) == [inside.id, outside.id])
        #expect(Set(restored.ownPublicReels.map(\.id)) == [inside.id, outside.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func partialPageFailureCannotEvictKnownMapRecords() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let original = fixture.memory(latitude: 37)
        try await fixture.seed(mine: [original], feed: [original])
        let firstPage = fixture.page([], nextCursor: "page-two")
        MapCacheProtocol.install { operation in
            let cursor = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            if cursor == nil { operation.respond(firstPage) }
            else { operation.respond(Data(), status: 503) }
        }
        #expect(try await fixture.store.loadMap(fixture.region).reels.map(\.id) == [original.id])
        fixture.failMap()
        #expect(try await fixture.store.loadMap(fixture.region).reels.map(\.id) == [original.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func replacementWaitsForAllPagesAndOnlyExcludesAbsentRecords() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let first = fixture.memory(latitude: 37)
        let second = fixture.memory(latitude: 37)
        let removed = fixture.memory(latitude: 37)
        try await fixture.seed(mine: [first, second, removed], feed: [first, second, removed])
        let firstPage = fixture.page([first], nextCursor: "page-two")
        let secondPage = fixture.page([second])
        MapCacheProtocol.install { operation in
            let cursor = URLComponents(url: operation.request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            operation.respond(cursor == nil ? firstPage : secondPage)
        }
        #expect(Set(try await fixture.store.loadMap(fixture.region).reels.map(\.id)) == [first.id, second.id])
        fixture.failMap()
        #expect(Set(try await fixture.store.loadMap(fixture.region).reels.map(\.id)) == [first.id, second.id])
        #expect(fixture.store.archive.privateReels.count == 3)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func freshPublicReadCanMakeAnExcludedRecordEligibleAgain(isProfile: Bool) async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let record = fixture.memory(latitude: 37)
        try await fixture.seed(mine: [record], feed: [record])
        fixture.replyMap([])
        _ = try await fixture.store.loadMap(fixture.region)
        fixture.replyRefresh([record])
        if isProfile { _ = try await fixture.store.loadProfile(userID: fixture.owner.id) }
        else { try await fixture.store.refresh() }
        fixture.failMap()
        #expect(try await fixture.store.loadMap(fixture.region).reels.map(\.id) == [record.id])
        let restored = fixture.makeStore()
        defer { restored.clearLocalMedia() }
        #expect(await restored.restoreCachedState())
        #expect(try await restored.loadMap(fixture.region).reels.map(\.id) == [record.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func staleInflightFeedCannotUndoANewerMapAbsence() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let record = fixture.memory(latitude: 37)
        try await fixture.seed(mine: [record], feed: [record])
        let (requests, continuation) = AsyncStream<MapCacheProtocol>.makeStream()
        defer { continuation.finish() }
        let identity = fixture.identityData
        let page = fixture.page([record])
        let empty = fixture.page([])
        MapCacheProtocol.install { operation in
            switch operation.request.url?.path {
            case "/v1/feed": continuation.yield(operation)
            case "/v1/map/memories": operation.respond(empty)
            case "/v1/me": operation.respond(identity)
            default: operation.respond(page)
            }
        }
        let refresh = Task { try await fixture.store.refresh() }
        defer { refresh.cancel() }
        var iterator = requests.makeAsyncIterator()
        let heldFeed = try #require(await iterator.next())
        _ = try await fixture.store.loadMap(fixture.region)
        heldFeed.respond(page)
        try await refresh.value
        fixture.failMap()
        #expect(try await fixture.store.loadMap(fixture.region).reels.isEmpty)
        #expect(fixture.store.archive.privateReels.map(\.id) == [record.id])
    }

    @Test(.timeLimit(.minutes(1)))
    func legacySeventyTwoHourCacheExpiresAtOneDayWithoutDeletingHistory() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let now = Date.now
        let recent = fixture.memory(latitude: 37, publishedAt: now.addingTimeInterval(-12 * 3_600), lifetime: 72 * 3_600)
        let boundary = fixture.memory(latitude: 37, publishedAt: now.addingTimeInterval(-24 * 3_600), lifetime: 72 * 3_600)
        let expired = fixture.memory(latitude: 37, publishedAt: now.addingTimeInterval(-48 * 3_600), lifetime: 72 * 3_600)
        try await fixture.seed(mine: [recent, boundary, expired], feed: [recent, boundary, expired])
        let projected = try #require(fixture.store.archive.privateReels.first { $0.id == recent.id })
        let boundaryProjection = try #require(fixture.store.archive.privateReels.first { $0.id == boundary.id })
        #expect(StoryReadKeys.freshWindow == 24 * 3_600)
        #expect(projected.expiresAt == recent.publishedAt!.addingTimeInterval(StoryReadKeys.freshWindow))
        #expect(boundary.expiresAt > now && expired.expiresAt > now,
                "The old cached 72-hour server deadline must not keep yesterday's stories alive")
        #expect(!StoryReadKeys.isActive(boundaryProjection, asOf: now))
        fixture.failMap()
        #expect(try await fixture.store.loadMap(fixture.region).reels.map(\.id) == [recent.id])
        #expect(fixture.store.archive.privateReels.count == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    func serverSeventyTwoHourExpiryCannotExtendRecentStoriesButDurablePostsRemain() async throws {
        let fixture = try MapCacheFixture()
        defer { fixture.finish() }
        let now = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        let recent = fixture.poiMemory(publishedAt: now.addingTimeInterval(-24 * 3_600 + 1), lifetime: 72 * 3_600)
        let boundary = fixture.poiMemory(publishedAt: now.addingTimeInterval(-24 * 3_600), lifetime: 72 * 3_600)
        let yesterday = fixture.poiMemory(publishedAt: now.addingTimeInterval(-48 * 3_600), lifetime: 72 * 3_600)
        let oldPost = fixture.memory(latitude: 37, publishedAt: now.addingTimeInterval(-48 * 3_600), lifetime: 72 * 3_600)
        let records = [recent, boundary, yesterday, oldPost]
        fixture.replyRefresh(records)
        try await fixture.store.refresh()

        let stories = FriendStoryFeed.groups(reals: fixture.store.feedReels.value,
            ratedPOIs: fixture.store.feedPOIs.value, backendRecords: fixture.store.feedRecords.value,
            userProvider: { _ in nil }, now: now)
        #expect(stories.flatMap(\.pages).map(\.memoryID) == [recent.id])
        #expect(stories.first?.pages.first?.expiresAt == recent.activityDate.addingTimeInterval(24 * 3_600))
        #expect(boundary.expiresAt > now && yesterday.expiresAt > now)
        #expect(!StoryReadKeys.isFresh(boundary.activityDate, asOf: now))
        #expect(Set(fixture.store.archive.privatePOIs.flatMap(\.checkIns).map(\.id)) == [recent.id, boundary.id, yesterday.id])

        let posts = fixture.page([oldPost])
        MapCacheProtocol.install { operation in
            #expect(operation.request.url?.path == "/v1/posts")
            operation.respond(posts)
        }
        try await fixture.store.refreshPosts()
        #expect(fixture.store.postFeedRecords.value.map(\.id) == [oldPost.id])
        #expect(fixture.store.postFeedReels.value.map(\.id) == [oldPost.id])
        #expect(FriendStoryFeed.postGroups(reals: fixture.store.postFeedReels.value,
            backendRecords: fixture.store.postFeedRecords.value, userProvider: { _ in nil }, now: now)
            .flatMap(\.pages).map(\.memoryID) == [oldPost.id])
    }
}

@MainActor
private final class MapCacheFixture {
    let owner = BackendUser(id: UUID(), handle: "map_cache")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("map-cache-\(UUID())")
    let region = MKCoordinateRegion(center: .init(latitude: 37, longitude: -122), span: .init(latitudeDelta: 1, longitudeDelta: 1))
    let wideRegion = MKCoordinateRegion(center: .init(latitude: 38, longitude: -122), span: .init(latitudeDelta: 10, longitudeDelta: 10))
    let session: URLSession
    let api: BackendAPI
    lazy var store = makeStore()

    init() throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MapCacheProtocol.self]
        session = URLSession(configuration: configuration)
        api = BackendAPI(baseURL: URL(string: "https://map-cache-test.invalid")!, session: session)
        api.token = "isolated-map-cache-token"
    }

    func makeStore() -> BackendStore {
        BackendStore(user: .init(id: owner.id, handle: owner.handle, avatarURL: nil), api: api,
                     storageDirectory: directory, automaticallySync: false, observesConnectivity: false)
    }

    func seed(mine: [BackendMemory], feed: [BackendMemory]) async throws {
        let state = BackendLocalState(ownerID: owner.id, server: api.baseURL.absoluteString, user: owner,
                                      mine: mine, profile: mine, feed: feed)
        try await BackendLocalStateDisk(directory: directory).save(state, revision: 0)
        #expect(await store.restoreCachedState())
    }

    func memory(latitude: Double, publishedAt: Date = .now, visibility: String = "public",
                moderation: String = "approved", lifetime: TimeInterval = 86_400, author: BackendUser? = nil) -> BackendMemory {
        let author = author ?? owner
        return BackendMemory(id: UUID(), ownerId: author.id, owner: author, kind: "reel", visibility: visibility,
                      location: .init(latitude: latitude, longitude: -122), caption: "Cached post", place: nil,
                      media: [], createdAt: publishedAt.addingTimeInterval(-86_400), publishedAt: publishedAt,
                      expiresAt: publishedAt.addingTimeInterval(lifetime), moderationStatus: moderation)
    }

    func poiMemory(publishedAt: Date = .now, media: [BackendMedia] = [], lifetime: TimeInterval = 86_400,
                   visibility: String = "public", moderation: String = "approved", owner: BackendUser? = nil) -> BackendMemory {
        let coordinate = BackendCoordinate(latitude: 37, longitude: -122)
        let author = owner ?? self.owner
        return BackendMemory(id: UUID(), ownerId: author.id, owner: author, kind: "poi", visibility: visibility,
            location: coordinate, caption: "", place: .init(id: UUID(), sourceId: nil, name: "Cached café",
                category: "coffee", coordinate: coordinate), media: media, createdAt: publishedAt,
            publishedAt: publishedAt, expiresAt: publishedAt.addingTimeInterval(lifetime), moderationStatus: moderation)
    }

    func mapPlace(_ records: [BackendMemory], at place: BackendPlace) -> RatedPOI {
        RatedPOI(poi: .init(id: place.id, name: "Supplied map label",
            coordinate: .init(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude), category: .coffee),
            highlight: nil, secondary: nil, media: [], checkIns: records.map {
                .init(id: $0.id, userId: $0.ownerId, createdAt: $0.createdAt, publishedAt: $0.publishedAt)
            }, comments: [], endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
            tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
    }

    func page(_ items: [BackendMemory], nextCursor: String? = nil) -> Data {
        struct Page: Encodable { let items: [BackendMemory]; let nextCursor: String? }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try! encoder.encode(Page(items: items, nextCursor: nextCursor))
    }

    var identityData: Data { Data("{\"user\":{\"id\":\"\(owner.id)\",\"handle\":\"map_cache\"}}".utf8) }

    func replyMap(_ records: [BackendMemory]) {
        let data = page(records)
        MapCacheProtocol.install { $0.respond(data) }
    }

    func failMap() { MapCacheProtocol.install { $0.respond(Data(), status: 503) } }

    func replyRefresh(_ records: [BackendMemory]) {
        let identity = identityData
        let data = page(records)
        let profilePath = "/v1/users/\(owner.id.uuidString)"
        MapCacheProtocol.install { operation in
            let path = operation.request.url?.path
            operation.respond(path == "/v1/me" || path == profilePath ? identity : data)
        }
    }

    func finish() {
        store.clearLocalMedia()
        session.invalidateAndCancel()
        MapCacheProtocol.install(nil)
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class MapCacheLocationService: LocationService {
    let authorization = CurrentValueSubject<CLAuthorizationStatus, Never>(.notDetermined)
    let location = CurrentValueSubject<CLLocation?, Never>(nil)
    func requestWhenInUse() {}
}

private final class MapCacheProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (MapCacheProtocol) -> Void)?
    static func install(_ value: (@Sendable (MapCacheProtocol) -> Void)?) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.handler }?(self) }
    override func stopLoading() {}
    func respond(_ data: Data, status: Int = 200) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
