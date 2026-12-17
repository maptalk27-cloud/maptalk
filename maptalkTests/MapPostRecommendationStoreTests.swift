import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
struct MapPostRecommendationStoreTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let accountID = UUID(uuidString: "00000000-0000-0000-0000-000000000009")!

    @Test
    func batchIsBoundedDeterministicAndStartsWithAnOffscreenDiverseExample() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = (100..<118).map { index in
            page(index, author: index < 110 ? 1 : 2, far: index == 105)
        }
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        let original = fixture.store.batchPageIDs
        #expect(original.count == 10)
        #expect(original.first == page(105).id)
        let authors = Dictionary(uniqueKeysWithValues: pages.map { ($0.id, $0.authorID) })
        #expect(authors[original[0]] != authors[original[1]])
        #expect(authors[original[1]] != authors[original[2]])

        let independent = MapPostRecommendationStore(defaults: fixture.defaults)
        independent.configure(accountID: accountID, pages: Array(pages.reversed()), now: now)
        #expect(independent.batchPageIDs == original)
    }

    @Test
    func onlyOtherAuthorsPublicGeolocatedPostsAreEligible() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let eligible = page(101)
        fixture.store.configure(accountID: accountID, pages: [
            eligible, page(102, author: 9), page(103, visibility: .privateOnly),
            page(104, visibility: .friendsOnly), page(105, visibility: .anonymous),
            page(106, coordinate: .init(latitude: 200, longitude: 0)), eligible
        ], now: now)
        #expect(fixture.store.batchPageIDs == [eligible.id])
        #expect(fixture.store.recommendedPageID == eligible.id)
        #expect(fixture.store.recentPostIDs.isEmpty)
        #expect(!fixture.store.hasSeen(postID: eligible.memoryID))
    }

    @Test
    func liveRecommendationsRequireExactAudienceGrantAndIgnoreDemoLocation() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let friend = page(101, author: 1, visibility: .friendsOnly)
        let stranger = page(100, author: 2, visibility: .friendsOnly)
        let older = page(104, author: 3, far: true)
        let pages = [older, stranger, friend]
        fixture.store.configure(accountID: accountID, pages: pages, now: now,
            authorizedFriendIDs: [friend.memoryID], usesDemoGeography: false)
        #expect(fixture.store.batchPageIDs == [friend.id, older.id])
        fixture.store.configure(accountID: accountID, pages: pages, now: now, usesDemoGeography: false)
        #expect(fixture.store.batchPageIDs == [older.id])
        #expect(fixture.store.pageID(for: friend.memoryID) == nil)
    }

    @Test
    func viewingAndRefreshingNeverReorderOrAdvanceAnActiveBatch() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = (100..<106).map { page($0, author: $0 % 2 + 1) }
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        let original = fixture.store.batchPageIDs
        let target = try #require(fixture.store.recommendedPageID)
        #expect(fixture.store.beginBrowsing(pageID: target) == original)
        #expect(fixture.store.isBrowsing)
        #expect(!fixture.store.hasSeen(postID: pages[0].memoryID))
        fixture.store.markViewed(pageID: target, now: now)
        #expect(fixture.store.recommendedPageID == nil)
        fixture.store.configure(accountID: accountID,
            pages: Array(pages.reversed()) + [page(1, far: true)], now: now)
        fixture.store.revealNext(now: now)
        #expect(fixture.store.batchPageIDs == original)
        #expect(fixture.store.recommendedPageID == nil)
        fixture.store.endBrowsing(now: now)
        #expect(fixture.store.recommendedPageID == nil)
        #expect(fixture.store.batchPageIDs == original)
        fixture.store.revealNext(now: now)
        #expect(fixture.store.recommendedPageID == original[1])
    }

    @Test
    func viewingAnotherPageLeavesCurrentTargetAlone() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        fixture.store.configure(accountID: accountID, pages: [page(100), page(101)], now: now)
        let target = try #require(fixture.store.recommendedPageID)
        let other = try #require(fixture.store.batchPageIDs.last)
        fixture.store.markViewed(pageID: other, now: now)
        #expect(fixture.store.recommendedPageID == target)
        #expect(fixture.store.batchPageIDs.count == 2)
    }

    @Test
    func exhaustionRefillsOnlyOnExplicitRevealAndNeverFallsBackToSeenPosts() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        fixture.store.configure(accountID: accountID,
            pages: (100..<113).map { page($0, author: $0 % 3 + 1) }, now: now)
        let first = fixture.store.batchPageIDs
        #expect(fixture.store.beginBrowsing(pageID: first[0]) == first)
        first.forEach { fixture.store.markViewed(pageID: $0, now: now) }
        fixture.store.endBrowsing(now: now)
        #expect(fixture.store.batchPageIDs == first)
        #expect(fixture.store.recommendedPageID == nil)
        fixture.store.revealNext(now: now)
        let next = fixture.store.batchPageIDs
        #expect(next.count == 3)
        #expect(Set(first).isDisjoint(with: next))
        next.forEach { fixture.store.markViewed(pageID: $0, now: now) }
        fixture.store.revealNext(now: now)
        #expect(fixture.store.batchPageIDs.isEmpty)
        #expect(fixture.store.recommendedPageID == nil)
    }

    @Test
    func recentPinOutsideNewBatchOpensAloneWithoutMutatingBatchOrTarget() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        fixture.store.configure(accountID: accountID,
            pages: (100..<112).map { page($0) }, now: now)
        let first = fixture.store.batchPageIDs
        first.forEach { fixture.store.markViewed(pageID: $0, now: now) }
        fixture.store.revealNext(now: now)
        let secondBatch = fixture.store.batchPageIDs
        let target = fixture.store.recommendedPageID
        let recentID = try #require(fixture.store.recentPostIDs.first)
        let recentPageID = try #require(fixture.store.pageID(for: recentID))
        #expect(!secondBatch.contains(recentPageID))
        #expect(fixture.store.beginBrowsing(pageID: recentPageID) == [recentPageID])
        fixture.store.markViewed(pageID: recentPageID, now: now.addingTimeInterval(30))
        #expect(fixture.store.batchPageIDs == secondBatch)
        #expect(fixture.store.recommendedPageID == target)
    }

    @Test
    func recentPinsAreLastFiveUniqueViewsAndRevisitRefreshesRetention() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = (100..<107).map { page($0) }
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        for (offset, page) in pages.enumerated() {
            fixture.store.markViewed(pageID: page.id, now: now.addingTimeInterval(Double(offset)))
        }
        #expect(fixture.store.recentPostIDs == (102..<107).reversed().map(uuid))
        let revisitTime = now.addingTimeInterval(23 * 60 * 60)
        fixture.store.markViewed(pageID: pages[2].id, now: revisitTime)
        #expect(fixture.store.recentPostIDs.first == pages[2].memoryID)
        #expect(Set(fixture.store.recentPostIDs).count == 5)
        fixture.store.expireRecent(now: now.addingTimeInterval(25 * 60 * 60))
        #expect(fixture.store.recentPostIDs == [pages[2].memoryID])
        fixture.store.expireRecent(now: revisitTime.addingTimeInterval(24 * 60 * 60))
        #expect(fixture.store.recentPostIDs.isEmpty)
        #expect(pages.allSatisfy { fixture.store.hasSeen(postID: $0.memoryID) })
    }

    @Test
    func seenAndRecentMetadataPersistButSeenSurvivesPinExpiry() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = [page(100), page(101)]
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        fixture.store.markViewed(pageID: pages[0].id, now: now)

        let restored = MapPostRecommendationStore(defaults: fixture.defaults)
        restored.configure(accountID: accountID, pages: pages, now: now.addingTimeInterval(60))
        #expect(restored.recentPostIDs == [pages[0].memoryID])
        #expect(restored.hasSeen(postID: pages[0].memoryID))
        #expect(restored.recommendedPageID == pages[1].id)
        restored.expireRecent(now: now.addingTimeInterval(24 * 60 * 60))

        let later = MapPostRecommendationStore(defaults: fixture.defaults)
        later.configure(accountID: accountID, pages: pages, now: now.addingTimeInterval(25 * 60 * 60))
        #expect(later.recentPostIDs.isEmpty)
        #expect(later.hasSeen(postID: pages[0].memoryID))
        #expect(later.batchPageIDs == [pages[1].id])
    }

    @Test
    func accountSwitchIsolatesStateAndClearsAnActiveSession() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = [page(100), page(101)]
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        fixture.store.markViewed(pageID: pages[0].id, now: now)
        _ = fixture.store.beginBrowsing(pageID: pages[0].id)
        fixture.store.configure(accountID: uuid(8), pages: pages, now: now)
        #expect(!fixture.store.isBrowsing)
        #expect(fixture.store.recentPostIDs.isEmpty)
        #expect(!fixture.store.hasSeen(postID: pages[0].memoryID))
        #expect(fixture.store.recommendedPageID == pages[0].id)
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        #expect(fixture.store.hasSeen(postID: pages[0].memoryID))
        #expect(fixture.store.recentPostIDs == [pages[0].memoryID])
        #expect(fixture.store.recommendedPageID == pages[1].id)
    }

    @Test
    func withdrawnPagesLeaveBatchAndRecentPinsWithoutReorderingSurvivors() throws {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = (100..<104).map { page($0) }
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        let original = fixture.store.batchPageIDs
        _ = fixture.store.beginBrowsing(pageID: original[0])
        fixture.store.markViewed(pageID: pages[1].id, now: now)
        fixture.store.configure(accountID: accountID, pages: [pages[3], pages[2]], now: now)
        #expect(fixture.store.batchPageIDs == Array(original.suffix(2)))
        #expect(fixture.store.recommendedPageID == nil)
        #expect(fixture.store.recentPostIDs.isEmpty)
        #expect(fixture.store.hasSeen(postID: pages[1].memoryID))
        #expect(fixture.store.pageID(for: pages[1].memoryID) == nil)
        #expect(fixture.store.beginBrowsing(pageID: pages[1].id).isEmpty)
    }

    @Test
    func emptyStartupCanRevealFirstArrivalButSubsequentRefreshCannotAutoAdvance() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        fixture.store.configure(accountID: accountID, pages: [], now: now)
        #expect(fixture.store.recommendedPageID == nil)
        let post = page(100)
        fixture.store.configure(accountID: accountID, pages: [post], now: now)
        #expect(fixture.store.recommendedPageID == post.id)
        fixture.store.markViewed(pageID: post.id, now: now)
        fixture.store.configure(accountID: accountID, pages: [post, page(101)], now: now)
        #expect(fixture.store.recommendedPageID == nil)
        #expect(fixture.store.batchPageIDs == [post.id])
        fixture.store.revealNext(now: now)
        #expect(fixture.store.recommendedPageID == page(101).id)
    }

    @Test
    func initialEmptyCatalogAndForegroundEventsPreserveSavedRecentMetadata() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = [page(100), page(101)]
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        fixture.store.markViewed(pageID: pages[0].id, now: now)

        let restored = MapPostRecommendationStore(defaults: fixture.defaults)
        let startupTime = now.addingTimeInterval(60)
        restored.configure(accountID: accountID, pages: [], now: startupTime)
        restored.expireRecent(now: startupTime)
        restored.endBrowsing(now: startupTime)
        restored.revealNext(now: startupTime)
        #expect(restored.recentPostIDs.isEmpty, "Unknown content must not appear as a map pin")
        #expect(restored.batchPageIDs.isEmpty)
        #expect(restored.recommendedPageID == nil)
        #expect(restored.hasSeen(postID: pages[0].memoryID))

        // Reload again to prove an empty startup did not overwrite persistence.
        let reloaded = MapPostRecommendationStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID, pages: pages, now: startupTime)
        #expect(reloaded.recentPostIDs == [pages[0].memoryID])
        #expect(reloaded.recommendedPageID == pages[1].id)
    }

    @Test
    func explicitlyPendingCatalogWaitsEvenWhenPartialPagesExist() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let post = page(100)
        fixture.store.configure(accountID: accountID, pages: [post], now: now,
            catalogIsReady: false)
        #expect(fixture.store.batchPageIDs.isEmpty)
        #expect(fixture.store.recommendedPageID == nil)
        #expect(fixture.store.pageID(for: post.memoryID) == nil)
        fixture.store.configure(accountID: accountID, pages: [post], now: now,
            catalogIsReady: true)
        #expect(fixture.store.batchPageIDs == [post.id])
        #expect(fixture.store.recommendedPageID == post.id)
    }

    @Test
    func explicitlyReadyEmptyStartupRevokesPersistedPinsButNotSeenHistory() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let post = page(100)
        fixture.store.configure(accountID: accountID, pages: [post], now: now)
        fixture.store.markViewed(pageID: post.id, now: now)

        let restored = MapPostRecommendationStore(defaults: fixture.defaults)
        restored.configure(accountID: accountID, pages: [], now: now,
            catalogIsReady: true)
        #expect(restored.recentPostIDs.isEmpty)
        #expect(restored.hasSeen(postID: post.memoryID))
        let reloaded = MapPostRecommendationStore(defaults: fixture.defaults)
        reloaded.configure(accountID: accountID, pages: [post], now: now)
        #expect(reloaded.recentPostIDs.isEmpty)
        #expect(reloaded.hasSeen(postID: post.memoryID))
        #expect(reloaded.recommendedPageID == nil)
    }

    @Test
    func emptyCatalogAfterReadinessRevokesAllAvailablePosts() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = [page(100), page(101)]
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        fixture.store.markViewed(pageID: pages[0].id, now: now)
        fixture.store.configure(accountID: accountID, pages: [], now: now)
        #expect(fixture.store.batchPageIDs.isEmpty)
        #expect(fixture.store.recommendedPageID == nil)
        #expect(fixture.store.recentPostIDs.isEmpty)
        #expect(fixture.store.hasSeen(postID: pages[0].memoryID))
        #expect(fixture.store.pageID(for: pages[0].memoryID) == nil)
    }

    @Test
    func switchingAccountsWhileCatalogIsPendingDoesNotLeakOrEraseEitherAccount() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let pages = [page(100), page(101)]
        let otherAccount = uuid(8)
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        fixture.store.markViewed(pageID: pages[0].id, now: now)
        fixture.store.configure(accountID: otherAccount, pages: pages, now: now)
        fixture.store.markViewed(pageID: pages[1].id, now: now)

        fixture.store.configure(accountID: accountID, pages: [], now: now)
        #expect(fixture.store.batchPageIDs.isEmpty)
        #expect(fixture.store.recentPostIDs.isEmpty)
        #expect(fixture.store.recommendedPageID == nil)
        #expect(fixture.store.hasSeen(postID: pages[0].memoryID))
        #expect(!fixture.store.hasSeen(postID: pages[1].memoryID))
        fixture.store.configure(accountID: accountID, pages: pages, now: now)
        #expect(fixture.store.recentPostIDs == [pages[0].memoryID])
        fixture.store.configure(accountID: otherAccount, pages: pages, now: now)
        #expect(fixture.store.recentPostIDs == [pages[1].memoryID])
    }

    @Test
    func pendingCatalogStillExpiresPinsAtTwentyFourHours() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        let post = page(100)
        fixture.store.configure(accountID: accountID, pages: [post], now: now)
        fixture.store.markViewed(pageID: post.id, now: now)

        let restored = MapPostRecommendationStore(defaults: fixture.defaults)
        let tomorrow = now.addingTimeInterval(24 * 60 * 60)
        restored.configure(accountID: accountID, pages: [], now: tomorrow)
        restored.configure(accountID: accountID, pages: [post], now: tomorrow)
        #expect(restored.recentPostIDs.isEmpty)
        #expect(restored.hasSeen(postID: post.memoryID))
    }

    @Test
    func unknownPagesCannotStartSessionsOrBecomeSeen() {
        let fixture = isolatedStore()
        defer { fixture.cleanup() }
        fixture.store.configure(accountID: accountID, pages: [page(100)], now: now)
        #expect(fixture.store.beginBrowsing(pageID: page(999).id).isEmpty)
        fixture.store.markViewed(pageID: page(999).id, now: now)
        #expect(!fixture.store.isBrowsing)
        #expect(!fixture.store.hasSeen(postID: uuid(999)))
        #expect(fixture.store.recentPostIDs.isEmpty)
    }

    private func page(_ id: Int, author: Int = 1, far: Bool = false,
                      visibility: RealPost.Visibility = .publicAll,
                      coordinate: CLLocationCoordinate2D? = nil) -> FriendStoryPage {
        let time = now.addingTimeInterval(-Double(id))
        let post = RealPost(id: uuid(id), userId: uuid(author),
            center: coordinate ?? .init(latitude: far ? 40.7128 : 47.6062,
                longitude: far ? -74.0060 : -122.3321),
            radiusMeters: 220, message: "Mock Post", attachments: [], likes: [], comments: [],
            visibility: visibility, createdAt: time, expiresAt: time.addingTimeInterval(60))
        return .init(id: "reel:\(post.id.uuidString)", authorID: post.userId, memoryID: post.id,
            mediaID: nil, publishedAt: time, capturedAt: time, expiresAt: .distantFuture,
            readKey: "mock:\(post.id.uuidString)", kind: .reelCard, expectedMedia: [], content: .reel(post))
    }

    private func uuid(_ id: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", id))!
    }

    private func isolatedStore() -> (store: MapPostRecommendationStore,
                                    defaults: UserDefaults, cleanup: () -> Void) {
        let suite = "MapPostRecommendationStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (MapPostRecommendationStore(defaults: defaults), defaults,
                { defaults.removePersistentDomain(forName: suite) })
    }
}
