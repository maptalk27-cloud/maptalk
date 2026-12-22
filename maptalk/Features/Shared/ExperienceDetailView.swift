import AVKit
import MapKit
import SwiftUI

private struct BackendSafetyMenuTrailingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 16
}

private struct ExperienceLiveMediaHydrationEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    @Entry var isOwnerPlaceHistory = false
    /// A frozen member opened by the owner-map organizer is not a management
    /// route to a different live Post that happens to share its ID.
    @Entry var allowsPostManagementMenu = true

    var backendSafetyMenuTrailingInset: CGFloat {
        get { self[BackendSafetyMenuTrailingInsetKey.self] }
        set { self[BackendSafetyMenuTrailingInsetKey.self] = newValue }
    }

    /// Published Bubble children are frozen snapshots, even when a live
    /// memory happens to have the same ID. Their parent hydrates their bytes.
    var experienceLiveMediaHydrationEnabled: Bool {
        get { self[ExperienceLiveMediaHydrationEnabledKey.self] }
        set { self[ExperienceLiveMediaHydrationEnabledKey.self] = newValue }
    }
}

struct ExperienceDetailView: View {
    enum Mode {
        case real(RealPost, User?)
        case poi(RatedPOI)
        case journey(JourneyPost)
        case road(RecordedRoad)
    }

    /// A story selects one authentic visit slice without changing the shared
    /// place's metadata, statistics or discussion. A nil media value is an
    /// intentionally empty slice, including media that has not downloaded yet.
    struct POIStorySelection {
        let checkIn: RatedPOI.CheckIn
        let media: RatedPOI.Media?
    }

    enum PersonalPOIMediaState {
        case empty, loading, unavailable
    }

    struct SequencePager {
        struct Item: Identifiable {
            let id: UUID
            let mode: Mode
            /// In the Bubble picker each horizontal page is a visit, not one media attachment.
            var previewVisit: RatedPOI.CheckIn? = nil
        }

        let items: [Item]
        var ownerReview: [PersonalPOISliceSequence.Page]? = nil
    }

    struct SequenceContext {
        let pager: SequencePager
        var selection: Binding<UUID>
    }

    struct ContentData {
        let hero: HeroSectionModel?
        let journey: JourneyCardModel?
        let badges: [String]
        let story: StorySectionModel?
        let highlights: HighlightsSectionModel
        let engagement: EngagementSectionModel
        let poiInfo: POIInfoModel?
        let poiStats: POIStatsModel?
        let accentColor: Color
        let backgroundGradient: [Color]
        let recentSharers: [POIStoryContributor]
    }

    struct HeroSectionModel {
        let real: RealPost
        let user: User?
        let displayNameOverride: String?
        let avatarCategory: POICategory?
        let suppressContent: Bool
    }

    struct JourneyCardModel {
        let journey: JourneyPost
        let user: User?
    }

    struct StorySectionModel {
        let galleryItems: [MediaDisplayItem]
    }

    struct HighlightsSectionModel {
        let title: String
        let subtitle: String?
        let highlight: String?
        let secondary: String?
    }

    struct EndorsementBadge: Identifiable {
        let id = UUID()
        let iconName: String
        let count: Int
        let tint: Color
    }

    struct POIInfoModel {
        let name: String
        let category: POICategory
        let endorsementBadges: [EndorsementBadge]
        var directionsDestination: MapDirectionsDestination? = nil
        var placeID: UUID? = nil
    }

    struct POIStatsModel {
        let checkIns: Int
        let comments: Int
        let favorites: Int
        let endorsements: RatedPOI.EndorsementSummary
        var commentTarget: BackendCommentTarget? = nil
        var showsFavorites = true
    }

    struct POIStoryContributor: Identifiable {
        struct Item: Identifiable {
            let id: UUID
            let media: MediaDisplayItem
            let timestamp: Date
            let readKey: String
            var showsPrivateLock = false
        }

        let id: UUID
        let userId: UUID
        let user: User?
        let items: [Item]
        let mostRecent: Date

        var readKeys: [String] {
            items.reduce(into: [String]()) { keys, item in
                if keys.contains(item.readKey) == false {
                    keys.append(item.readKey)
                }
            }
        }
    }

    struct EngagementSectionModel {
        let friendLikesIconName: String
        let friendLikesTitle: String
        let friendLikes: [FriendEngagement]
        let friendCommentsTitle: String
        let friendComments: [FriendEngagement]
        let friendRatingsTitle: String
        let friendRatings: [FriendEngagement]
        let storyContributors: [POIStoryContributor]

        var hasContent: Bool {
            friendLikes.isEmpty == false ||
                friendComments.isEmpty == false ||
                friendRatings.isEmpty == false
        }
    }

    let poi: RatedPOI?
    let standaloneMode: Mode?
    let sequenceContext: SequenceContext?
    let isExpanded: Bool
    let usesClassicPostPreview: Bool
    let usesUpdatedPOIStyle: Bool
    let recordsActiveCompactViewportOnly: Bool
    let poiStorySelection: POIStorySelection?
    /// Personal browsing opens the owner's latest visit, while an explicit
    /// map-pin selection can still ask for the shared place overview.
    let poiBrowsingUserID: UUID?
    let poiOverviewID: UUID?
    let personalPOISliceCursor: PersonalPOISliceSequence.Cursor?
    let showsPersonalPOIChrome: Bool
    // A featured story slice does not filter the shared place's visitor history.
    let expandedPOIMedia: RatedPOI.Media?
    // Person stories can supply their one existing pager as the media slot.
    // The place heading, statistics and discussion remain outside that pager.
    let expandedPOIMediaContent: AnyView?
    let onCollapsedTap: (() -> Void)?
    let onJourneyAvatarStackTap: ((JourneyPost) -> Void)?
    let journeyProvider: (UUID) -> JourneyPost?
    let userProvider: (UUID) -> User?
    let onPOIContributorViewed: ([String]) -> Void
    let isPOIContributorUnseen: ([String]) -> Bool
    @Environment(\.appEnv) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.experienceLiveMediaHydrationEnabled) var liveMediaHydrationEnabled
    @Environment(\.snapshotPostAuthority) private var snapshotAuthority
    @Environment(\.sharedPostPageSelected) private var sharedPageSelected
    @Environment(\.sharedPostDidOpen) private var notifyOpenedPost
    @State var verifiedDisplayPost: RealPost?
    @State var verifiedMediaIDs: Set<UUID> = []
    @Environment(\.isOwnerPlaceHistory) var isOwnerPlaceHistory
    @Environment(\.experiencePOIVisitorSummary) var poiVisitorSummary
    @Environment(\.friendStoryPlaybackEnabled) private var parentPlaybackEnabled
    @Environment(\.friendStoryExpectedMedia) var storyExpectedMedia
    @Environment(\.classicOwnerPostReader) var ownerAlbumID
    @Environment(\.friendStoryChildPresentationChanged) private var childPresentationChanged
    @Environment(\.backendSafetyMenuTrailingInset) private var safetyMenuTrailingInset
    @Environment(\.allowsPostManagementMenu) private var allowsPostManagementMenu
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.postCardPalette) private var postCardPalette
    @Environment(\.profileCardSheetMotion) private var profileCardSheetMotion
    @Environment(\.postCompactViewportSize) private var postCompactViewportSize
    @Environment(\.personalPOIHistoryChronological) var personalPOIHistoryChronological
    @Environment(\.privateCheckInViewerID) var privateCheckInViewerID
    @State private var storyViewerState: POIStoryViewerState?
    @State private var selectedProfileContext: UserMapViewModel.Context?
    @State var editedCaptions: [UUID: (title: String?, body: String)] = [:]
    @State private var isEditingCaption = false
    @State private var childPresentationID = UUID()
    @State private var compactPostCardSizes: [PostMediaLayoutReference.Key: CGSize] = [:]
    @State private var measuredCompactPostCardSizes: [PostMediaLayoutReference.Key: CGSize] = [:]
    @State private var postEngagementRequest: PostEngagementRequest?
    @State var hydratedPosts: [UUID: RealPost] = [:]
    @State var hydratedPlaces: [UUID: RatedPOI] = [:]
    @State var personalPOIOverviewID: UUID?
    @State var personalPOICursors: [UUID: PersonalPOISliceSequence.Cursor] = [:]
    @State private var unavailableMediaIDs: Set<UUID> = []

    /// A single Post page in the existing published reader. Both the Posts
    /// feed and the owner map use this factory so their compact/expanded
    /// cards, media viewer, interactions and Bubble attachment stay identical.
    static func postPreview(_ post: RealPost, author: User?, isExpanded: Bool, classic: Bool = true,
                            onExpand: @escaping () -> Void, onJourney: @escaping (JourneyPost) -> Void,
                            journeyProvider: @escaping (UUID) -> JourneyPost?,
                            userProvider: @escaping (UUID) -> User?) -> Self {
        Self(mode: .real(post, author), isExpanded: isExpanded,
             usesClassicPostPreview: classic, recordsActiveCompactViewportOnly: classic,
             onCollapsedTap: onExpand, onJourneyAvatarStackTap: onJourney,
             journeyProvider: journeyProvider, userProvider: userProvider)
    }

    init(
        mode: Mode,
        isExpanded: Bool = true,
        usesClassicPostPreview: Bool = false,
        usesUpdatedPOIStyle: Bool = false,
        recordsActiveCompactViewportOnly: Bool = false,
        poiStorySelection: POIStorySelection? = nil,
        poiBrowsingUserID: UUID? = nil,
        poiOverviewID: UUID? = nil,
        personalPOISliceCursor: PersonalPOISliceSequence.Cursor? = nil,
        showsPersonalPOIChrome: Bool = true,
        expandedPOIMedia: RatedPOI.Media? = nil,
        expandedPOIMediaContent: AnyView? = nil,
        onCollapsedTap: (() -> Void)? = nil,
        onJourneyAvatarStackTap: ((JourneyPost) -> Void)? = nil,
        journeyProvider: @escaping (UUID) -> JourneyPost? = { _ in nil },
        userProvider: @escaping (UUID) -> User? = { _ in nil },
        onPOIContributorViewed: @escaping ([String]) -> Void = { _ in },
        isPOIContributorUnseen: @escaping ([String]) -> Bool = { _ in true }
    ) {
        if case let .poi(ratedPOI) = mode {
            self.poi = ratedPOI
        } else {
            self.poi = nil
        }
        self.standaloneMode = mode
        self.sequenceContext = nil
        self.isExpanded = isExpanded
        self.usesClassicPostPreview = usesClassicPostPreview
        self.usesUpdatedPOIStyle = usesUpdatedPOIStyle
        self.recordsActiveCompactViewportOnly = recordsActiveCompactViewportOnly
        self.poiStorySelection = poiStorySelection
        self.poiBrowsingUserID = poiBrowsingUserID
        self.poiOverviewID = poiOverviewID
        self.personalPOISliceCursor = personalPOISliceCursor
        self.showsPersonalPOIChrome = showsPersonalPOIChrome
        self.expandedPOIMedia = expandedPOIMedia
        self.expandedPOIMediaContent = expandedPOIMediaContent
        self.onCollapsedTap = onCollapsedTap
        self.onJourneyAvatarStackTap = onJourneyAvatarStackTap
        self.journeyProvider = journeyProvider
        self.userProvider = userProvider
        self.onPOIContributorViewed = onPOIContributorViewed
        self.isPOIContributorUnseen = isPOIContributorUnseen
    }

    init(
        ratedPOI: RatedPOI,
        isExpanded: Bool,
        usesUpdatedPOIStyle: Bool = false,
        onCollapsedTap: (() -> Void)? = nil,
        onJourneyAvatarStackTap: ((JourneyPost) -> Void)? = nil,
        journeyProvider: @escaping (UUID) -> JourneyPost? = { PreviewData.journey(for: $0) },
        userProvider: @escaping (UUID) -> User? = { _ in nil },
        onPOIContributorViewed: @escaping ([String]) -> Void = { _ in },
        isPOIContributorUnseen: @escaping ([String]) -> Bool = { _ in true }
    ) {
        self.poi = ratedPOI
        self.standaloneMode = nil
        self.sequenceContext = nil
        self.isExpanded = isExpanded
        self.usesClassicPostPreview = false
        self.usesUpdatedPOIStyle = usesUpdatedPOIStyle
        self.recordsActiveCompactViewportOnly = false
        self.poiStorySelection = nil
        self.poiBrowsingUserID = nil
        self.poiOverviewID = nil
        self.personalPOISliceCursor = nil
        self.showsPersonalPOIChrome = true
        self.expandedPOIMedia = nil
        self.expandedPOIMediaContent = nil
        self.onCollapsedTap = onCollapsedTap
        self.onJourneyAvatarStackTap = onJourneyAvatarStackTap
        self.journeyProvider = journeyProvider
        self.userProvider = userProvider
        self.onPOIContributorViewed = onPOIContributorViewed
        self.isPOIContributorUnseen = isPOIContributorUnseen
    }

    init(
        sequencePager: SequencePager,
        selection: Binding<UUID>,
        isExpanded: Bool,
        usesClassicPostPreview: Bool = false,
        usesUpdatedPOIStyle: Bool = false,
        poiBrowsingUserID: UUID? = nil,
        poiOverviewID: UUID? = nil,
        onCollapsedTap: (() -> Void)? = nil,
        onJourneyAvatarStackTap: ((JourneyPost) -> Void)? = nil,
        journeyProvider: @escaping (UUID) -> JourneyPost? = { PreviewData.journey(for: $0) },
        userProvider: @escaping (UUID) -> User? = { _ in nil },
        onPOIContributorViewed: @escaping ([String]) -> Void = { _ in },
        isPOIContributorUnseen: @escaping ([String]) -> Bool = { _ in true }
    ) {
        self.poi = nil
        self.standaloneMode = nil
        self.sequenceContext = SequenceContext(pager: sequencePager, selection: selection)
        self.isExpanded = isExpanded
        self.usesClassicPostPreview = usesClassicPostPreview
        self.usesUpdatedPOIStyle = usesUpdatedPOIStyle
        self.recordsActiveCompactViewportOnly = false
        self.poiStorySelection = nil
        self.poiBrowsingUserID = poiBrowsingUserID
        self.poiOverviewID = poiOverviewID
        self.personalPOISliceCursor = nil
        self.showsPersonalPOIChrome = true
        self.expandedPOIMedia = nil
        self.expandedPOIMediaContent = nil
        self.onCollapsedTap = onCollapsedTap
        self.onJourneyAvatarStackTap = onJourneyAvatarStackTap
        self.journeyProvider = journeyProvider
        self.userProvider = userProvider
        self.onPOIContributorViewed = onPOIContributorViewed
        self.isPOIContributorUnseen = isPOIContributorUnseen
    }

    var body: some View {
        readerBody.checkingSharedPost(readerAuthority, active: sharedPageSelected)
            .environment(\.sharedPostDidOpen, { id in
                // An owner may withdraw, remove photos, and republish the same
                // UUID. An access grant is for today's edition, not yesterday's.
                if snapshotAuthority == nil, case .real(let old, _) = sourceMode,
                   old.id == id, let store = environment.backend,
                   let row = store.cachedRecords(for: [id], publicOnly: true).first,
                   let post = store.cachedSnapshot(for: [id], publicOnly: true).reels.first {
                    verifiedMediaIDs = Set(row.media.map(\.id))
                    verifiedDisplayPost = post
                }
                notifyOpenedPost?(id)
            })
    }

    private var readerAuthority: SharedPostAuthority? {
        if let snapshotAuthority { return snapshotAuthority }
        // Both native pagers already use a separate leaf view per Post. Keep
        // the pager alive so checking the next page does not reset its cursor.
        if personalPOISequenceContext != nil || (usesClassicPostPreview && sequenceContext != nil) { return nil }
        switch sourceMode {
        case .real(let post, _): return .init(id: post.id, owner: post.userId)
        case .journey(let journey): return SharedPostAuthority(journey)
        case .poi, .road: return nil
        }
    }

    private var isMapPlaceOverview: Bool {
        if case let .poi(place) = currentMode { return poiOverviewID == place.id }
        return false
    }

    private var readerBody: some View {
        Group {
            if personalPOIOverviewID != nil || isMapPlaceOverview {
                // The explicit place title temporarily opens history on this
                // same host; returning restores its saved flat-page cursor.
                experienceContent
            } else if let context = personalPOISequenceContext {
                personalPOISequenceContent(context)
            } else if case let .road(road) = sourceMode {
                RoadMediaFace(road: road, isActive: isMediaPlaybackActive,
                              onMediaTap: isExpanded ? nil : onCollapsedTap)
                    .overlay(alignment: .bottom) {
                        POIStoryPlaybackFooter(publishedAt: road.createdAt, showsPrivateLock: road.isPrivate,
                            showsDirections: false).padding(.horizontal, 20).padding(.bottom, 8)
                    }
            } else if usesClassicPostPreview, let context = sequenceContext {
                classicSequenceContent(context)
            } else {
                experienceContent
            }
        }
        .task(id: requestedMediaIDs) {
            let ids = requestedMediaIDs
            guard !ids.isEmpty, let backend = environment.backend else { return }
            unavailableMediaIDs.subtract(ids)
            adoptHydratedMedia(backend.cachedSnapshot(for: ids))
            do {
                let snapshot = try await backend.ensureMedia(for: ids)
                guard !Task.isCancelled else { return }
                adoptHydratedMedia(snapshot)
                unavailableMediaIDs.formUnion(ids.filter { !backend.hasPreparedMedia(for: $0) })
            } catch {
                // Keep the local card usable offline. Entering the card again
                // retries its exact media scope; never preload pager neighbors.
                guard !Task.isCancelled else { return }
                unavailableMediaIDs.formUnion(ids.filter { !backend.hasPreparedMedia(for: $0) })
            }
        }
    }

    func personalPOIMediaState(for visitID: UUID) -> PersonalPOIMediaState {
        guard liveMediaHydrationEnabled, let backend = environment.backend else { return .empty }
        if backend.hasPreparedMedia(for: visitID) { return .empty }
        return unavailableMediaIDs.contains(visitID) ? .unavailable : .loading
    }

    func personalPOIMediaMetadata(for place: RatedPOI, ownerID: UUID) -> [UUID: [UUID]] {
        guard liveMediaHydrationEnabled, let backend = environment.backend else { return [:] }
        // The original card supplies exact membership. Cached metadata may
        // reserve media slots, never bring another visit into this history.
        let ids = place.checkIns.filter { $0.userId == ownerID }.map(\.id)
        return Dictionary(backend.cachedRecords(for: ids).filter { $0.ownerId == ownerID }
            .map { ($0.id, $0.media.map(\.id)) }, uniquingKeysWith: { first, _ in first })
    }

    private var requestedMediaIDs: [UUID] {
        guard liveMediaHydrationEnabled, scenePhase == .active, isMediaPlaybackActive,
              personalPOISequenceContext == nil,
              !(usesClassicPostPreview && sequenceContext != nil) else { return [] }
        switch sourceMode {
        case let .real(post, _):
            return [post.id]
        case let .poi(place):
            if let poiStorySelection { return [poiStorySelection.checkIn.id] }
            if let selection = browsingPOISelection(for: place) { return [selection.checkIn.id] }
            return usesUpdatedPOIStyle ? [] : place.checkIns.map(\.id)
        case .journey, .road:
            return []
        }
    }

    private var personalPOISequenceContext: SequenceContext? {
        guard usesUpdatedPOIStyle, poiStorySelection == nil, personalPOISliceCursor == nil,
              let ownerID = poiBrowsingUserID else { return nil }
        if case let .poi(place) = sourceMode,
           place.id == poiOverviewID || place.id == personalPOIOverviewID { return nil }
        if let context = sequenceContext {
            return context.pager.items.contains { item in
                if case .road = item.mode { return true }
                if case let .poi(place) = item.mode {
                    return place.id != poiOverviewID && place.checkIns.contains { $0.userId == ownerID }
                }
                return false
            } ? context : nil
        }
        guard case let .poi(place) = sourceMode,
              place.checkIns.contains(where: { $0.userId == ownerID }) else { return nil }
        return .init(pager: .init(items: [.init(id: place.id, mode: .poi(place))]),
                     selection: .constant(place.id))
    }

    private func livePOIPages(_ context: SequenceContext) -> [PersonalPOISliceSequence.Page] {
        let items = context.pager.items.map { SequencePager.Item(id: $0.id, mode: mediaResolvedMode($0.mode)) }
        let metadata = items.reduce(into: [UUID: [UUID]]()) { result, item in
            guard case let .poi(place) = item.mode, let ownerID = poiBrowsingUserID else { return }
            result.merge(personalPOIMediaMetadata(for: place, ownerID: ownerID), uniquingKeysWith: { first, _ in first })
        }
        return PersonalPOISliceSequence.pages(in: items, ownerID: poiBrowsingUserID!,
            metadataMediaIDs: metadata, overviewID: poiOverviewID,
            chronologicalPOIHistory: personalPOIHistoryChronological)
    }

    private func personalPOISequenceContent(_ context: SequenceContext) -> some View {
        let pages = context.pager.ownerReview ?? livePOIPages(context)
        let origin = context.selection.wrappedValue
        let cursor: PersonalPOISliceSequence.Cursor? = if case let .poi(place) = sourceMode { personalPOICursors[place.id] } else { nil }
        let selected = PersonalPOISliceSequence.selectedPageID(in: pages, originID: origin, cursor: cursor) ?? origin
        let selection = Binding<UUID>(get: { selected }, set: { identifier in
            guard isMediaPlaybackActive, let page = pages.first(where: { $0.id == identifier }) else { return }
            // One normal adjacent-page selection reaches the original map
            // binding. Same-place media never causes a second map flight.
            PersonalPOISliceSequence.select(page, currentOriginID: context.selection.wrappedValue,
                updateCursor: { personalPOICursors[$0] = $1 },
                selectOrigin: { context.selection.wrappedValue = $0 })
        })

        return Group {
            if usesClassicPostPreview, let motion = profileCardSheetMotion {
                let pagesByID = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                ProfileSequencePager(items: pages.map(\.item), selection: selection,
                    isExpanded: isExpanded, motion: motion, background: { item in
                        if case .real = item.mode { return postCardPalette.background }
                        return .black
                    }) { item in
                        if let page = pagesByID[item.id] { personalPOISequencePage(page, selection: selection) }
                    }
            } else if pages.count == 1, let page = pages.first {
                personalPOISequencePage(page, selection: selection)
            } else {
                TabView(selection: selection) {
                    ForEach(pages) { page in
                        personalPOISequencePage(page, selection: selection)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .postPlaceChromePage(postID: page.id)
                            .tag(page.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isClassicPostPreview ? postCardPalette.background : .black)
        .overlay {
            if let current = personalPOIBrowsingContext {
                personalPOIChrome(place: current.place, selection: current.selection,
                    pageProgress: PersonalPOISliceSequence.dayRunProgress(in: pages,
                        selectedPageID: selection.wrappedValue))
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .accessibilityIdentifier("personal-poi.sequence-pager")
    }

    private func personalPOISequencePage(_ page: PersonalPOISliceSequence.Page,
                                        selection: Binding<UUID>) -> some View {
        let isPost: Bool = { if case .real = page.mode { return true }; return false }()
        return ExperienceDetailView(mode: page.mode, isExpanded: isExpanded,
            usesClassicPostPreview: usesClassicPostPreview, usesUpdatedPOIStyle: usesUpdatedPOIStyle,
            recordsActiveCompactViewportOnly: usesClassicPostPreview,
            poiBrowsingUserID: poiBrowsingUserID, poiOverviewID: poiOverviewID,
            personalPOISliceCursor: page.cursor, showsPersonalPOIChrome: false,
            onCollapsedTap: onCollapsedTap, onJourneyAvatarStackTap: onJourneyAvatarStackTap,
            journeyProvider: journeyProvider, userProvider: userProvider,
            onPOIContributorViewed: onPOIContributorViewed, isPOIContributorUnseen: isPOIContributorUnseen)
            .environment(\.friendStoryPlaybackEnabled, isMediaPlaybackActive && selection.wrappedValue == page.id)
            .environment(\.sharedPostPageSelected, selection.wrappedValue == page.id)
            .background(isPost && usesClassicPostPreview ? postCardPalette.background : .black)
            .background(ExperiencePagerVerticalBounceGuard())
            .accessibilityHidden(selection.wrappedValue != page.id)
            .id(page.id)
    }

    private func adoptHydratedMedia(_ snapshot: BackendStore.Snapshot) {
        for post in snapshot.reels { hydratedPosts[post.id] = post }
        for place in snapshot.pois {
            if let previous = hydratedPlaces[place.id] {
                // Different viewed visits of the same place can finish at
                // different times. Cache media, not an authoritative POI model.
                var merged = place
                let incomingIDs = Set(place.checkIns.map(\.id))
                merged.checkIns += previous.checkIns.filter { !incomingIDs.contains($0.id) }
                hydratedPlaces[place.id] = merged
            } else {
                hydratedPlaces[place.id] = place
            }
        }
    }

    private var experienceContent: some View {
        let currentData = contentData(for: currentMode)

        return Group {
            if usesUpdatedPOIStyle, poiStorySelection == nil, case let .poi(place) = currentMode,
               (sequenceContext == nil || personalPOIOverviewID != nil || poiOverviewID == place.id),
               browsingPOISelection(for: place) == nil {
                updatedPOIOverview(for: currentMode) { EmptyView() }
            } else if isExpanded {
                expandedContent(using: currentData)
            } else {
                collapsedPreview(using: currentData)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Personal instant cards use the same full-bleed canvas as home.
        // Expand the parent's proposal too; extending only the child media
        // leaves the native sheet's bottom safe-area strip exposed.
        .ignoresSafeArea(.container, edges: personalPOIBrowsingContext != nil ? .bottom : [])
        .environment(\.postEngagementRequest, postEngagementRequest)
        .environment(\.openPostEngagement, { postID, section in
            postEngagementRequest = PostEngagementRequest(postID: postID, section: section)
            if !isExpanded { onCollapsedTap?() }
        })
        .environment(\.postMediaLayoutReference, PostMediaLayoutReference(
            resolveCard: { postID, count in
                PostMediaLayoutReference.resolvedCardSize(
                    viewport: postCompactViewportSize,
                    recorded: compactPostCardSizes[.init(postID: postID, attachmentCount: count)]
                )
            },
            recordCardSize: rememberCompactPostCardSize
        ))
        // Media is decoration behind the card, not a layout sibling. In
        // particular, a full-resolution portrait poster must not enlarge the
        // sheet and push its author/footer outside the compact detent.
        .background {
            if !usesNeutralPreviewBackground {
                Color.black.ignoresSafeArea()
                background(for: currentData, isExpanded: isExpanded)
                    .accessibilityHidden(true)
            }
        }
        .modifier(PostVideoReaderScope(selectedPostID: currentData.hero?.real.id))
        .overlay(alignment: .topTrailing) {
            if allowsPostManagementMenu, isExpanded, let backend = environment.backend, !actionablePosts.isEmpty {
                BackendContentSafetyMenu(store: backend, posts: actionablePosts,
                    onCaptionEdited: { editedCaptions[$0.id] = ($0.title, $0.caption) },
                    onEditorVisibilityChanged: { isEditingCaption = $0 })
                    .padding([.top, .leading, .bottom], 16)
                    .padding(.trailing, safetyMenuTrailingInset)
            }
        }
        .onAppear {
            logPOIDebug(event: "onAppear", data: currentData)
        }
        .onChangeCompat(of: hasPresentedChildContent) { presented in
            childPresentationChanged?(childPresentationID, presented)
        }
        .onChangeCompat(of: isExpanded) { expanded in
            // A later ordinary card open starts at its content, not at the
            // likes/comments shortcut used on the previous visit.
            if !expanded {
                postEngagementRequest = nil
                personalPOIOverviewID = nil
            }
        }
        .onChangeCompat(of: sequenceContext?.selection.wrappedValue) { _ in
            personalPOIOverviewID = nil
        }
        .onChangeCompat(of: parentPlaybackEnabled) { enabled in
            // A neighboring page can become current without another geometry
            // change. Adopt its first active compact reference only once; a
            // later native sheet drag must never overwrite it with a tall frame.
            guard recordsActiveCompactViewportOnly, enabled, !isExpanded,
                  PostMediaLayoutReference.validCardSize(postCompactViewportSize) == nil else { return }
            compactPostCardSizes.merge(measuredCompactPostCardSizes) { existing, _ in existing }
        }
        .onChangeCompat(of: verticalSizeClass) { _ in
            // Sheet-backed pages follow their host's resolved compact size,
            // including rotation. A transient UIKit trait change must not
            // erase that reference while the expanded card is being created.
            guard PostMediaLayoutReference.validCardSize(postCompactViewportSize) == nil else { return }
            compactPostCardSizes.removeAll()
            measuredCompactPostCardSizes.removeAll()
        }
        .onDisappear {
            if !hasPresentedChildContent { childPresentationChanged?(childPresentationID, false) }
        }
        .fullScreenCover(item: $storyViewerState) { state in
            let refreshedData = contentData(for: currentMode)
            POIStoryViewer(
                contributors: refreshedData.recentSharers,
                initialIndex: min(state.contributorIndex, max(refreshedData.recentSharers.count - 1, 0)),
                accentColor: refreshedData.accentColor,
                onUserSelected: openProfile,
                onPageViewed: { onPOIContributorViewed([$0.readKey]) }
            ) {
                storyViewerState = nil
            }
            .environment(\.friendStoryExpectedMedia, [])
            .environment(\.friendStoryOnMediaReady, nil)
            .environment(\.friendStoryPlaybackEnabled, true)
            .environment(\.friendStoryChildPresentationChanged, nil)
            .environment(\.postPlaceChromeIDs, [])
            .environment(\.allowsPersonalPOIPinning, false)
        }
        .fullScreenCover(item: $selectedProfileContext) { context in
            PersonalProfileView(viewModel: .init(environment: environment, context: context), presented: true)
            .environment(\.friendStoryExpectedMedia, [])
            .environment(\.friendStoryOnMediaReady, nil)
            .environment(\.friendStoryPlaybackEnabled, true)
            .environment(\.friendStoryChildPresentationChanged, nil)
            .environment(\.postPlaceChromeIDs, [])
            .environment(\.allowsPersonalPOIPinning, false)
        }
    }

    /// Profile history is a mixed sequence, not a second card implementation.
    /// Each page owns its original media state and compact measurements across
    /// detent changes, and receives only the palette appropriate to that page.
    private func classicSequenceContent(_ context: SequenceContext) -> some View {
        Group {
            if let motion = profileCardSheetMotion {
                ProfileSequencePager(items: context.pager.items,
                    selection: context.selection, isExpanded: isExpanded, motion: motion,
                    background: { item in
                        if case .real = item.mode { return postCardPalette.background }
                        return .black
                    }) { item in
                        classicSequencePage(item, context: context)
                    }
            } else if context.pager.items.count == 1, let item = context.pager.items.first {
                classicSequencePage(item, context: context)
            } else {
                TabView(selection: context.selection) {
                    ForEach(context.pager.items) { item in
                        classicSequencePage(item, context: context)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .postPlaceChromePage(postID: item.id)
                            .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .clipped()
        .background(isClassicPostPreview ? postCardPalette.background : .black)
        // Keep the native pager boundary stable across every page and detent.
        // Its hosted cards already handle their own content safe areas.
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func classicSequencePage(
        _ item: SequencePager.Item,
        context: SequenceContext
    ) -> some View {
        let isPost: Bool = {
            if case .real = item.mode { return true }
            return false
        }()
        let coverVisit = isExpanded ? nil : item.previewVisit
        return ExperienceDetailView(
            mode: item.mode,
            isExpanded: isExpanded,
            usesClassicPostPreview: true,
            usesUpdatedPOIStyle: usesUpdatedPOIStyle,
            recordsActiveCompactViewportOnly: true,
            poiBrowsingUserID: coverVisit?.userId ?? poiBrowsingUserID,
            poiOverviewID: poiOverviewID,
            personalPOISliceCursor: coverVisit.map { .init(visitID: $0.id, mediaID: $0.media.first?.id) },
            expandedPOIMedia: item.previewVisit?.media.first,
            onCollapsedTap: onCollapsedTap,
            onJourneyAvatarStackTap: onJourneyAvatarStackTap,
            journeyProvider: journeyProvider,
            userProvider: userProvider,
            onPOIContributorViewed: onPOIContributorViewed,
            isPOIContributorUnseen: isPOIContributorUnseen
        )
        .environment(\.friendStoryPlaybackEnabled,
                     isMediaPlaybackActive && context.selection.wrappedValue == item.id)
        .environment(\.sharedPostPageSelected, context.selection.wrappedValue == item.id)
        .background(isPost ? postCardPalette.background : .black)
        .background(ExperiencePagerVerticalBounceGuard())
        .accessibilityHidden(context.selection.wrappedValue != item.id)
        .id(item.id)
    }

    var isMediaPlaybackActive: Bool {
        parentPlaybackEnabled && storyViewerState == nil && selectedProfileContext == nil && !isEditingCaption
    }

    var isClassicPostPreview: Bool {
        guard usesClassicPostPreview, case .real = currentMode else { return false }
        return true
    }

    private func rememberCompactPostCardSize(_ size: CGSize, postID: UUID, count: Int) {
        guard isClassicPostPreview, !isExpanded, count >= 0,
              PostMediaLayoutReference.validCardSize(postCompactViewportSize) == nil,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return }

        let key = PostMediaLayoutReference.Key(postID: postID, attachmentCount: count)
        guard compactPostCardSizes[key] == nil else { return }
        if recordsActiveCompactViewportOnly, !isMediaPlaybackActive {
            if measuredCompactPostCardSizes[key] != size { measuredCompactPostCardSizes[key] = size }
            return
        }
        compactPostCardSizes[key] = size
    }

    private var hasPresentedChildContent: Bool {
        storyViewerState != nil || selectedProfileContext != nil || isEditingCaption
    }

    func openRecentSharer(at index: Int, using data: ContentData) {
        guard data.recentSharers.indices.contains(index) else { return }
        storyViewerState = POIStoryViewerState(contributorIndex: index)
    }

    func openProfile(for user: User) {
        selectedProfileContext = .profileContext(for: user)
    }

    private var actionablePosts: [BackendContentSafetyMenu.Post] {
        guard let backend = environment.backend else { return [] }
        switch currentMode {
        case let .real(post, _):
            return [.init(id: post.id, ownerID: post.userId, title: "Post")]
        case let .poi(place):
            return poiStoryCheckIns(for: place).map {
                .init(id: $0.id, ownerID: $0.userId,
                      title: "\($0.userId == backend.user.id ? "Your check-in" : "@\(backend.user(for: $0.userId)?.handle ?? "member")") · \($0.activityDate.formatted(.dateTime.month(.abbreviated).day().hour().minute().second()))")
            }
        case .journey, .road: return []
        }
    }
}


#if DEBUG
extension ExperienceDetailView {
    func logPOIDebug(event: String, data: ContentData) {
        let currentPOI = poi?.poi.name ?? "nil"
        let sharers = data.recentSharers.count
        print("[ExperienceDetailView] \(event) poi=\(currentPOI) id=\(poi?.id.uuidString ?? "nil") sharers=\(sharers)")
    }
}
#else
extension ExperienceDetailView {
    func logPOIDebug(event: String, data: ContentData) {}
}
#endif

#if DEBUG
@MainActor
struct ExperienceDetailView_Previews: PreviewProvider {
    static var previews: some View {
        let items = PreviewData.sampleReals.map {
            ExperienceDetailView.SequencePager.Item(
                id: $0.id,
                mode: .real($0, PreviewData.user(for: $0.userId))
            )
        }
        let pager = ExperienceDetailView.SequencePager(items: items)
        ExperienceDetailView(
            sequencePager: pager,
            selection: .constant(items.first!.id),
            isExpanded: false,
            userProvider: PreviewData.user(for:)
        )
        .preferredColorScheme(.dark)

        ExperienceDetailView(
            ratedPOI: PreviewData.sampleRatedPOIs[0],
            isExpanded: true,
            userProvider: PreviewData.user(for:)
        )
            .preferredColorScheme(.dark)
    }
}
#endif
