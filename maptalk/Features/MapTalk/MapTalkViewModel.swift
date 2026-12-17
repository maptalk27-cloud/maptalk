import Combine
import CoreLocation
import Foundation
import MapKit

/// One consumer-facing landmark choice. Public directory data, friends'
/// public check-ins, and the person's private MyMap copy are provenance for
/// the same place, not three duplicate rows in the picker.
struct MapTalkNearbyPlaceOption: Identifiable {
    let place: RatedPOI
    let distanceMeters: CLLocationDistance
    let isPublicDirectoryPlace: Bool
    let isInMyMap: Bool
    let friendUsers: [User]
    /// Distinct people in public check-ins. This intentionally excludes the
    /// person's private MyMap history.
    let publicVisitorCount: Int
    /// Only the current person's distinct visits, including private ones.
    /// Saved membership alone is not evidence that somebody visited a place.
    var ownCheckIns: [RatedPOI.CheckIn] = []

    var id: UUID { place.id }
    var hasHistory: Bool { !ownCheckIns.isEmpty || publicVisitorCount > 0 }
    var historyPriority: Int { !ownCheckIns.isEmpty ? 0 : (publicVisitorCount > 0 ? 1 : 2) }

    static func ranked(_ options: [Self], query: String = "") -> [Self] {
        // Calculate keys once, not repeatedly inside the sort comparator.
        options.filter {
            $0.distanceMeters.isFinite && $0.distanceMeters >= 0
                && !POIRecommendationPolicy.isSupportingFacility(name: $0.place.poi.name,
                                                                category: $0.place.poi.category)
        }.map { option in
            (option: option,
             match: POIRecommendationPolicy.nameMatch(option.place.poi.name, query: query),
             score: POIRecommendationPolicy.score(category: option.place.poi.category,
                 distanceMeters: option.distanceMeters),
             distance: POIRecommendationPolicy.distanceBand(option.distanceMeters))
        }.sorted { lhs, rhs in
            if lhs.match != rhs.match { return lhs.match > rhs.match }
            // Real history is the primary recommendation signal, not a small
            // bonus that a nearby hotel can erase. Named searches still put
            // the requested venue first. Only eligible candidates reach here.
            if lhs.option.historyPriority != rhs.option.historyPriority {
                return lhs.option.historyPriority < rhs.option.historyPriority
            }
            if lhs.option.ownCheckIns.count != rhs.option.ownCheckIns.count {
                return lhs.option.ownCheckIns.count > rhs.option.ownCheckIns.count
            }
            if lhs.option.publicVisitorCount != rhs.option.publicVisitorCount {
                return lhs.option.publicVisitorCount > rhs.option.publicVisitorCount
            }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            return lhs.option.id.uuidString < rhs.option.id.uuidString
        }.map(\.option)
    }
}

struct MapTalkNearbyPlaceSearchResult {
    let options: [MapTalkNearbyPlaceOption]
    let issue: POISearchIssue?

    init(options: [MapTalkNearbyPlaceOption], issue: POISearchIssue? = nil) {
        self.options = options
        self.issue = issue
    }
}

/// Refresh a search in place. Loading is not an empty result, and results
/// from an old query must never appear under the next query's text.
struct MapTalkNearbyPlaceSearchState {
    private(set) var query = ""
    private(set) var options: [MapTalkNearbyPlaceOption] = []
    private(set) var issue: POISearchIssue?

    mutating func prepare(for query: String) {
        guard self.query != query else { return }
        self.query = query
        options = []
        issue = nil
    }

    mutating func receive(_ result: MapTalkNearbyPlaceSearchResult, for query: String) {
        guard self.query == query else { return }
        if result.issue == nil || !result.options.isEmpty {
            options = result.options
        }
        issue = result.issue
    }

    func presentedOptions(for query: String, nearbyPlaces: [MapTalkNearbyPlaceOption],
                          location: CLLocation?) -> [MapTalkNearbyPlaceOption] {
        guard let location else { return [] }
        let local = query.isEmpty ? nearbyPlaces : nearbyPlaces.filter {
            $0.place.poi.name.localizedStandardContains(query)
        }
        let latest = Dictionary(nearbyPlaces.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        // Live history wins over an older directory response for the same place.
        let searched = !query.isEmpty && self.query == query
            ? options.map { latest[$0.id] ?? $0 } : []
        var seen = Set<UUID>()
        let eligible = (local + searched).compactMap { option -> MapTalkNearbyPlaceOption? in
            guard seen.insert(option.id).inserted else { return nil }
            // Retaining rows during a refresh must not retain old GPS eligibility.
            let distance = POISelectionPolicy.distance(from: location.coordinate, to: option.place.poi.coordinate)
            let radius = query.isEmpty
                ? POISelectionPolicy.recommendationRadius(hasOwnCheckIns: !option.ownCheckIns.isEmpty)
                : POISelectionPolicy.searchRadius
            guard distance <= radius else { return nil }
            return .init(place: option.place, distanceMeters: distance,
                         isPublicDirectoryPlace: option.isPublicDirectoryPlace, isInMyMap: option.isInMyMap,
                         friendUsers: option.friendUsers, publicVisitorCount: option.publicVisitorCount,
                         ownCheckIns: option.ownCheckIns)
        }
        return MapTalkNearbyPlaceOption.ranked(eligible, query: query)
    }
}

@MainActor
final class MapTalkViewModel: ObservableObject {
    enum Scope {
        case global
        case user(User)
    }

    enum Mode: Int {
        case world
        case friends

        init(index: Int) {
            self = index == 1 ? .friends : .world
        }
    }

    @Published var mode: Mode = .world
    @Published var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 47.61, longitude: -122.33),
        span: MKCoordinateSpan(latitudeDelta: 0.15, longitudeDelta: 0.15)
    )
    @Published var ratedPOIs: [RatedPOI] = []
    @Published var reals: [RealPost] = []
    /// Stable public feed snapshots. Camera movement, selection and read state
    /// never rebuild these arrays; only feed sources or an explicit expiry do.
    @Published private(set) var activeFeedItems: [RealStoriesRow.StoryItem] = []
    @Published private(set) var activeFeedPOIs: [RatedPOI] = []
    @Published private(set) var activeFeedReels: [RealPost] = []
    /// nil identifies preview/repository mode. A connected global feed always
    /// has a metadata array, even when empty or its media is still downloading.
    @Published private(set) var friendStoryRecords: [BackendMemory]?
    @Published private(set) var activityPOIs: [RatedPOI] = []
    @Published private(set) var activityReels: [RealPost] = []
    /// Historical Posts are independent of the 24-hour person/POI story rail.
    @Published private(set) var postFeedRecords: [BackendMemory]?
    @Published private(set) var postFeedReels: [RealPost] = []
    @Published private(set) var hasMorePosts = false
    @Published private(set) var isLoadingPosts = false
    @Published private(set) var postFeedIssue: String?
    @Published var userCoordinate: CLLocationCoordinate2D?
    /// The unprojected device reading is kept alongside the coordinate so a
    /// publish can reject a stale or invalid location instead of silently
    /// falling back to wherever the map happened to be browsing.
    private(set) var liveLocation: CLLocation?
    @Published private(set) var locationAuthorization: CLAuthorizationStatus
    @Published private(set) var isLoadingNearbyPlaces = true
    @Published private(set) var nearbyPlaceIssue: POISearchIssue?

    let scope: Scope
    @Published private(set) var friendFootprints: [MapTalkFriendFootprint] = []
    private let previewFootprints: [MapTalkFriendFootprint]
    private let environment: AppEnvironment
    private let mapSearchRegion = PassthroughSubject<MKCoordinateRegion, Never>()
    private let nearbyPlaceRefresh = PassthroughSubject<CLLocationCoordinate2D, Never>()
    // Derived from the account's durable local archive, not an Apple directory
    // query. GPS and camera changes never rebuild the owned history/index.
    @Published private(set) var postLocationLibrary = MapTalkPostLocationLibrary.empty
    private var postLocationCache = MapTalkPostLocationCache()
    private var backendMapSearch: Task<Void, Never>?
    private var lastBackendMapRegion: MKCoordinateRegion?
    @Published private(set) var withdrawnPublicMemoryIDs: Set<UUID> = []
    private var freshnessDate = Date.now
    private var repositoryPOIs: [RatedPOI] = []
    @Published private var nearbySocialPOIs: [RatedPOI] = []
    private var repositoryActivePOIs: [RatedPOI] = []
    @Published private var nearbyDirectoryPOIs: [RatedPOI] = []
    private var repositoryMapReels: [RealPost] = []
    private var repositoryActiveReels: [RealPost] = []
    private var repositoryStoryRecords: [BackendMemory]?
    private var publishedPOIOverlays: [RatedPOI] = []
    private var publishedReelOverlays: [RealPost] = []
    private var shouldCenterWhenLocationArrives = false
    private var shouldApplyInitialLocation = false
    private var lastVisibleRegion: MKCoordinateRegion?
    private var retainedActiveFeedItemID: UUID?
    private var activeFeedExpiryWorkItem: DispatchWorkItem?
    private(set) var nextActiveFeedExpiryDate: Date?
    private var cancellables = Set<AnyCancellable>()
    private var mapActivityCancellables = Set<AnyCancellable>()
    private var isMapActive = true
    private var isPublishingLocationActive = false
    init(environment: AppEnvironment, scope: Scope = .global) {
        self.environment = environment
        self.scope = scope
        previewFootprints = environment.backend == nil && environment.build.featureFlags.contains(.mock)
            ? MapTalkFriendFootprint.previewData : []
        locationAuthorization = environment.location.authorization.value
        if !environment.build.featureFlags.contains(.mock) {
            region = MapStartupLocation.worldRegion
            if case .global = scope {
                if let location = MapStartupLocation.usable(environment.location.location.value) {
                    region = MapStartupLocation.region(around: location.coordinate)
                } else {
                    shouldApplyInitialLocation = true
                }
            }
        }
        switch scope {
        case .global:
            friendFootprints = previewFootprints
            if let backend = environment.backend {
                // BackendStore and this subscriber are main-actor owned. Do not
                // enqueue an older snapshot behind a synchronous withdrawal.
                backend.feedRecords.sink { [weak self] records in
                    guard let self else { return }
                    repositoryStoryRecords = records
                    rebuildFriendStoryRecords(asOf: .now)
                }.store(in: &cancellables)
                backend.postFeedRecords.sink { [weak self] records in
                    guard let self else { return }
                    postFeedRecords = records.filter { !self.withdrawnPublicMemoryIDs.contains($0.id) }
                }.store(in: &cancellables)
                backend.postFeedReels.sink { [weak self] reels in
                    guard let self else { return }
                    postFeedReels = reels.filter { !self.withdrawnPublicMemoryIDs.contains($0.id) }
                }.store(in: &cancellables)
                backend.$hasMorePosts.assign(to: &$hasMorePosts)
                backend.$isLoadingPosts.assign(to: &$isLoadingPosts)
                backend.$postFeedIssue.assign(to: &$postFeedIssue)
            }
            bind()
        case let .user(user):
            friendFootprints = []
            loadUserScope(for: user)
        }
        environment.backend?.publicContentChanges
            .sink { [weak self] ids in self?.withdrawPublicMemories(ids) }
            .store(in: &cancellables)
        environment.backend?.restoredSharedPosts.sink { [weak self] ids in
            self?.withdrawnPublicMemoryIDs.subtract(ids)
        }.store(in: &cancellables)
        environment.backend?.updatedPublicCheckIns
            .sink { [weak self] ids in self?.withdrawPublicMemories(ids, replacingPublicCheckIns: true) }
            .store(in: &cancellables)
        if environment.backend == nil {
            environment.myMapArchive.demoRemovedVisitIDs
                .filter { !$0.isEmpty }
                .sink { [weak self] ids in self?.withdrawPublicMemories(ids) }
                .store(in: &cancellables)
        }
        environment.backend?.mediaContentChanges
            .sink { [weak self] ids in self?.refreshVisibleMedia(for: ids) }
            .store(in: &cancellables)
    }

    /// Opening one card can hydrate its video after the map metadata arrived.
    /// Replace media only inside this map's existing public scope; never add
    /// private records, broaden history, or move the camera during that update.
    private func refreshVisibleMedia(for ids: Set<UUID>) {
        guard isMapActive, let backend = environment.backend else { return }
        let present = Set(repositoryPOIs.flatMap { $0.checkIns.map(\.id) }
            + repositoryMapReels.map(\.id))
        let changed = ids.intersection(present)
        guard !changed.isEmpty else { return }
        let snapshot = backend.cachedSnapshot(for: Array(changed), publicOnly: true)
        let visits = Dictionary(snapshot.pois.flatMap(\.checkIns).map { ($0.id, $0.media) },
                                uniquingKeysWith: { _, latest in latest })
        let posts = Dictionary(snapshot.reels.map { ($0.id, $0.attachments) },
                               uniquingKeysWith: { _, latest in latest })
        repositoryPOIs = repositoryPOIs.map { place in
            var place = place
            for index in place.checkIns.indices {
                if let media = visits[place.checkIns[index].id] {
                    place.checkIns[index].media = media
                }
            }
            return place
        }
        repositoryMapReels = repositoryMapReels.map { post in
            var post = post
            if let attachments = posts[post.id] { post.attachments = attachments }
            return post
        }
        rebuildMapRenderContent()
        if case .user = scope {
            repositoryActiveReels = repositoryMapReels
            activeFeedPOIs = repositoryPOIs
            activeFeedReels = repositoryMapReels
            activityPOIs = repositoryPOIs
            activityReels = repositoryMapReels
            activeFeedItems = MapStoryFeed.items(reals: repositoryMapReels, ratedPOIs: repositoryPOIs,
                onlyRecentPOIStories: false, userProvider: self.user(for:), now: .now)
        }
    }

    private func withdrawPublicMemories(_ ids: Set<UUID>, replacingPublicCheckIns: Bool = false) {
        // Search-render records are separate from the feed. Remove the exact
        // withdrawn visits immediately, before fetching the current viewport.
        if replacingPublicCheckIns { withdrawnPublicMemoryIDs.subtract(ids) }
        else { withdrawnPublicMemoryIDs.formUnion(ids) }
        repositoryStoryRecords?.removeAll { ids.contains($0.id) }
        postFeedRecords?.removeAll { ids.contains($0.id) }
        postFeedReels.removeAll { ids.contains($0.id) }
        rebuildFriendStoryRecords(asOf: .now)
        backendMapSearch?.cancel()
        repositoryPOIs = BackendStore.removingMemories(ids, from: repositoryPOIs)
        nearbySocialPOIs = BackendStore.removingMemories(ids, from: nearbySocialPOIs)
        repositoryActivePOIs = BackendStore.removingMemories(ids, from: repositoryActivePOIs)
        publishedPOIOverlays = BackendStore.removingMemories(ids, from: publishedPOIOverlays)
        repositoryMapReels.removeAll { ids.contains($0.id) }
        repositoryActiveReels.removeAll { ids.contains($0.id) }
        publishedReelOverlays.removeAll { ids.contains($0.id) }
        retainedActiveFeedItemID = nil
        rebuildMapRenderContent()
        switch scope {
        case .global:
            rebuildActiveFeed(asOf: .now)
            searchMap(in: lastBackendMapRegion ?? region)
        case let .user(user):
            activeFeedPOIs = BackendStore.removingMemories(ids, from: activeFeedPOIs)
            activeFeedReels.removeAll { ids.contains($0.id) }
            activityPOIs = activeFeedPOIs
            activityReels = activeFeedReels
            activeFeedItems = MapStoryFeed.items(reals: activeFeedReels, ratedPOIs: activeFeedPOIs,
                onlyRecentPOIStories: false, userProvider: self.user(for:), now: .now)
            if environment.backend != nil { loadUserScope(for: user, updateRegion: false) }
        }
    }

    /// Prefetch before the last card, without blocking swiping or moving the map.
    func postFeedDidSelect(memoryID: UUID) {
        guard environment.backend != nil else { return } // The card verifies access before rendering.
        guard let records = postFeedRecords,
              let index = records.firstIndex(where: { $0.id == memoryID }),
              index >= max(0, records.count - 4), postFeedIssue == nil else { return }
        loadMorePosts()
    }

    func loadMorePosts() {
        guard let backend = environment.backend, hasMorePosts, !isLoadingPosts else { return }
        Task { try? await backend.loadMorePosts() }
    }

    func refreshPosts() {
        guard let backend = environment.backend, !isLoadingPosts else { return }
        Task { try? await backend.refreshPosts() }
    }

    func onAppear() {
        guard isMapActive else { return }
        if case .global = scope {
            environment.location.setBrowsingActive(true)
            searchMap(in: lastVisibleRegion ?? region)
            refreshFreshness()
            refreshBackendIfNeeded()
        }
    }

    func onBecomeActive() {
        guard isMapActive else { return }
        refreshFreshness()
        refreshBackendIfNeeded()
    }

    /// Keep the cached map and its data subscriptions, but do not keep doing
    /// location-driven searches for a tab that is no longer being viewed.
    func setMapActivity(_ active: Bool) {
        guard case .global = scope, isMapActive != active else { return }
        isMapActive = active
        mapActivityCancellables.removeAll()
        backendMapSearch?.cancel()
        backendMapSearch = nil
        environment.location.setBrowsingActive(active)
        environment.location.setPreciseUpdatesActive(active && isPublishingLocationActive)
        guard active else { return }

        // CurrentValueSubject replays the latest GPS reading when rebound;
        // publishing keeps using the real device fix, never the map center.
        bindMapActivity()
        searchMap(in: lastVisibleRegion ?? lastBackendMapRegion ?? region)
        refreshFreshness()
        refreshBackendIfNeeded()
    }

    /// Precise GPS is scoped to composing, not to an app left on its home tab.
    /// The raw device sample remains separate from the map's visual position.
    func setPublishingLocationActive(_ active: Bool) {
        guard case .global = scope, isPublishingLocationActive != active else { return }
        isPublishingLocationActive = active
        environment.location.setPreciseUpdatesActive(active && isMapActive)
    }

    private func refreshBackendIfNeeded() {
        guard case .global = scope, let backend = environment.backend else { return }
        // The store coalesces concurrent reads and suppresses recent refreshes,
        // including overlapping first appearance / foreground notifications.
        Task { do { try await backend.refreshIfNeeded() } catch {
            if backend.isActive && !(error is CancellationError) { backend.issue = error.localizedDescription }
        } }
    }

    /// Refresh both map layers together, including after a long background stay.
    /// Keeping one clock for the snapshot avoids a marker changing mid-tap.
    func refreshFreshness(asOf now: Date = .now) {
        guard case .global = scope else { return }
        // Retention only bridges an expiry while someone is reading the card.
        // Reopening the app after a long background stay must not carry that
        // temporary exception into a new browsing session.
        if let retainedActiveFeedItemID,
           let retained = activeFeedItems.first(where: { $0.id == retainedActiveFeedItemID }) {
            let remainsActive: Bool
            switch retained.source {
            case let .real(real):
                remainsActive = StoryReadKeys.isActive(real, asOf: now)
            case let .poi(group):
                remainsActive = hasRecentVisit(group.ratedPOI, asOf: now)
            case .journey:
                remainsActive = StoryReadKeys.isFresh(retained.timestamp, asOf: now)
            }
            if !remainsActive { self.retainedActiveFeedItemID = nil }
        }
        rebuildActiveFeed(asOf: now)
    }

    /// Search-render input follows the map camera. It is intentionally
    /// independent from the device coordinate and the top active feed.
    func searchMap(in region: MKCoordinateRegion) {
        guard case .global = scope else { return }
        lastBackendMapRegion = region
        guard isMapActive else { return }
        if let backend = environment.backend {
            backendMapSearch?.cancel()
            let revision = backend.publicContentRevision
            backendMapSearch = Task { [weak self] in
                do {
                    try Task.checkCancellation()
                    let apply: (BackendStore.Snapshot) -> Void = { [weak self] content in
                        guard let self, isMapActive, !Task.isCancelled, backend.isActive,
                              revision == backend.publicContentRevision else { return }
                        repositoryPOIs = content.pois
                        repositoryMapReels = content.reels
                        rebuildMapRenderContent()
                    }
                    let content = try await backend.loadMap(region, includeVideos: false, onUpdate: apply)
                    try Task.checkCancellation()
                    apply(content)
                } catch {
                    if Task.isCancelled == false, backend.isActive { backend.issue = error.localizedDescription }
                }
            }
            return
        }
        mapSearchRegion.send(region)
    }

    /// A feed item can be selected before the camera search response arrives.
    /// Retain that one canonical place so focusing it never lands on an empty
    /// map; closing or selecting another item releases it naturally.
    func mapRenderPOIs(
        retaining selectedID: UUID?,
        selectedMapPOI: RatedPOI? = nil
    ) -> [RatedPOI] {
        var result = mergePOIs(
            preferred: activeFeedPOIs,
            fallback: ratedPOIs.filter { isUserScope || hasRecentVisit($0, asOf: freshnessDate) }
        )
        if let selectedID,
           let selectedMapPOI,
           selectedMapPOI.id == selectedID,
           isUserScope || hasRecentVisit(selectedMapPOI, asOf: freshnessDate) {
            let remaining = removingWithdrawnVisits(from: selectedMapPOI)
            if let remaining {
                result = mergePOIs(preferred: [remaining], fallback: result)
            }
        }
        return result.compactMap { removingUnavailableMapVisits(from: $0) }
            .filter { isUserScope || hasRecentVisit($0, asOf: freshnessDate) }
    }

    /// Feed membership stays recent, but opening its original place card must
    /// not replace public history with the feed's 24-hour slice. These sources
    /// are public projections only; private MyMap visits are never borrowed.
    func publicPlaceDetails(id: UUID, latestPublicPlace: RatedPOI? = nil) -> RatedPOI? {
        let sources = [
            latestPublicPlace?.id == id ? latestPublicPlace : nil,
            ratedPOIs.first { $0.id == id },
            friendFootprints.first { $0.ratedPOI.id == id }?.ratedPOI,
            activityPOIs.first { $0.id == id }
        ].compactMap { $0 }.compactMap { removingUnavailableMapVisits(from: $0) }
        guard var result = sources.first else { return nil }
        for source in sources.dropFirst() {
            // Metadata and downloads can arrive independently. For a shared
            // visit, an unloaded snapshot must not erase already-ready media.
            for visit in source.checkIns {
                if let index = result.checkIns.firstIndex(where: { $0.id == visit.id }) {
                    result.checkIns[index].media = mergeReadyPlaceMedia(
                        result.checkIns[index].media, with: visit.media)
                } else {
                    result.checkIns.append(visit)
                }
            }
            result.media = mergeReadyPlaceMedia(result.media, with: source.media)
        }
        return result
    }

    private func mergeReadyPlaceMedia(_ existing: [RatedPOI.Media], with incoming: [RatedPOI.Media]) -> [RatedPOI.Media] {
        let existingIDs = Set(existing.map(\.id))
        let incomingIDs = Set(incoming.map(\.id))
        // A photo can finish before a preceding video. When a fuller snapshot
        // arrives, use its publication order rather than download-completion order.
        if existingIDs.isStrictSubset(of: incomingIDs) { return incoming }
        return existing + incoming.filter { !existingIDs.contains($0.id) }
    }

    func mapRenderReels(
        retaining selectedID: UUID?,
        selectedMapReel: RealPost? = nil
    ) -> [RealPost] {
        var result = merge(activeFeedReels, with: reals)
        var unavailableIDs = unavailableMapMemoryIDs
        if let selectedID,
           let selectedMapReel,
           selectedMapReel.id == selectedID,
           !withdrawnPublicMemoryIDs.contains(selectedMapReel.id) {
            result = merge([selectedMapReel], with: result)
            // A selected, still-authorized Post is not general map discovery.
            // The map's 24-hour absence must not hide its explicit destination.
            if [.publicAll, .friendsOnly].contains(selectedMapReel.visibility), environment.backend?.isActive == true,
               postFeedRecords?.contains(where: {
                   $0.id == selectedID && $0.ownerId == selectedMapReel.userId
                       && $0.kind == "reel" && ($0.visibility == "public" || $0.visibility == "friends")
                       && ($0.moderationStatus == nil || $0.moderationStatus == "approved")
               }) == true {
                unavailableIDs.remove(selectedID)
            }
        }
        return result.filter { !unavailableIDs.contains($0.id) }
    }

    private var unavailableMapMemoryIDs: Set<UUID> {
        guard case .global = scope else { return withdrawnPublicMemoryIDs }
        return withdrawnPublicMemoryIDs.union(environment.backend?.excludedMapMemoryIDs ?? [])
    }

    private func removingUnavailableMapVisits(from place: RatedPOI) -> RatedPOI? {
        let ids = unavailableMapMemoryIDs
        guard place.checkIns.contains(where: { ids.contains($0.id) }) else { return place }
        return BackendStore.removingMemories(ids, from: [place]).first
    }

    func removingWithdrawnVisits(from place: RatedPOI) -> RatedPOI? {
        guard place.checkIns.contains(where: { withdrawnPublicMemoryIDs.contains($0.id) }) else { return place }
        return BackendStore.removingMemories(withdrawnPublicMemoryIDs, from: [place]).first
    }

    private func hasRecentVisit(_ place: RatedPOI, asOf now: Date) -> Bool {
        place.checkIns.contains { StoryReadKeys.isFresh($0.activityDate, asOf: now) }
    }

    /// Keep the currently opened feed item stable if its TTL crosses while
    /// the card is on screen. It leaves the normal feed as soon as the user
    /// closes or chooses another context.
    func retainActiveFeedItem(id: UUID) {
        guard activeFeedItems.contains(where: { $0.id == id }) else { return }
        let previousID = retainedActiveFeedItemID
        guard previousID != id else { return }
        retainedActiveFeedItemID = id
        if previousID != nil {
            rebuildActiveFeed(asOf: .now)
        }
    }

    func releaseRetainedActiveFeedItem() {
        guard retainedActiveFeedItemID != nil else { return }
        retainedActiveFeedItemID = nil
        rebuildActiveFeed(asOf: .now)
    }

    func centerOnUser() {
        shouldApplyInitialLocation = false
        environment.location.requestWhenInUse()
        guard let location = MapStartupLocation.usable(environment.location.location.value) else {
            shouldCenterWhenLocationArrives = true
            return
        }
        shouldCenterWhenLocationArrives = false
        centerRegion(on: location.coordinate)
    }

    private func centerRegion(on coordinate: CLLocationCoordinate2D) {
        let visibleSpan = (lastVisibleRegion ?? region).span
        // Before the first fix the neutral world camera is only a placeholder,
        // not a zoom level the locate button should preserve.
        let span = visibleSpan.latitudeDelta >= 90
            ? MapStartupLocation.region(around: coordinate).span : visibleSpan
        region = MKCoordinateRegion(center: coordinate, span: span)
    }

    /// A late GPS update must never pull the camera away after the person has
    /// started browsing or selected a story. The locate button can opt in again.
    func cancelPendingLocationFocus() {
        shouldApplyInitialLocation = false
        shouldCenterWhenLocationArrives = false
    }

    func rememberVisibleRegion(_ region: MKCoordinateRegion) {
        lastVisibleRegion = region
    }

    func user(for id: UUID) -> User? {
        // A profile-scoped map may have been opened with an older identity.
        // Keep its cards in sync with the server-backed username and avatar.
        if let current = environment.backend?.user(for: id) { return current }
        if case let .user(user) = scope, user.id == id {
            return user
        }
        return environment.user(for: id)
    }

    /// MapTalk exposes only snapshots attached to public Reels. Private Bubble
    /// snapshots remain reachable from MyMap through its own provider.
    func journey(for id: UUID) -> JourneyPost? {
        if let backend = environment.backend { return backend.journey(for: id, publicOnly: true) }
        return environment.myMapArchive.publicBubbleCatalog.first { $0.id == id }
            ?? environment.myMapArchive.legacyJourneyCatalog.first { $0.id == id }
            ?? PreviewData.journey(for: id)
    }

    var isUserScope: Bool {
        if case .user = scope {
            return true
        }
        return false
    }

    var scopedUser: User? {
        if case let .user(user) = scope {
            return user
        }
        return nil
    }

    /// GPS can stop while another tab is visible. Never turn that old cache
    /// into current publication evidence. Use the raw service reading (not the
    /// jitter-filtered map coordinate), with the existing five-minute window
    /// that tolerates a stationary device without accepting yesterday's fix.
    var publishableLiveLocation: CLLocation? {
        MapStartupLocation.usable(environment.location.location.value)
    }

    func publishLocation(for _: MapTalkPublishDestination) -> CLLocation? {
        publishableLiveLocation
    }

    /// Opening the composer retries Maps even if the person has not moved
    /// since an earlier network failure. It never changes the map or GPS fix.
    func refreshNearbyPlaces() {
        guard isMapActive, let location = publishableLiveLocation else { return }
        nearbyPlaceRefresh.send(location.coordinate)
    }

    func postPublicationLocation(for selection: MapTalkPostLocationSelection) -> CLLocation? {
        postLocationLibrary.location(for: selection, currentLocation: publishableLiveLocation)
    }

    func region(for real: RealPost) -> MKCoordinateRegion {
        regionAround(
            coordinate: real.center,
            radiusMeters: real.radiusMeters,
            minimumRadius: 3_500
        )
    }

    func focus(on real: RealPost) {
        cancelPendingLocationFocus()
        region = region(for: real)
    }

    func region(for rated: RatedPOI) -> MKCoordinateRegion {
        regionAround(
            coordinate: rated.poi.coordinate,
            radiusMeters: 650,
            minimumRadius: 1_800
        )
    }

    func focus(on rated: RatedPOI) {
        cancelPendingLocationFocus()
        region = region(for: rated)
    }

    func region(for journey: JourneyPost) -> MKCoordinateRegion {
        regionAround(
            coordinate: journey.coordinate,
            radiusMeters: 2_200,
            minimumRadius: 2_200
        )
    }

    func focus(on journey: JourneyPost) {
        cancelPendingLocationFocus()
        region = region(for: journey)
    }

    /// The POI's content belongs to a check-in, rather than becoming a second
    /// standalone landmark. Selecting an existing landmark therefore adds one
    /// new check-in to that POI; it never creates a duplicate pin.
    @discardableResult
    func publishPlace(
        _ draft: MapTalkPlaceDraft,
        at location: CLLocation,
        audience: MapPublishAudience,
        checkInID: UUID = UUID()
    ) -> RatedPOI? {
        if let saved = environment.myMapArchive.privatePOIs.first(where: {
            $0.checkIns.contains { $0.id == checkInID }
        }) { return saved }
        let hasMedia = draft.media != nil
        let newCheckIn = RatedPOI.CheckIn(
            id: checkInID,
            userId: environment.myMapArchive.currentUserID,
            endorsement: nil,
            media: draft.media.map { [$0] } ?? [],
            tag: hasMedia ? .explore : nil,
            ownerOnly: audience == .privateMyMap
        )

        let privatePlace: RatedPOI
        let publicPlace: RatedPOI?
        switch draft.target {
        case let .existing(existing):
            guard POISelectionPolicy.canPublish(at: existing.poi.coordinate,
                kind: existing.poi.directoryKind, from: location) else {
                return nil
            }

            privatePlace = appending(newCheckIn, to: existing)
            publicPlace = audience == .livePublic
                ? appending(
                    newCheckIn,
                    to: publicPOI(withID: existing.id)
                        ?? emptyPublicPOI(for: existing.poi)
                )
                : nil

        case let .new(name, category):
            let poi = POI(
                id: UUID(),
                name: name,
                coordinate: location.coordinate,
                category: category
            )
            let created = RatedPOI(
                poi: poi,
                highlight: nil,
                secondary: "Added by you",
                media: [],
                checkIns: [newCheckIn],
                comments: [],
                endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
                tags: hasMedia ? [.init(tag: .explore, count: 1)] : [],
                isFavoritedByCurrentUser: true,
                favoritesCount: 1
            )
            privatePlace = created
            publicPlace = audience == .livePublic
                ? RatedPOI(
                    poi: poi,
                    highlight: nil,
                    secondary: nil,
                    media: [],
                    checkIns: [newCheckIn],
                    comments: [],
                    endorsements: .init(
                        hype: 0,
                        solid: 0,
                        meh: 0,
                        questionable: 0
                    ),
                    tags: hasMedia ? [.init(tag: .explore, count: 1)] : [],
                    isFavoritedByCurrentUser: false,
                    favoritesCount: 0
                )
                : nil
        }

        environment.myMapArchive.rememberDemoCheckInOrigin(checkInID, coordinate: location.coordinate)
        return environment.myMapArchive.savePOI(
            privatePlace,
            publicVersion: publicPlace,
            audience: audience
        )
    }

    @discardableResult
    func publishReel(
        _ draft: MapTalkReelDraft,
        at location: CLLocation,
        audience: MapPublishAudience
    ) -> RealPost? {
        let now = Date.now
        let bubble = draft.bubbleSource.flatMap {
            makeBubbleSnapshot(
                from: $0,
                at: location.coordinate,
                createdAt: now,
                audience: audience
            )
        }
        guard draft.bubbleSource == nil || bubble != nil else { return nil }

        let reel = RealPost(
            id: UUID(),
            userId: environment.myMapArchive.currentUserID,
            center: location.coordinate,
            radiusMeters: 220,
            message: draft.text.isEmpty ? nil : draft.text,
            // The composer already caps selection at nine. Keep the model
            // boundary defensive so future callers cannot create an
            // unexpectedly heavy map Reel.
            attachments: Array(draft.attachments.prefix(9)),
            capsuleId: bubble?.id,
            likes: [],
            comments: [],
            visibility: audience == .livePublic ? .publicAll : .privateOnly,
            createdAt: now,
            expiresAt: now.addingTimeInterval(StoryReadKeys.freshWindow),
            locationName: PostLocationPolicy.normalizedName(draft.location?.locationName),
            locationID: draft.location?.locationID
        )

        if let bubble {
            environment.myMapArchive.saveBubble(bubble, audience: audience)
        }
        return environment.myMapArchive.saveReel(reel, audience: audience)
    }

    /// A Folder is a private editing tool; a Bubble attached to a Reel is a
    /// frozen publication snapshot. Copying the selected memories here keeps a
    /// later Folder rename, edit, or deletion from changing an existing Reel.
    private func makeBubbleSnapshot(
        from source: MapTalkReelBubbleSource,
        at coordinate: CLLocationCoordinate2D,
        createdAt: Date,
        audience: MapPublishAudience
    ) -> JourneyPost? {
        let archive = environment.myMapArchive
        let references: [JourneyFolder.MemberReference]
        let title: String

        switch source {
        case let .memories(selectedReferences):
            references = unique(selectedReferences)
            title = "Bubble"

        case let .folder(folderID):
            guard let folder = archive.journeyFolders.first(where: {
                $0.id == folderID && $0.userId == archive.currentUserID
            }) else {
                return nil
            }
            references = unique(folder.memberReferences)
            title = folder.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Bubble"
                : folder.title

        }

        var reels: [RealPost] = []
        var places: [RatedPOI] = []
        for reference in references {
            switch reference {
            case let .reel(id):
                guard var reel = archive.privateReels.first(where: {
                    $0.id == id && $0.userId == archive.currentUserID
                }) else { continue }
                // V1 Bubbles do not recursively publish another attached
                // Bubble. The selected Reel itself remains intact in MyMap.
                reel.capsuleId = nil
                reel.likes = []
                reel.comments = []
                reel.visibility = audience == .livePublic ? .publicAll : .privateOnly
                reels.append(reel)

            case let .poi(id):
                guard let place = archive.privatePOIs.first(where: { $0.id == id }),
                      let personalPlace = personalBubbleProjection(of: place) else {
                    continue
                }
                places.append(personalPlace)
            }
        }

        guard reels.isEmpty == false || places.isEmpty == false else { return nil }
        return JourneyPost(
            id: UUID(),
            userId: archive.currentUserID,
            title: title,
            content: "",
            coordinate: coordinate,
            createdAt: createdAt,
            orderedMemberReferences: references,
            reels: reels,
            pois: places,
            likes: [],
            comments: []
        )
    }

    private func personalBubbleProjection(of rated: RatedPOI) -> RatedPOI? {
        let personalVisits = rated.checkIns.filter {
            $0.userId == environment.myMapArchive.currentUserID
        }
        guard personalVisits.isEmpty == false else { return nil }

        var result = rated
        result.media = []
        result.checkIns = personalVisits
        result.comments = []
        result.endorsements = .init(hype: 0, solid: 0, meh: 0, questionable: 0)
        result.tags = personalTagStats(from: personalVisits)
        result.favoritesCount = 0
        return result
    }

    private func personalTagStats(
        from visits: [RatedPOI.CheckIn]
    ) -> [RatedPOI.TagStat] {
        let counts = visits.reduce(into: [VisitTag: Int]()) { result, visit in
            guard let tag = visit.tag else { return }
            result[tag, default: 0] += 1
        }
        return counts
            .sorted { $0.value > $1.value }
            .map { .init(tag: $0.key, count: $0.value) }
    }

    private func unique(
        _ references: [JourneyFolder.MemberReference]
    ) -> [JourneyFolder.MemberReference] {
        references.reduce(into: []) { result, reference in
            if result.contains(reference) == false {
                result.append(reference)
            }
        }
    }

    private func bindMapActivity() {
        environment.location.authorization
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                self?.locationAuthorization = status
                if status == .denied || status == .restricted {
                    self?.shouldCenterWhenLocationArrives = false
                }
            }
            .store(in: &mapActivityCancellables)

        // `location` is a CurrentValueSubject. Keep direct subscriptions so
        // every branch receives its current value; `share()` would not replay
        // that value to subscribers attached after the first sink connects.
        let locationStream = environment.location.location

        locationStream
            .receive(on: DispatchQueue.main)
            .sink { [weak self] location in
                guard let self, isMapActive else { return }
                // Stationary GPS noise should not rebuild the whole map. The
                // composer still receives precise changes, and publishing reads
                // the raw sample rather than this display-only coordinate.
                if isPublishingLocationActive { objectWillChange.send() }
                liveLocation = location
                let coordinate = MapStartupLocation.usable(location)?.coordinate
                if let coordinate {
                    if userCoordinate.map({ $0.distance(to: coordinate) >= 10 }) ?? true {
                        userCoordinate = coordinate
                    }
                } else if userCoordinate != nil {
                    userCoordinate = nil
                }
                if shouldApplyInitialLocation, let location = MapStartupLocation.usable(location) {
                    shouldApplyInitialLocation = false
                    region = MapStartupLocation.region(around: location.coordinate)
                } else if shouldCenterWhenLocationArrives, let location = MapStartupLocation.usable(location) {
                    shouldCenterWhenLocationArrives = false
                    centerRegion(on: location.coordinate)
                }
            }
            .store(in: &mapActivityCancellables)

        locationStream
            .compactMap { $0?.coordinate }
            .removeDuplicates { previous, next in
                previous.distance(to: next) < 25
            }
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .map { [environment] coordinate in
                environment.poiRepo.near(coordinate)
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pois in
                guard let self, isMapActive, nearbySocialPOIs != pois else { return }
                nearbySocialPOIs = pois
            }
            .store(in: &mapActivityCancellables)

        mapSearchRegion
            .map { [environment] region in
                environment.poiRepo.near(region.center)
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pois in
                guard let self, isMapActive else { return }
                repositoryPOIs = pois
                rebuildMapRenderContent()
            }
            .store(in: &mapActivityCancellables)

        mapSearchRegion
            .map { [environment] region in
                environment.realRepo.active(in: Self.mapRect(for: region))
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reals in
                guard let self, isMapActive else { return }
                repositoryMapReels = reals
                rebuildMapRenderContent()
            }
            .store(in: &mapActivityCancellables)

        locationStream
            .compactMap { $0?.coordinate }
            .removeDuplicates { previous, next in
                previous.distance(to: next) < 10
            }
            .merge(with: nearbyPlaceRefresh)
            .handleEvents(receiveOutput: { [weak self] _ in
                self?.isLoadingNearbyPlaces = true
                self?.nearbyPlaceIssue = nil
            })
            .debounce(for: .milliseconds(350), scheduler: DispatchQueue.main)
            .map { [environment] coordinate in
                environment.nearbyPOIRepo.nearResult(coordinate)
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] result in
                guard let self, isMapActive else { return }
                nearbyDirectoryPOIs = result.places
                nearbyPlaceIssue = result.issue
                isLoadingNearbyPlaces = false
            }
            .store(in: &mapActivityCancellables)
    }

    private func bind() {
        bindMapActivity()

        // One atomic snapshot after archive writes, including the initial local
        // cache. Never rebuild grouping/coverage from a body or GPS callback.
        environment.myMapArchive.privateSnapshots
            .sink { [weak self] snapshot in
                guard let self else { return }
                if postLocationCache.update(ownPosts: snapshot.reels, visitedPlaces: snapshot.pois,
                                            currentUserID: environment.myMapArchive.currentUserID) {
                    postLocationLibrary = postLocationCache.library
                } else {
                    // POI metadata may still change without changing Post areas.
                    objectWillChange.send()
                }
            }
            .store(in: &cancellables)

        environment.myMapArchive.$publicPOIOverlays
            .receive(on: DispatchQueue.main)
            .sink { [weak self] overlays in
                guard let self else { return }
                publishedPOIOverlays = overlays
                rebuildActiveFeed(asOf: .now)
            }
            .store(in: &cancellables)

        environment.myMapArchive.$publicReelOverlays
            .receive(on: DispatchQueue.main)
            .sink { [weak self] overlays in
                guard let self else { return }
                publishedReelOverlays = overlays
                rebuildActiveFeed(asOf: .now)
            }
            .store(in: &cancellables)

        environment.activePOIRepo
            .active(in: nil)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] places in
                guard let self else { return }
                repositoryActivePOIs = places
                rebuildActiveFeed(asOf: .now)
            }
            .store(in: &cancellables)

        environment.realRepo
            .active(in: nil)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reals in
                guard let self else { return }
                self.repositoryActiveReels = reals
                self.rebuildActiveFeed(asOf: .now)
            }
            .store(in: &cancellables)

        searchMap(in: region)
    }

    private func loadUserScope(for user: User, updateRegion: Bool = true) {
        if let backend = environment.backend {
            let revision = backend.publicContentRevision
            var receivedFirstSnapshot = false
            let apply: (BackendStore.Snapshot) -> Void = { [weak self] content in
                guard let self, !Task.isCancelled, backend.isActive,
                      revision == backend.publicContentRevision else { return }
                repositoryPOIs = content.pois
                repositoryMapReels = content.reels
                repositoryActiveReels = content.reels
                rebuildMapRenderContent()
                activeFeedPOIs = content.pois
                activeFeedReels = content.reels
                activityPOIs = content.pois
                activityReels = content.reels
                activeFeedItems = MapStoryFeed.items(reals: content.reels, ratedPOIs: content.pois,
                    onlyRecentPOIStories: false, userProvider: self.user(for:), now: .now)
                if updateRegion, !receivedFirstSnapshot, let contentRegion = UserMapViewModel.region(forCoordinates:
                    content.pois.map { $0.poi.coordinate } + content.reels.map(\.center)) {
                    region = contentRegion
                }
                // Media arriving later must not pull the camera away
                // after the person has already started exploring.
                receivedFirstSnapshot = true
            }
            if updateRegion, user.id == backend.user.id {
                // Profile already displays this verified public snapshot. Reuse it
                // before the first map frame, rather than waiting for the same
                // profile's network read. Never seed from the private archive.
                let cached = backend.ownPublicSnapshots.value
                if !cached.pois.isEmpty || !cached.reels.isEmpty { apply(cached) }
            }
            Task {
                do {
                    let content = try await backend.loadProfile(userID: user.id, onUpdate: apply)
                    apply(content)
                } catch {
                    if backend.isActive, !(error is CancellationError) { backend.issue = error.localizedDescription }
                }
            }
            return
        }
        let snapshot = UserMapViewModel(
            environment: environment,
            context: .profileContext(for: user)
        )
        repositoryPOIs = snapshot.footprints.map(\.ratedPOI)
        repositoryMapReels = snapshot.reels
        repositoryActiveReels = snapshot.reels
        rebuildMapRenderContent()
        activeFeedPOIs = repositoryPOIs
        activeFeedReels = repositoryActiveReels
        activityPOIs = repositoryPOIs
        activityReels = repositoryActiveReels
        activeFeedItems = MapStoryFeed.items(
            reals: repositoryActiveReels,
            ratedPOIs: repositoryPOIs,
            onlyRecentPOIStories: false,
            userProvider: user(for:),
            now: .now
        )
        userCoordinate = nil
        liveLocation = nil
        region = snapshot.mapRegion
    }

    private func rebuildMapRenderContent(asOf now: Date = .now) {
        freshnessDate = now
        let places = mergePOIs(
            preferred: publishedPOIOverlays,
            fallback: isUserScope ? repositoryPOIs : uneditedPublicSeeds(repositoryPOIs)
        )
        // receive(on:) may still deliver a pre-withdrawal publisher snapshot.
        // Never let that queued snapshot put a withdrawn record back on screen.
        ratedPOIs = places.compactMap { removingUnavailableMapVisits(from: $0) }
        reals = merge(publishedReelOverlays, with: repositoryMapReels)
            .filter { !unavailableMapMemoryIDs.contains($0.id) }
            .filter { isUserScope || StoryReadKeys.isActive($0, asOf: now) }

        guard case .global = scope else { return }
        // A place is either active or quiet, never both. Keep full public visit
        // history in the card; only its presentation changes when it ages out.
        let historySources = mergePOIs(preferred: ratedPOIs, fallback: uneditedPublicSeeds(repositoryActivePOIs))
        let publicHistory = BackendStore.removingMemories(unavailableMapMemoryIDs, from: historySources)
        let retainedIDs = Set(activeFeedPOIs.filter { hasRecentVisit($0, asOf: now) }.map(\.id))
        let canonicalFootprints = publicHistory.compactMap { place -> MapTalkFriendFootprint? in
            guard !retainedIDs.contains(place.id) else { return nil }
            return MapTalkFriendFootprint.history(for: place, asOf: now)
        }
        let sourceIDs = Set(publicHistory.map(\.id))
        friendFootprints = canonicalFootprints + previewFootprints.filter {
            !sourceIDs.contains($0.ratedPOI.id) && !retainedIDs.contains($0.ratedPOI.id)
        }
        scheduleNextActiveFeedExpiry(from: activeFeedItems, asOf: now)
    }

    /// Builds one feed snapshot for a deliberate source/lifecycle event.
    /// SwiftUI body recomputation (including a tap) only reads this snapshot,
    /// so wall-clock filtering can no longer make an item disappear mid-tap.
    private func rebuildActiveFeed(asOf now: Date) {
        guard case .global = scope else { return }

        activeFeedExpiryWorkItem?.cancel()
        rebuildFriendStoryRecords(asOf: now)

        let mergedPlaces = mergePOIs(
            preferred: publishedPOIOverlays,
            fallback: uneditedPublicSeeds(repositoryActivePOIs)
        )
        let feedPOIs = withdrawnPublicMemoryIDs.isEmpty ? mergedPlaces : BackendStore.removingMemories(withdrawnPublicMemoryIDs, from: mergedPlaces)
        let allFeedReels = merge(publishedReelOverlays, with: repositoryActiveReels)
            .filter { !withdrawnPublicMemoryIDs.contains($0.id) }
        activityPOIs = feedPOIs
        activityReels = allFeedReels
        let feedReels = allFeedReels
            .filter { StoryReadKeys.isActive($0, asOf: now) }
        var items = MapStoryFeed.items(
            reals: feedReels,
            ratedPOIs: feedPOIs,
            onlyRecentPOIStories: true,
            userProvider: user(for:),
            now: now
        )
        if let retainedActiveFeedItemID,
           items.contains(where: { $0.id == retainedActiveFeedItemID }) == false,
           let retained = activeFeedItems.first(where: { $0.id == retainedActiveFeedItemID }) {
            items.append(retained)
            items.sort { $0.timestamp > $1.timestamp }
        }

        activeFeedItems = items
        activeFeedReels = items.compactMap { item in
            guard case let .real(real) = item.source else { return nil }
            return real
        }
        activeFeedPOIs = items.compactMap { item in
            guard case let .poi(group) = item.source else { return nil }
            return group.ratedPOI
        }

        rebuildMapRenderContent(asOf: now)
    }

    private func rebuildFriendStoryRecords(asOf now: Date) {
        guard case .global = scope, let records = repositoryStoryRecords else { return }
        friendStoryRecords = records.filter { record in
            let publishedAt = record.publishedAt ?? record.createdAt
            return !withdrawnPublicMemoryIDs.contains(record.id)
                && record.visibility == "public"
                && (record.moderationStatus == nil || record.moderationStatus == "approved")
                && publishedAt.addingTimeInterval(StoryReadKeys.freshWindow) > now
        }
    }

    private func scheduleNextActiveFeedExpiry(
        from items: [RealStoriesRow.StoryItem],
        asOf now: Date
    ) {
        activeFeedExpiryWorkItem?.cancel()
        nextActiveFeedExpiryDate = nil
        // Map-only content also needs to age out without another camera move
        // or network request. Include every visit, not just each person's latest.
        let mapExpiryDates = (repositoryMapReels + publishedReelOverlays).map { StoryReadKeys.expiresAt(for: $0) }
            + ratedPOIs.flatMap { $0.checkIns.map { StoryReadKeys.expiresAt(forActivityAt: $0.activityDate) } }
        // A place/person rail group only carries its latest visit timestamp.
        // Every individual story slice must still expire on time, including
        // older visits at a place outside the currently loaded map viewport.
        let storyExpiryDates = activityPOIs.flatMap { place in
            place.checkIns.map { StoryReadKeys.expiresAt(forActivityAt: $0.activityDate) }
        } + (friendStoryRecords ?? []).map {
            StoryReadKeys.expiresAt(forActivityAt: $0.publishedAt ?? $0.createdAt)
        }
        let expiryDates = (items.flatMap { item -> [Date] in
            switch item.source {
            case let .real(real):
                return [StoryReadKeys.expiresAt(for: real)]
            case let .poi(group):
                return group.sharers.map {
                    StoryReadKeys.expiresAt(forActivityAt: $0.timestamp)
                }
            case .journey:
                return []
            }
        } + mapExpiryDates + storyExpiryDates)
        .filter { $0 > now }

        guard let nextExpiry = expiryDates.min() else { return }
        nextActiveFeedExpiryDate = nextExpiry
        let delay = max(0.05, nextExpiry.timeIntervalSince(now) + 0.01)
        let workItem = DispatchWorkItem { [weak self] in
            self?.rebuildActiveFeed(asOf: .now)
        }
        activeFeedExpiryWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + delay,
            execute: workItem
        )
    }

    /// POI selection is intentionally proximity-based, not map-visible based.
    /// Map browsing might be on another continent; the nearby radius is always
    /// measured against the device reading used to publish. The returned
    /// choices retain where each landmark came from so the picker can add
    /// useful social context without duplicating one POI into several lists.
    func nearbyPlaceOptions(
        near location: CLLocation,
        withinMeters radius: CLLocationDistance? = nil,
        matching additionalDirectoryPlaces: [RatedPOI] = []
    ) -> [MapTalkNearbyPlaceOption] {
        // A named search adds candidates to the same provenance-aware path;
        // it never bypasses distance checks or promotes private history.
        func canonicalized(_ place: RatedPOI, fromDirectory: Bool = false) -> RatedPOI {
            guard let canonical = environment.backend?.canonicalPlaceForSelection(place.poi, fromDirectory: fromDirectory) else {
                return place
            }
            return RatedPOI(
                poi: canonical,
                highlight: place.highlight, secondary: place.secondary, media: place.media,
                checkIns: place.checkIns, comments: place.comments, endorsements: place.endorsements,
                tags: place.tags, isFavoritedByCurrentUser: place.isFavoritedByCurrentUser,
                favoritesCount: place.favoritesCount
            )
        }
        let directoryPlaces = (additionalDirectoryPlaces + nearbyDirectoryPOIs).map {
            canonicalized($0, fromDirectory: true)
        }
        // Resolve aliases before merging, so an archived Apple ID and its
        // server ID retain one row and the same personal/public provenance.
        let archivedPlaces = environment.myMapArchive.privatePOIs.map { canonicalized($0) }
        let directoryIDs = Set(directoryPlaces.map(\.id))
        let archivedIDs = Set(archivedPlaces.map(\.id))
        let currentUserID = environment.myMapArchive.currentUserID
        let friends = environment.backend == nil ? PreviewData.sampleFriends : []
        let friendDirectory = friends.reduce(into: [UUID: User]()) {
            $0[$1.id] = $1
        }

        // Keep public social history separate from MyMap so a private check-in
        // can never be presented as friend activity.
        var publicSocialCandidates: [UUID: RatedPOI] = [:]
        for source in uneditedPublicSeeds(nearbySocialPOIs + repositoryActivePOIs) {
            let place = canonicalized(source)
            if let existing = publicSocialCandidates[place.id] {
                publicSocialCandidates[place.id] = mergedPOI(
                    publicVersion: existing,
                    archivedVersion: place
                )
            } else {
                publicSocialCandidates[place.id] = place
            }
        }
        for source in publishedPOIOverlays {
            let overlay = canonicalized(source)
            if let existing = publicSocialCandidates[overlay.id] {
                publicSocialCandidates[overlay.id] = mergedPOI(
                    publicVersion: overlay,
                    archivedVersion: existing
                )
            } else {
                publicSocialCandidates[overlay.id] = overlay
            }
        }

        // Apple directory results and social POIs share one canonical list.
        // A reducer is intentional here: Dictionary(uniqueKeysWithValues:)
        // would crash if any provider ever returned a duplicate canonical ID.
        var publicCandidates: [UUID: RatedPOI] = [:]
        for place in directoryPlaces {
            if let existing = publicCandidates[place.id] {
                publicCandidates[place.id] = mergedPOI(
                    publicVersion: existing,
                    archivedVersion: place
                )
            } else {
                publicCandidates[place.id] = place
            }
        }
        for socialPlace in publicSocialCandidates.values {
            if let existing = publicCandidates[socialPlace.id] {
                publicCandidates[socialPlace.id] = mergedPOI(
                    publicVersion: socialPlace,
                    archivedVersion: existing
                )
            } else {
                publicCandidates[socialPlace.id] = socialPlace
            }
        }

        var candidates = publicCandidates

        for archived in archivedPlaces {
            if let publicVersion = candidates[archived.id] {
                candidates[archived.id] = mergedPOI(
                    publicVersion: publicVersion,
                    archivedVersion: archived
                )
            } else {
                candidates[archived.id] = archived
            }
        }

        let options = candidates.values
            .compactMap { rated -> MapTalkNearbyPlaceOption? in
                let candidate = CLLocation(
                    latitude: rated.poi.coordinate.latitude,
                    longitude: rated.poi.coordinate.longitude
                )
                let allowedRadius = radius ?? POISelectionPolicy.recommendationRadius(
                    hasOwnCheckIns: rated.checkIns.contains { $0.userId == currentUserID })
                guard POISelectionPolicy.distance(from: location.coordinate, to: rated.poi.coordinate)
                    <= allowedRadius else { return nil }
                let distance = candidate.distance(from: location)

                // Social proof is derived only from publicly visible source
                // data. Never infer it from the merged private MyMap copy.
                let publicCheckIns = publicSocialCandidates[rated.id]?.checkIns ?? []
                let publicVisitorCount = Set(publicCheckIns.map(\.userId)).count
                var seenOwnCheckInIDs = Set<UUID>()
                let ownCheckIns = rated.checkIns
                    .filter { $0.userId == currentUserID }
                    .sorted {
                        if $0.activityDate != $1.activityDate { return $0.activityDate > $1.activityDate }
                        return $0.id.uuidString < $1.id.uuidString
                    }
                    .filter { seenOwnCheckInIDs.insert($0.id).inserted }
                var seenFriendIDs = Set<UUID>()
                let friends = publicCheckIns
                    .sorted { $0.activityDate > $1.activityDate }
                    .compactMap { checkIn -> User? in
                        guard let friend = friendDirectory[checkIn.userId],
                              seenFriendIDs.insert(friend.id).inserted else {
                            return nil
                        }
                        return friend
                    }

                return MapTalkNearbyPlaceOption(
                    place: rated,
                    distanceMeters: distance,
                    isPublicDirectoryPlace: directoryIDs.contains(rated.id),
                    isInMyMap: archivedIDs.contains(rated.id),
                    friendUsers: friends,
                    publicVisitorCount: publicVisitorCount,
                    ownCheckIns: ownCheckIns
                )
            }

        // The directory already bounds its work. A six-row shortlist used to
        // hide valid neighboring venues (especially the seventh or eighth)
        // and discard places 120–150 m away even though publication allows
        // them. Let the list scroll instead of silently removing choices.
        return MapTalkNearbyPlaceOption.ranked(options)
    }

    /// The world map carries other people's history; MyMap carries the
    /// current person's history. When the same POI exists in both sources,
    /// retain the public landmark's metadata while unioning check-ins by ID so
    /// a second private attachment never overwrites the first one.
    private func mergedPOI(
        publicVersion: RatedPOI,
        archivedVersion: RatedPOI
    ) -> RatedPOI {
        var merged = publicVersion
        let publicCheckInIDs = Set(publicVersion.checkIns.map(\.id))
        let archiveOnlyCheckIns = archivedVersion.checkIns.filter {
            publicCheckInIDs.contains($0.id) == false
        }
        merged.checkIns = archiveOnlyCheckIns + publicVersion.checkIns

        let publicMediaIDs = Set(publicVersion.media.map(\.id))
        merged.media = archivedVersion.media.filter { publicMediaIDs.contains($0.id) == false } + publicVersion.media
        return merged
    }

    /// Returns only data that is already public. `nearbyPlaceOptions`
    /// deliberately merges MyMap history for the picker, so its `place`
    /// cannot be reused as the base of a public projection.
    private func publicPOI(withID id: UUID) -> RatedPOI? {
        let sources = uneditedPublicSeeds([
            nearbyDirectoryPOIs.first { $0.id == id },
            nearbySocialPOIs.first { $0.id == id },
            repositoryPOIs.first { $0.id == id },
            repositoryActivePOIs.first { $0.id == id }
        ].compactMap { $0 }) + environment.myMapArchive.publicPOIOverlays.filter { $0.id == id }

        guard var result = sources.first else { return nil }
        for source in sources.dropFirst() {
            result = mergedPOI(
                publicVersion: source,
                archivedVersion: result
            )
        }
        return result
    }

    private func emptyPublicPOI(for poi: POI) -> RatedPOI {
        RatedPOI(
            poi: poi,
            highlight: nil,
            secondary: "Added by you",
            media: [],
            checkIns: [],
            comments: [],
            endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
            tags: [],
            isFavoritedByCurrentUser: false,
            favoritesCount: 0
        )
    }

    private func appending(
        _ checkIn: RatedPOI.CheckIn,
        to place: RatedPOI
    ) -> RatedPOI {
        var updated = place
        updated.checkIns.insert(checkIn, at: 0)

        switch checkIn.endorsement {
        case .hype:
            updated.endorsements.hype += 1
        case .solid:
            updated.endorsements.solid += 1
        case .meh:
            updated.endorsements.meh += 1
        case .questionable:
            updated.endorsements.questionable += 1
        case nil:
            break
        }

        if let tag = checkIn.tag {
            if let tagIndex = updated.tags.firstIndex(where: { $0.tag == tag }) {
                updated.tags[tagIndex].count += 1
            } else {
                updated.tags.append(.init(tag: tag, count: 1))
            }
        }
        return updated
    }

    private func merge<Item: Identifiable>(_ local: [Item], with repository: [Item]) -> [Item]
    where Item.ID: Hashable {
        let localIDs = Set(local.map(\.id))
        return local + repository.filter { localIDs.contains($0.id) == false }
    }

    /// The same canonical place can arrive from the active server stream and
    /// an optimistic local publish. Keep one place while unioning check-ins;
    /// whole-object replacement would drop another person's active visit.
    private func uneditedPublicSeeds(_ places: [RatedPOI]) -> [RatedPOI] {
        guard !environment.myMapArchive.demoEditedVisitIDs.isEmpty else { return places }
        return places.map { environment.myMapArchive.excludingEditedDemoSeeds($0) }
    }

    private func mergePOIs(
        preferred: [RatedPOI],
        fallback: [RatedPOI]
    ) -> [RatedPOI] {
        var result = fallback
        for place in preferred.reversed() {
            if let index = result.firstIndex(where: { $0.id == place.id }) {
                result[index] = mergedPOI(
                    publicVersion: place,
                    archivedVersion: result[index]
                )
            } else {
                result.insert(place, at: 0)
            }
        }
        return result
    }

    private static func mapRect(for region: MKCoordinateRegion) -> MKMapRect {
        if region.span.latitudeDelta >= 180 || region.span.longitudeDelta >= 360 {
            return .world
        }

        let halfLatitude = region.span.latitudeDelta / 2
        let halfLongitude = region.span.longitudeDelta / 2
        let west = region.center.longitude - halfLongitude
        let east = region.center.longitude + halfLongitude
        if west < -180 || east > 180 {
            return .world
        }
        let mercatorLatitudeLimit = 85.051_128_78
        let northWest = MKMapPoint(
            CLLocationCoordinate2D(
                latitude: min(mercatorLatitudeLimit, region.center.latitude + halfLatitude),
                longitude: west
            )
        )
        let southEast = MKMapPoint(
            CLLocationCoordinate2D(
                latitude: max(-mercatorLatitudeLimit, region.center.latitude - halfLatitude),
                longitude: east
            )
        )
        return MKMapRect(
            x: min(northWest.x, southEast.x),
            y: min(northWest.y, southEast.y),
            width: abs(southEast.x - northWest.x),
            height: abs(southEast.y - northWest.y)
        )
    }

    private func regionAround(
        coordinate: CLLocationCoordinate2D,
        radiusMeters: CLLocationDistance,
        minimumRadius: CLLocationDistance = 200
    ) -> MKCoordinateRegion {
        let clampedRadius = max(radiusMeters, minimumRadius)
        return MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: clampedRadius * 2,
            longitudinalMeters: clampedRadius * 2
        )
    }
}
