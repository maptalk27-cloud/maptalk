import Combine
import CoreLocation
import Foundation

/// Per-account Post discovery. This does not fetch or retain media.
@MainActor
final class MapPostRecommendationStore: ObservableObject {
    @Published private(set) var batchPageIDs: [String] = []
    @Published private(set) var recentPostIDs: [UUID] = []
    @Published private(set) var recommendedPageID: String?
    private(set) var isBrowsing = false

    private struct Candidate {
        let pageID: String
        let postID: UUID
        let authorID: UUID
        let publishedAt: Date
        let isOutsideDemoViewport: Bool
    }

    private struct RecentPost: Codable, Equatable {
        let postID: UUID
        let viewedAt: Date
    }

    private struct PersistedState: Codable {
        let seenPostIDs: Set<UUID>
        let recentPosts: [RecentPost]
    }

    private static let batchLimit = 10
    private static let recentLimit = 5
    private static let recentLifetime: TimeInterval = 24 * 60 * 60
    private static let demoCenter = CLLocation(latitude: 47.6062, longitude: -122.3321)
    private let defaults: UserDefaults
    private var accountID: UUID?
    // Only identity/ranking metadata is indexed. Existing feed caches continue
    // to own all Post content and thumbnails; a batch contains at most ten IDs.
    private var availablePages: [String: Candidate] = [:]
    private var pageIDsByPostID: [UUID: String] = [:]
    private var seenPostIDs: Set<UUID> = []
    private var recentPosts: [RecentPost] = []
    private var hasBuiltInitialBatch = false
    private var hasReadyCatalog = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// A first empty mock feed can mean its async catalog has not arrived.
    /// Pass true for a known-authoritative empty catalog, or false while loading.
    /// Without an explicit value, emptiness is authoritative only after a
    /// nonempty/explicitly-ready catalog has been accepted for this account.
    func configure(accountID: UUID, pages: [FriendStoryPage], now: Date = .now,
                   catalogIsReady: Bool? = nil, authorizedFriendIDs: Set<UUID> = [],
                   usesDemoGeography: Bool = true) {
        if self.accountID != accountID {
            self.accountID = accountID
            availablePages = [:]
            pageIDsByPostID = [:]
            batchPageIDs = []
            recommendedPageID = nil
            isBrowsing = false
            hasBuiltInitialBatch = false
            hasReadyCatalog = false
            loadState()
        }

        guard catalogIsReady ?? (hasReadyCatalog || !pages.isEmpty) else {
            // Retention still expires by time, but an unknown catalog cannot
            // revoke persisted IDs. Unknown pages are not exposed as pins.
            expireRecent(now: now)
            return
        }

        var available: [String: Candidate] = [:]
        var byPost: [UUID: String] = [:]
        for page in pages.sorted(by: { $0.id < $1.id }) {
            guard page.authorID != accountID,
                  case let .reel(post) = page.content,
                  post.userId != accountID,
                  post.userId == page.authorID,
                  post.id == page.memoryID,
                  post.visibility == .publicAll || (post.visibility == .friendsOnly && authorizedFriendIDs.contains(post.id)),
                  let coordinate = page.coordinate,
                  byPost[post.id] == nil else { continue }
            available[page.id] = Candidate(pageID: page.id, postID: post.id,
                authorID: page.authorID, publishedAt: page.publishedAt,
                isOutsideDemoViewport: usesDemoGeography && Self.demoCenter.distance(from: CLLocation(
                    latitude: coordinate.latitude, longitude: coordinate.longitude)) > 15_000)
            byPost[post.id] = page.id
        }
        availablePages = available
        pageIDsByPostID = byPost
        hasReadyCatalog = true

        // Withdrawn/private Posts disappear immediately, but surviving pages
        // keep their original relative order even during an active session.
        let retainedBatch = batchPageIDs.filter { available[$0] != nil }
        if retainedBatch != batchPageIDs { batchPageIDs = retainedBatch }
        if let target = recommendedPageID, available[target] == nil {
            recommendedPageID = nil
        }
        expireRecent(now: now)

        // The first nonempty feed may arrive after initial configuration.
        // Later refreshes never select another target or refill the batch.
        if !hasBuiltInitialBatch, !isBrowsing, !available.isEmpty {
            hasBuiltInitialBatch = true
            revealNext(now: now)
        }
    }

    func pageID(for postID: UUID) -> String? {
        pageIDsByPostID[postID]
    }

    func hasSeen(postID: UUID) -> Bool {
        seenPostIDs.contains(postID)
    }

    /// Entering a recent pin must not insert it into or reorder the batch.
    /// Viewing is confirmed separately, after the content actually appears.
    func beginBrowsing(pageID: String) -> [String] {
        guard let candidate = availablePages[pageID] else { return [] }
        if batchPageIDs.contains(pageID) {
            isBrowsing = true
            return batchPageIDs
        }
        guard recentPostIDs.contains(candidate.postID) else { return [] }
        isBrowsing = true
        return [pageID]
    }

    func markViewed(pageID: String, now: Date = .now) {
        guard let candidate = availablePages[pageID] else { return }
        seenPostIDs.insert(candidate.postID)
        recentPosts.removeAll { $0.postID == candidate.postID }
        recentPosts.insert(.init(postID: candidate.postID, viewedAt: now), at: 0)
        pruneRecent(now: now)
        publishRecentIDs()
        persistState()
        if recommendedPageID == pageID { recommendedPageID = nil }
        // Never advance, refill, or sort a queue in response to a view event.
    }

    func endBrowsing(now: Date = .now) {
        isBrowsing = false
        expireRecent(now: now)
    }

    func revealNext(now: Date = .now) {
        expireRecent(now: now)
        guard !isBrowsing else { return }
        if !batchPageIDs.contains(where: isUnseen) {
            batchPageIDs = makeNextBatch()
        }
        recommendedPageID = batchPageIDs.first(where: isUnseen)
    }

    /// Event-driven pruning only: called on feed refresh/foreground/exit.
    /// Expiring a pin deliberately does not erase durable seen history.
    func expireRecent(now: Date = .now) {
        let previous = recentPosts
        pruneRecent(now: now)
        publishRecentIDs()
        if recentPosts != previous { persistState() }
    }

    private func isUnseen(_ pageID: String) -> Bool {
        guard let candidate = availablePages[pageID] else { return false }
        return !seenPostIDs.contains(candidate.postID)
    }

    private func makeNextBatch() -> [String] {
        var remaining = availablePages.values.filter { !seenPostIDs.contains($0.postID) }
            .sorted {
                if $0.publishedAt != $1.publishedAt { return $0.publishedAt > $1.publishedAt }
                return $0.pageID < $1.pageID
            }
        guard !remaining.isEmpty else { return [] }

        // Deliberately show an offscreen example first in this Seattle mock.
        // The viewport is fixed demo data, never the user's moving camera.
        let firstIndex = remaining.firstIndex(where: \.isOutsideDemoViewport) ?? 0
        var result = [remaining.remove(at: firstIndex)]
        var authorCounts = [result[0].authorID: 1]
        while !remaining.isEmpty, result.count < Self.batchLimit {
            let lastAuthor = result.last?.authorID
            let alternateIndices = remaining.indices.filter { remaining[$0].authorID != lastAuthor }
            let eligibleIndices = alternateIndices.isEmpty ? Array(remaining.indices) : alternateIndices
            let nextIndex = eligibleIndices.min {
                let lhsCount = authorCounts[remaining[$0].authorID, default: 0]
                let rhsCount = authorCounts[remaining[$1].authorID, default: 0]
                return lhsCount == rhsCount ? $0 < $1 : lhsCount < rhsCount
            }!
            let next = remaining.remove(at: nextIndex)
            result.append(next)
            authorCounts[next.authorID, default: 0] += 1
        }
        return result.map(\.pageID)
    }

    private func pruneRecent(now: Date) {
        var retainedIDs = Set<UUID>()
        recentPosts = Array(recentPosts.filter {
            (!hasReadyCatalog || pageIDsByPostID[$0.postID] != nil)
                && now.timeIntervalSince($0.viewedAt) < Self.recentLifetime
                && retainedIDs.insert($0.postID).inserted
        }.prefix(Self.recentLimit))
    }

    private func publishRecentIDs() {
        let ids = recentPosts.compactMap {
            pageIDsByPostID[$0.postID] == nil ? nil : $0.postID
        }
        if ids != recentPostIDs { recentPostIDs = ids }
    }

    private var persistenceKey: String? {
        accountID.map { "maptalk.mock.map-post-recommendations.v1.\($0.uuidString)" }
    }

    private func loadState() {
        guard let key = persistenceKey, let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(PersistedState.self, from: data) else {
            seenPostIDs = []
            recentPosts = []
            recentPostIDs = []
            return
        }
        seenPostIDs = saved.seenPostIDs
        recentPosts = saved.recentPosts
        publishRecentIDs()
    }

    private func persistState() {
        guard let key = persistenceKey,
              let data = try? JSONEncoder().encode(PersistedState(
                seenPostIDs: seenPostIDs, recentPosts: recentPosts)) else { return }
        defaults.set(data, forKey: key)
    }
}
