import Combine
import MapKit

@MainActor
final class UserMapViewModel: ObservableObject {
    enum DataScope {
        case privateArchive
        case publishedProfile
    }

    enum Context: Equatable, Identifiable {
        case me
        case friend(User)

        var id: UUID {
            user.id
        }

        var user: User {
            switch self {
            case .me:
                return PreviewData.currentUser
            case let .friend(user):
                return user
            }
        }

        var isCurrentUser: Bool {
            if case .me = self { return true }
            return false
        }

    }

    struct Identity {
        let user: User
        let isCurrentUser: Bool

        var displayName: String { user.handle }
        var subtitle: String {
            isCurrentUser ? "Live map journal" : "Shared map journal"
        }
    }

    struct Summary {
        let footprintCount: Int
        let reelCount: Int
        let categoryCount: Int

        static let empty = Summary(footprintCount: 0, reelCount: 0, categoryCount: 0)
    }

    struct Persona {
        let baseCity: String
        let bio: String
        let mood: String
        let interests: [VisitTag]
    }

    struct Footprint: Identifiable {
        let ratedPOI: RatedPOI
        let visits: [RatedPOI.CheckIn]

        var id: UUID { ratedPOI.id }
        var name: String { ratedPOI.poi.name }
        var category: POICategory { ratedPOI.poi.category }
        var coordinate: CLLocationCoordinate2D { ratedPOI.poi.coordinate }
        var latestVisit: Date? { visits.map(\.activityDate).max() }
        var totalVisits: Int {
            Dictionary(grouping: visits, by: \.userId).values.reduce(0) { count, visits in
                count + Set(visits.map {
                    POIVisitDay.key(for: $0, coordinate: coordinate)
                }).count
            }
        }
    }

    struct MapPin: Identifiable {
        let id: UUID
        let coordinate: CLLocationCoordinate2D
        let category: POICategory
        let visitCount: Int
    }

    @Published private(set) var identity: Identity
    @Published private(set) var summary: Summary = .empty
    @Published private(set) var persona: Persona = Persona(
        baseCity: "Seattle, WA",
        bio: "",
        mood: "",
        interests: []
    )
    @Published private(set) var footprints: [Footprint] = []
    @Published private(set) var reels: [RealPost] = []
    /// Legacy social Journey posts used by the existing public-style capsule.
    /// They are not root-level MyMap records.
    @Published private(set) var journeyCatalog: [JourneyPost] = []
    /// Private, editable organizers. Unlike `JourneyPost`, these never appear
    /// in a public feed or as a pin on the root map.
    @Published private(set) var journeyFolders: [JourneyFolder] = []
    @Published private(set) var mapRegion: MKCoordinateRegion = UserMapViewModel.defaultRegion
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLoadFailure = false
    @Published private(set) var pendingPublications: [UUID: PendingPublicationStatus] = [:]
    @Published var issue: String?

    var deletesPublishedPosts: Bool { environment.backend != nil }

    var canEditJourneyFolders: Bool {
        context.isCurrentUser && dataScope == .privateArchive
    }

    var mapPins: [MapPin] {
        footprints.map { footprint in
            MapPin(
                id: footprint.id,
                coordinate: footprint.coordinate,
                category: footprint.category,
                visitCount: footprint.totalVisits
            )
        }
    }

    let environment: AppEnvironment
    private let context: Context
    private let dataScope: DataScope
    private var archiveCancellables = Set<AnyCancellable>()
    private var emptyMapLocationCancellable: AnyCancellable?
    private var isWaitingForInitialEmptyMapLocation = true
    private var pendingRemovals = Set<JourneyFolder.MemberReference>()

    init(
        environment: AppEnvironment,
        context: Context = .me,
        dataScope: DataScope = .publishedProfile
    ) {
        self.environment = environment
        let resolvedContext: Context = if environment.backend != nil,
            context.isCurrentUser || context.user.id == environment.currentUser.id {
            .me
        } else {
            context
        }
        self.context = resolvedContext
        self.dataScope = dataScope
        self.identity = Identity(
            user: resolvedContext.isCurrentUser ? environment.currentUser : resolvedContext.user,
            isCurrentUser: resolvedContext.isCurrentUser
        )
        if usesCurrentLocationForEmptyMap {
            mapRegion = MapStartupLocation.worldRegion
        }
        if usesSharedPrivateArchive {
            bindPrivateArchive()
        } else if let backend = environment.backend {
            if resolvedContext.isCurrentUser {
                bindPublishedProfile(backend)
            } else {
                applyPublishedProfile(pois: [], reels: [])
            }
        } else {
            loadSnapshot()
        }
        if resolvedContext.isCurrentUser, let backend = environment.backend {
            backend.$pendingPublications
                .removeDuplicates()
                .sink { [weak self] in self?.pendingPublications = $0 }
                .store(in: &archiveCancellables)
            backend.$user
                .sink { [weak self] user in
                    self?.identity = Identity(user: user, isCurrentUser: true)
                }
                .store(in: &archiveCancellables)
        }
    }

    func refresh() {
        if environment.backend != nil {
            Task { await refreshFromBackend() }
            return
        }
        if usesSharedPrivateArchive {
            applyPrivateArchive(
                pois: environment.myMapArchive.privatePOIs,
                reels: environment.myMapArchive.privateReels,
                bubbles: environment.myMapArchive.privateBubbleCatalog,
                folders: environment.myMapArchive.journeyFolders
            )
        } else {
            loadSnapshot()
        }
    }

    func refreshFromBackend(force: Bool = true) async {
        guard let backend = environment.backend, isRefreshing == false else { return }
        isRefreshing = true
        issue = nil
        defer { isRefreshing = false }
        do {
            if context.isCurrentUser {
                if force { try await backend.refresh() }
                else { try await backend.refreshIfNeeded() }
            } else {
                let revision = backend.publicContentRevision
                var receivedFirstSnapshot = false
                let apply: (BackendStore.Snapshot) -> Void = { [weak self] profile in
                    guard let self, !Task.isCancelled, backend.isActive,
                          revision == backend.publicContentRevision else { return }
                    if let refreshedUser = backend.user(for: identity.user.id) {
                        identity = Identity(user: refreshedUser, isCurrentUser: false)
                    }
                    applyPublishedProfile(pois: profile.pois, reels: profile.reels, updateRegion: !receivedFirstSnapshot)
                    receivedFirstSnapshot = true
                }
                let profile = try await backend.loadProfile(userID: identity.user.id, onUpdate: apply)
                apply(profile)
            }
            hasLoadFailure = false
        } catch {
            guard backend.isActive, !(error is CancellationError) else { return }
            hasLoadFailure = true
            issue = error.localizedDescription
        }
    }

    func userProvider(for id: UUID) -> User? {
        if id == identity.user.id { return identity.user }
        return environment.user(for: id)
    }

    private var usesSharedPrivateArchive: Bool {
        context.isCurrentUser && dataScope == .privateArchive
    }

    private var usesCurrentLocationForEmptyMap: Bool {
        usesSharedPrivateArchive && !environment.build.featureFlags.contains(.mock)
    }

    /// A delayed first fix must not undo a person's own map navigation.
    func cancelInitialEmptyMapLocation() {
        isWaitingForInitialEmptyMapLocation = false
        emptyMapLocationCancellable?.cancel()
        emptyMapLocationCancellable = nil
    }

    /// Empty MyMap needs one startup fix, not continuous GPS while browsing
    /// an archive. Wait until the page is visible before asking permission.
    func requestInitialEmptyMapLocationIfNeeded() {
        guard usesCurrentLocationForEmptyMap, isWaitingForInitialEmptyMapLocation,
              footprints.isEmpty, reels.isEmpty else { return }
        centerEmptyMapOnInitialLocationIfAvailable()
        if isWaitingForInitialEmptyMapLocation {
            environment.location.requestWhenInUse()
        }
    }

    private func centerEmptyMapOnInitialLocationIfAvailable() {
        guard isWaitingForInitialEmptyMapLocation else { return }
        if let location = MapStartupLocation.usable(environment.location.location.value) {
            mapRegion = MapStartupLocation.region(around: location.coordinate)
            cancelInitialEmptyMapLocation()
            return
        }
        guard emptyMapLocationCancellable == nil else { return }
        emptyMapLocationCancellable = environment.location.location
            .sink { [weak self] location in
                guard let self,
                      isWaitingForInitialEmptyMapLocation,
                      footprints.isEmpty, reels.isEmpty,
                      let location = MapStartupLocation.usable(location) else { return }
                mapRegion = MapStartupLocation.region(around: location.coordinate)
                cancelInitialEmptyMapLocation()
            }
    }

    private func bindPublishedProfile(_ backend: BackendStore) {
        backend.ownPublicSnapshots
            .sink { [weak self] snapshot in
                self?.applyPublishedProfile(pois: snapshot.pois, reels: snapshot.reels)
            }
            .store(in: &archiveCancellables)
    }

    private func applyPublishedProfile(pois: [RatedPOI], reels: [RealPost], updateRegion: Bool = true) {
        let ownerID = identity.user.id
        footprints = pois.compactMap { rated -> Footprint? in
            let visits = rated.checkIns.filter { $0.userId == ownerID }
            guard visits.isEmpty == false else { return nil }
            var personalPlace = rated
            personalPlace.checkIns = visits
            personalPlace.media = []
            return Footprint(ratedPOI: personalPlace, visits: visits)
        }
        .sorted { ($0.latestVisit ?? .distantPast) > ($1.latestVisit ?? .distantPast) }
        self.reels = reels.filter { $0.userId == ownerID }.sorted { $0.activityDate > $1.activityDate }
        journeyCatalog = self.reels.compactMap { reel in
            reel.capsuleId.flatMap { environment.backend?.journey(for: $0, publicOnly: true) }
        }
        journeyFolders = []
        summary = Summary(
            footprintCount: footprints.count,
            reelCount: self.reels.count,
            categoryCount: Set(footprints.map(\.category)).count
        )
        persona = Persona(baseCity: "", bio: "", mood: "", interests: topTags(from: footprints))
        if updateRegion {
            mapRegion = Self.region(forCoordinates: footprints.map(\.coordinate) + reels.map(\.center)) ?? Self.defaultRegion
        }
    }

    /// MyMap is the private archive's projection, not a second local copy.
    /// Keeping this subscription here means a publish made from MapTalk appears
    /// in MyMap immediately, while friend and public-profile screens retain
    /// their existing static-preview behavior.
    private func bindPrivateArchive() {
        let archive = environment.myMapArchive
        archive.$persistenceIssue
            .compactMap { $0 }
            .sink { [weak self] in self?.issue = $0 }
            .store(in: &archiveCancellables)
        archive.privateSnapshots
        .sink { [weak self] snapshot in
            self?.applyPrivateArchive(
                pois: snapshot.pois,
                reels: snapshot.reels,
                bubbles: snapshot.bubbles,
                folders: snapshot.folders
            )
        }
        .store(in: &archiveCancellables)
    }

    private func loadSnapshot() {
        let user = context.user
        let isSilentLumen = user.handle == "silent.lumen"
        if case .me = context {
            let chengsiFeed = switch dataScope {
            case .privateArchive:
                PreviewData.chengsiPrivateArchive
            case .publishedProfile:
                PreviewData.chengsiPublishedProfile
            }
            loadFeed(chengsiFeed)
            return
        }

        let ratedPOIs = PreviewData.sampleRatedPOIs +
            (isSilentLumen ? PreviewData.silentLumenRatedPOIs(user: user) : [])
        let matchedFootprints: [Footprint] = ratedPOIs.compactMap { rated in
            let visits = rated.checkIns.filter { $0.userId == user.id }
            guard visits.isEmpty == false else { return nil }
            return Footprint(ratedPOI: rated, visits: visits)
        }

        footprints = matchedFootprints
            .sorted { ($0.latestVisit ?? .distantPast) > ($1.latestVisit ?? .distantPast) }

        let personalReals = (
            PreviewData.sampleReals +
            (isSilentLumen ? PreviewData.silentLumenReals(user: user) : [])
        )
            .filter { $0.userId == user.id }
            .sorted { $0.activityDate > $1.activityDate }
        reels = personalReals
        journeyCatalog = []
        journeyFolders = []

        summary = Summary(
            footprintCount: matchedFootprints.count,
            reelCount: personalReals.count,
            categoryCount: Set(matchedFootprints.map { $0.category }).count
        )

        persona = Persona(
            baseCity: "Seattle, WA",
            bio: personaBio(for: user),
            mood: personaMood(for: user),
            interests: topTags(from: matchedFootprints)
        )

        if let region = Self.region(for: matchedFootprints) {
            mapRegion = region
        } else {
            mapRegion = Self.defaultRegion
        }
    }

    private func applyPrivateArchive(
        pois: [RatedPOI],
        reels: [RealPost],
        bubbles: [JourneyPost],
        folders: [JourneyFolder]
    ) {
        let currentUserID = environment.myMapArchive.currentUserID
        let matchedFootprints = pois.compactMap { rated -> Footprint? in
            let personalVisits = rated.checkIns.filter { $0.userId == currentUserID }
            guard personalVisits.isEmpty == false else { return nil }

            // A POI can be shared publicly, but MyMap must never turn other
            // people's visits, media, or activity into the owner's history.
            // Keep the shared landmark metadata and project only this person's
            // check-ins into the private timeline.
            var personalPOI = rated
            personalPOI.checkIns = personalVisits
            personalPOI.media = []
            personalPOI.comments = []
            personalPOI.endorsements = .init(hype: 0, solid: 0, meh: 0, questionable: 0)
            personalPOI.tags = personalTagStats(from: personalVisits)
            personalPOI.favoritesCount = 0
            return Footprint(ratedPOI: personalPOI, visits: personalVisits)
        }

        footprints = matchedFootprints
            .sorted { ($0.latestVisit ?? .distantPast) > ($1.latestVisit ?? .distantPast) }
        self.reels = reels.sorted { $0.activityDate > $1.activityDate }
        journeyCatalog = bubbles + environment.myMapArchive.legacyJourneyCatalog
        journeyFolders = folders

        summary = Summary(
            footprintCount: matchedFootprints.count,
            reelCount: reels.count,
            categoryCount: Set(matchedFootprints.map { $0.category }).count
        )

        persona = Persona(
            baseCity: environment.backend == nil ? "Seattle, WA" : "",
            bio: environment.backend == nil ? personaBio(for: identity.user) : "",
            mood: environment.backend == nil ? personaMood(for: identity.user) : "",
            interests: topTags(from: matchedFootprints)
        )

        if usesCurrentLocationForEmptyMap {
            if let region = Self.region(forCoordinates: matchedFootprints.map(\.coordinate) + reels.map(\.center)) {
                cancelInitialEmptyMapLocation()
                mapRegion = region
            } else {
                // With no memories or usable fix, retain the existing view.
                // A fresh empty archive starts at the neutral world region.
                centerEmptyMapOnInitialLocationIfAvailable()
            }
            return
        }

        if let region = environment.backend != nil
            ? Self.region(forCoordinates: matchedFootprints.map(\.coordinate) + reels.map(\.center))
            : Self.region(for: matchedFootprints) {
            mapRegion = region
        } else {
            mapRegion = Self.defaultRegion
        }
    }

    private func loadFeed(_ feed: PreviewData.ChengsiMock) {
        let ratedForProfile = PreviewData.profileRatedPOIs(for: feed.user, customPOIs: feed.pois)
        let matchedFootprints: [Footprint] = ratedForProfile.map { rated in
            Footprint(ratedPOI: rated, visits: rated.checkIns)
        }

        footprints = matchedFootprints
            .sorted { ($0.latestVisit ?? .distantPast) > ($1.latestVisit ?? .distantPast) }

        reels = feed.reels
        journeyCatalog = feed.journeys
        journeyFolders = feed.journeyFolders

        summary = Summary(
            footprintCount: matchedFootprints.count,
            reelCount: feed.reels.count,
            categoryCount: Set(matchedFootprints.map { $0.category }).count
        )

        persona = Persona(
            baseCity: "Seattle, WA",
            bio: personaBio(for: feed.user),
            mood: personaMood(for: feed.user),
            interests: topTags(from: matchedFootprints)
        )

        if let region = Self.region(for: matchedFootprints) {
            mapRegion = region
        } else {
            mapRegion = Self.defaultRegion
        }
    }

    /// Creates a local collection. Adding something to it never moves or
    /// changes the original POI/Reel.
    @discardableResult
    func createJourneyFolder(
        title: String,
        memberReferences: [JourneyFolder.MemberReference] = []
    ) -> JourneyFolder? {
        guard canEditJourneyFolders else { return nil }
        return environment.myMapArchive.createJourneyFolder(
            title: title,
            memberReferences: memberReferences
        )
    }

    /// Saves a local folder without touching the original Reel or POI.
    func saveJourneyFolder(_ folder: JourneyFolder) {
        guard canEditJourneyFolders else {
            return
        }
        _ = environment.myMapArchive.saveJourneyFolder(folder)
    }

    func deleteJourneyFolder(id: UUID) {
        guard canEditJourneyFolders else { return }
        environment.myMapArchive.deleteJourneyFolder(id: id)
    }

    func retryPendingPublications(id: UUID? = nil) {
        environment.backend?.retryPendingPublications(id: id)
    }

    /// A MyMap delete removes the person's post, including its public version.
    /// POI rows group only this person's visits; never delete the shared place.
    func removeFromMyMap(_ reference: JourneyFolder.MemberReference) {
        guard canEditJourneyFolders else { return }
        if let backend = environment.backend {
            guard pendingRemovals.insert(reference).inserted else { return }
            Task { [weak self] in
                guard let self else { return }
                defer { pendingRemovals.remove(reference) }
                do {
                    let ids = backend.manageableMemories(for: reference).map(\.id)
                    guard !ids.isEmpty else {
                        throw BackendClientError.message("This memory is no longer available. Pull to refresh.")
                    }
                    try await backend.deletePosts(memoryIDs: ids)
                } catch {
                    issue = error.localizedDescription
                }
            }
            return
        }
        environment.myMapArchive.removeFromPrivateArchive(reference)
    }

    private func personaBio(for user: User) -> String {
        if user.id == PreviewData.currentUser.id {
            return "Sketching neon detours & POI reels in realtime."
        }
        return "@\(user.handle) shares their favorite detours and reels here."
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

    private func personaMood(for user: User) -> String {
        if user.id == PreviewData.currentUser.id {
            return "Night market scout"
        }
        let handles = ["Skyline chaser", "Late espresso seeker", "Waterfront storyteller"]
        return handles.absorbingHash(of: user.id) ?? "City explorer"
    }

    private func topTags(from footprints: [Footprint]) -> [VisitTag] {
        var counts: [VisitTag: Int] = [:]
        for footprint in footprints {
            for visit in footprint.visits {
                if let tag = visit.tag {
                    counts[tag, default: 0] += 1
                }
            }
        }
        return counts
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map(\.key)
    }

    private static func region(for footprints: [Footprint]) -> MKCoordinateRegion? {
        region(forCoordinates: footprints.map(\.coordinate))
    }

    static func region(forCoordinates coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion? {
        guard coordinates.isEmpty == false else { return nil }
        let lats = coordinates.map(\.latitude)
        let lons = coordinates.map(\.longitude)
        guard let minLat = lats.min(),
              let maxLat = lats.max(),
              let minLon = lons.min(),
              let maxLon = lons.max() else { return nil }

        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2,
            longitude: (minLon + maxLon) / 2
        )
        let latSpan = max(maxLat - minLat, 0.02)
        let lonSpan = max(maxLon - minLon, 0.02)
        let span = MKCoordinateSpan(latitudeDelta: min(180, latSpan * 1.6), longitudeDelta: min(360, lonSpan * 1.6))
        return MKCoordinateRegion(center: center, span: span)
    }

    private static var defaultRegion: MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.61, longitude: -122.33),
            latitudinalMeters: 45_000,
            longitudinalMeters: 45_000
        )
    }
}

private extension Array where Element == String {
    func absorbingHash(of id: UUID) -> String? {
        guard isEmpty == false else { return nil }
        let hash = id.uuidString.hashValue
        let index = abs(hash) % count
        return self[index]
    }
}

extension UserMapViewModel {
    struct ProfileStats {
        let poi: Int
        let reels: Int
    }

    struct ProfileDraft {
        var handle: String
        var baseCity: String
        var bio: String
        var mood: String
    }

    var user: User { identity.user }
    var isCurrentUser: Bool { identity.isCurrentUser }

    func makeDraft() -> ProfileDraft {
        ProfileDraft(
            handle: user.handle,
            baseCity: persona.baseCity,
            bio: persona.bio,
            mood: persona.mood
        )
    }

    func saveProfile(_ draft: ProfileDraft) {
        guard environment.backend == nil else {
            issue = "Profile editing isn't connected yet. Your account hasn't been changed."
            return
        }
        let cleanHandle = draft.handle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
        let nextHandle = cleanHandle.isEmpty ? user.handle : cleanHandle
        var edited = user
        edited.handle = nextHandle
        identity = Identity(user: edited, isCurrentUser: isCurrentUser)
        persona = UserMapViewModel.Persona(
            baseCity: draft.baseCity.trimmingCharacters(in: .whitespacesAndNewlines),
            bio: draft.bio.trimmingCharacters(in: .whitespacesAndNewlines),
            mood: draft.mood.trimmingCharacters(in: .whitespacesAndNewlines),
            interests: persona.interests
        )
    }

    func saveConnectedProfile(handle: String, avatarData: Data?) async throws {
        guard isCurrentUser, let backend = environment.backend else { return }
        try await backend.updateProfile(handle: handle, avatarData: avatarData)
        if let warning = backend.issue, warning.hasPrefix("Your profile was saved.") {
            issue = warning
        }
        // The shared store publishes the accepted identity to the profile, MyMap and tab.
        // Do not optimistically update it before the server accepts the change.
    }

    var hasConnectedAccount: Bool { environment.backend != nil }

    var messageRecipient: User? {
        guard case let .friend(profile) = context, profile.id == user.id,
              let backend = environment.backend else { return nil }
        // Never treat the owner's Friend view, or an unverified display
        // identity from a preview, as a real message recipient.
        return backend.messageRecipient(for: profile.id)
    }
}

extension UserMapViewModel.Context {
    static func profileContext(for user: User) -> UserMapViewModel.Context {
        user.id == PreviewData.currentUser.id ? .me : .friend(user)
    }
}
