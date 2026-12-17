import Combine
import CoreLocation
import MapKit
import SwiftUI
import UIKit

enum ProfileMapBrowsingMode {
    case posts
    case allMemories
}

/// Home map pins open place history. Personal maps and Bubble members retain
/// their own existing browsing sequences, independent of a place's recency.
enum MapTalkMapPOIEntry {
    static func opensPlaceHistory(isUserScope: Bool, isInsideBubble: Bool) -> Bool {
        !isUserScope && !isInsideBubble
    }
}

struct MapTalkView: View {
    @StateObject private var viewModel: MapTalkViewModel
    @Environment(\.appEnv) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("maptalk.map-layer") private var mapLayer: MapTalkMapLayer = .standard
    @AppStorage(MapTalkMapAppearance.storageKey) private var mapAppearance: MapTalkMapAppearance = .system
    private var mapColorScheme: ColorScheme { mapAppearance.resolved(using: colorScheme) }
    private var usesLightMapChrome: Bool { mapLayer == .satellite || mapColorScheme == .dark }
    @StateObject private var flightController = MapFlightController()
    @StateObject private var cameraPositionStore = MapCameraPositionStore()
    private var cameraPosition: MapCameraPosition {
        get { cameraPositionStore.position }
        nonmutating set { cameraPositionStore.setCommand(newValue) }
    }
    @State private var selectedRealId: UUID?
    @State private var selectedStoryId: UUID?
    @State private var poiOverviewID: UUID?
    @State private var selectedFriendFootprintID: String?
    @State private var activeExperience: ActiveExperience?
    @State private var profilePlacePreview: ProfilePlacePreview?
    @StateObject private var cardPresentation = MapTalkCardPresentation(
        poiCompactFraction: ControlsLayout.previewFraction,
        postCompactFraction: ControlsLayout.postPreviewFraction
    )
    @StateObject private var profileCardMotion = ProfileCardSheetMotion()
    private var experiencePresentation: MapExperiencePresentation { cardPresentation.current }
    @State private var currentRegion: MKCoordinateRegion?
    @State private var currentCamera: MapCamera?
    @State private var settledFriendFootprintRegion: MKCoordinateRegion?
    @State private var friendFootprintLayoutRegion: MKCoordinateRegion?
    @State private var friendFootprintVisibility: FriendFootprintScreenVisibility?
    @StateObject private var friendFootprintLayoutScheduler = FriendFootprintLayoutScheduler()
    @State private var mapControlsFrame: CGRect = .zero
    @StateObject private var friendFootprintInteractionGate =
        FriendFootprintMapInteractionGate()
    @State private var pendingRegionCause: RegionChangeCause = .initial
    @State private var reelAlignTrigger: Int = 0
    @State private var controlsBottomPadding: CGFloat = 0
    @State private var focusedJourneyHeader: JourneyPost?
    @State private var journeyEntry: JourneyEntry?
    @State private var journeyStack: [JourneyPost] = []
    @State private var suppressJourneySelectionUpdate: Bool = false
    @State private var didApplyInitialStorySelection: Bool = false
    @StateObject private var storyReadStore = StoryReadStore()
    @StateObject private var friendStoryNavigation = FriendStoryNavigation()
    @State private var pendingViewedStoryKey: String?
    @State private var publishDestination: MapTalkPublishDestination?
    @State private var mapPostProbe: MapPostProbeRequest?
    @State private var mapPostPinName = ""
    @StateObject private var mapPostPinCoverage = MapPostPinCoverageCache()
    // The editor observes its live text; the map only observes marker/selection changes.
    private var editablePostPreview: MapEditablePostPreviewStore { environment.mapPostNotebook }
    @State private var editablePostMapSnapshot = MapEditablePostMapSnapshot.empty
    @State private var didOpenEditablePostPreview = false
    @State private var positionedEditablePostLocationID: UUID?
    @State private var isEditablePostSheetPresented = false
    @State private var isEditablePostSheetMounted = false
    @State private var editablePostDetent: PresentationDetent = .fraction(ProfileCardPagingLayout.postFraction)
    @State private var organizerBubble: JourneyPost?
    @State private var postProbeAfterEditableSheet: MapPostProbeRequest?
    @State private var editablePostDrag = MapEditablePostPinDrag()
    private var editablePostFolderID: UUID? {
        get { editablePostDrag.openFolderID }
        nonmutating set { editablePostDrag.openFolderID = newValue }
    }
    @State private var pendingEditablePostFolderID: UUID?
    @State private var queuedPublishDestination: MapTalkPublishDestination?
    @State private var queuedPlaceFeedback: SavedPlaceFeedback?
    @State private var savedPlaceFeedback: SavedPlaceFeedback?
    @State private var publishAcknowledgement: String?
    @State private var publishAcknowledgementID = UUID()
    @State private var isActivityPresented = false
    @State private var isActivityOverExperiencePresented = false
    @State private var viewedActivityIDs = Set<String>()
    @State private var isBrowsingPostPreview = false
    @State private var postPreviewResumePageID: String?
    @State private var postEntryPosition: CGPoint?
    // Only the pointer subscribes to camera ticks, not the whole home screen.
    @State private var recommendationCamera = MapFriendPointerCamera()
    @StateObject private var postRecommendations = MapPostRecommendationStore()
    @State private var recommendationIdleRevision = 0
    @State private var previewStoryResumePageIDs: [UUID: String] = [:]
    @Namespace private var heroNamespace
    @Namespace private var cardEntryTransitionNamespace
    @State private var poiTransitionSourceID: MapTalkPOITransitionID?
    private let initialStoryId: UUID?
    private let isTabActive: Bool
    private let profileBrowsingMode: ProfileMapBrowsingMode

    private struct SavedPlaceFeedback {
        let memoryID: UUID
        let placeName: String
        let audience: MapPublishAudience
    }

    private struct MapPostProbeRequest: Identifiable {
        let id = UUID()
        let accountID: UUID
        let coordinate: CLLocationCoordinate2D
    }

    private var mapWorkEnabled: Bool { isTabActive && scenePhase == .active }

    private var showsRecordedRoad: Bool {
        guard !viewModel.isUserScope, focusedJourneyHeader == nil else { return false }
        if environment.backend != nil { return true }
#if DEBUG && targetEnvironment(simulator)
        return RecordedRoadStore.isPreviewEnabled
#else
        return false
#endif
    }
    private var allowsRoadMemoryTap: Bool {
        showsRecordedRoad && mapWorkEnabled && !cardPresentation.isMounted && !isEditingPostMap
            && !isEditablePostSheetMounted && !hasEditablePostFolder && mapPostProbe == nil
            && publishDestination == nil && !isActivityPresented
    }

    init(viewModel: @autoclosure @escaping () -> MapTalkViewModel,
         initialStoryId: UUID? = nil, isTabActive: Bool = true,
         profileBrowsingMode: ProfileMapBrowsingMode = .posts) {
        _viewModel = StateObject(wrappedValue: viewModel())
        self.initialStoryId = initialStoryId
        self.isTabActive = isTabActive
        self.profileBrowsingMode = profileBrowsingMode
    }

    var body: some View {
        ZStack {
            mapContent
                // Typing in the floating prompt must not resize/refocus the map.
                .ignoresSafeArea(.keyboard)
                .accessibilityHidden(savedPlaceFeedback != nil)
            feedbackOverlay
        }
        .overlay(alignment: .bottom) {
            mapPostEditingOverlay
        }
        .overlay {
            if usesHomePostMap {
                postEditor.folder
                    .environment(\.colorScheme, usesLightMapChrome ? .dark : .light)
                    .ignoresSafeArea()
            }
        }
        .onChange(of: environment.currentUser.id) { _, _ in
            postEditor.finishEditing()
            organizerBubble = nil
        }
        .toolbar(usesHomePostMap && editablePostFolderID != nil ? .hidden : .automatic, for: .tabBar)
        .background {
            if usesHomePostMap { postEditor.outsideTap }
        }
        .onReceive(editablePostPreview.mapObservation.$snapshot) { snapshot in
            guard usesHomePostMap else { return }
            editablePostMapSnapshot = snapshot
        }
        .sheet(isPresented: $isEditablePostSheetPresented, onDismiss: finishEditablePostSheet) {
            MapEditablePostCard(store: editablePostPreview,
                isExpanded: editablePostDetent == .large,
                drag: editablePostDrag, includesOriginalPosts: true,
                journeyProvider: organizerJourney(for:), userProvider: environment.user(for:),
                onOpenBubble: { organizerBubble = $0 },
                onExpand: { editablePostDetent = .large },
                onClose: dismissMapPostProbe)
                .inMapSheet(detent: $editablePostDetent)
                .fullScreenCover(item: $organizerBubble) { bubble in
                    if let authorized = organizerJourney(for: bubble.id) {
                        let record = UserMapRecord(id: authorized.id, timestamp: authorized.createdAt,
                                                   kind: .journey(authorized))
                        MyMapMapDestination(records: [record], selectedRecord: record,
                            entryRegion: MKCoordinateRegion(center: authorized.coordinate,
                                latitudinalMeters: 4_500, longitudinalMeters: 4_500),
                            journeyProvider: organizerJourney(for:), userProvider: environment.user(for:))
                            .environment(\.allowsPostManagementMenu, false)
                    }
                }
        }
        .onChangeCompat(of: mapPostProbe?.id) { _ in updateMapActivity() }
        .onChange(of: viewModel.postLocationLibrary.coverage.revision) { _, _ in
            refreshMapPostPinCoverage()
            initializeEditablePostPreview()
        }
        .onChange(of: viewModel.postLocationLibrary.revision) { _, _ in
            if environment.backend == nil { configureEditablePostStore() }
        }
        .onChange(of: viewModel.publishableLiveLocation?.timestamp) { _, _ in refreshMapPostPinCoverage() }
        .onChange(of: showsPostPlacementArea, initial: true) { _, visible in
            if visible { refreshMapPostPinCoverage() }
        }
    }

    @ViewBuilder
    private var mapPostEditingOverlay: some View {
        if usesHomePostMap, mapPostProbe != nil,
           editablePostMapSnapshot.hasSelection || (usesNotebookPrototype && isEditablePostSheetMounted) {
            EmptyView()
        } else {
            mapPostNamingOverlay
        }
    }

    @ViewBuilder
    private var mapPostNamingOverlay: some View {
        if let probe = mapPostProbe, publishDestination == nil {
            MapPostDroppedPinCard(isAllowed: isMapPostPinAllowed(probe),
                hasLiveLocation: viewModel.publishableLiveLocation != nil,
                asksForPlaceName: !usesNotebookPrototype, name: $mapPostPinName,
                onRecord: { finishMapPostProbe() }, onCancel: dismissMapPostProbe)
                .padding(.horizontal, 12).padding(.bottom, 12)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var feedbackOverlay: some View {
        ZStack {
            if let feedback = savedPlaceFeedback {
                MapTalkPOIFeedbackOverlay(
                    placeName: feedback.placeName,
                    audience: feedback.audience,
                    onSkip: { savedPlaceFeedback = nil },
                    onSave: { endorsement, customEmoji, comment in
                        if let backend = environment.backend {
                            try await backend.savePOIFeedback(memoryID: feedback.memoryID,
                                endorsement: endorsement, customEmoji: customEmoji, comment: comment)
                        } else if !environment.myMapArchive.updatePOIFeedback(
                            checkInID: feedback.memoryID, endorsement: endorsement, customEmoji: customEmoji, comment: comment) {
                            throw BackendClientError.message("This check-in is no longer available.")
                        }
                        savedPlaceFeedback = nil
                    }
                )
                .id(feedback.memoryID)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: savedPlaceFeedback?.memoryID)
    }

    private var mapContent: some View {
        GeometryReader { geometry in mapCanvas(geometry) }
    }

    private func mapCanvas(_ geometry: GeometryProxy) -> some View {
            let journeyNamespace = focusedJourneyHeader != nil ? heroNamespace : nil
            let journeyStoryItems: (JourneyPost) -> [RealStoriesRow.StoryItem] = { journey in
                MapJourneyScope(
                    journey: journey,
                    userProvider: viewModel.user(for:)
                )
                .storyItems
            }

            // The rail is a stable public feed snapshot. Map search results
            // live in `ratedPOIs` and never decide membership here.
            let allProfileStoryItems = viewModel.activeFeedItems
            let baseStoryItems = rootStoryItems
            let allFriendGroups = usesFriendStories ? friendStoryGroups : []
            let friendGroups = showsSocialFeedPreview
                ? previewGroups(allFriendGroups, posts: false) : allFriendGroups
            let postGroups = showsSocialFeedPreview ? postFeedGroups : []
            let recommendedPage = usesHomePostMap
                ? postGroups.flatMap(\.pages).first {
                    $0.id == postRecommendations.recommendedPageID &&
                        !editablePostMapSnapshot.suppressedNotebookSourceIDs.contains($0.memoryID)
                } : nil
            let recommendedPost: RealPost? = {
                guard let recommendedPage, case let .reel(post) = recommendedPage.content else { return nil }
                return post
            }()
            let previewPage = postPreviewPage(in: postGroups)
            let previewPost: RealPost? = {
                guard let page = previewPage, case let .reel(post) = page.content else { return nil }
                return post
            }()
            let postSurfaceMounted = cardPresentation.mountedFlow == .posts
            let postSurfaceReturning = cardPresentation.closingContent?.flow == .posts
            let canOfferMapRecommendation = usesHomePostMap && mapWorkEnabled
                && !cardPresentation.isMounted && recommendedPage == nil
                && focusedJourneyHeader == nil && publishDestination == nil && mapPostProbe == nil
                && !isActivityPresented && !isActivityOverExperiencePresented
            let hasPostPreviewEntry = showsSocialFeedPreview && (postSurfaceMounted
                || previewPage != nil || viewModel.postFeedIssue != nil || viewModel.isLoadingPosts)
            let showsPostPreviewEntry = hasPostPreviewEntry && mapWorkEnabled
                && (!postSurfaceMounted || postSurfaceReturning)
                && (!experiencePresentation.isExpanded || postSurfaceReturning)
                && !experiencePresentation.isResettingPresentation && focusedJourneyHeader == nil
                && publishDestination == nil && !isActivityPresented
                && !isActivityOverExperiencePresented

            let focusedStoryItems = focusedJourneyHeader.map(journeyStoryItems) ?? []
            let nestedStoryJourney: JourneyPost? = {
                guard case let .bubble(scope)? = friendStoryNavigation.routes.last?.content else { return nil }
                return scope.journey
            }()
            let renderedJourney = focusedJourneyHeader ?? nestedStoryJourney

            let storyItems = focusedJourneyHeader == nil ? baseStoryItems : focusedStoryItems
            let profilePlaceGroups = viewModel.isUserScope && focusedJourneyHeader == nil
                ? PostPlaceGrouping.groups(storyItems.compactMap {
                    if case let .real(post) = $0.source { return post }
                    return nil
                }, mode: .aggregate) : []
            let railItems = profileRailItems(storyItems, groups: profilePlaceGroups)
            let railSelection = profilePlaceGroups.first { group in
                group.posts.contains { $0.id == selectedStoryId }
            }?.posts.first?.id ?? selectedStoryId
            let currentPostPlaceGroup: PostPlaceGroup? = {
                guard isBrowsingPostPreview, friendStoryNavigation.routes.isEmpty,
                      let session = friendStoryNavigation.session else { return nil }
                return PostPlaceGrouping.groups(session.pagesInPostOrder.compactMap {
                    if case let .reel(post) = $0.content { return post }
                    return nil
                }, mode: .consecutive).first { group in
                    group.posts.contains { $0.id == session.currentPage?.memoryID }
                }
            }()
            let personalPins = homePinLayer(insideBubble: renderedJourney != nil)
            let storyItemForPOI: (RatedPOI) -> RealStoriesRow.StoryItem? = { rated in
                storyItems.first { item in
                    if case let .poi(group) = item.source {
                        return group.ratedPOI.id == rated.id
                    }
                    return false
                }
            }
            let isStoryUnseen: (RealStoriesRow.StoryItem) -> Bool = { item in
                if case let .poi(group) = item.source {
                    return group.unreadCandidateKeys.contains { storyReadStore.isViewed($0) == false }
                }
                return item.isFresh && storyReadStore.isViewed(item.readKey) == false
            }
            let isPOIUnseen: (RatedPOI) -> Bool = { rated in
                guard let item = storyItemForPOI(rated) else { return false }
                return isStoryUnseen(item)
            }
            let visiblePlaces = viewModel.mapRenderPOIs(
                retaining: selectedStoryId,
                selectedMapPOI: selectedStandalonePOI
            )
            let pinProjection = personalPins.project(recent: visiblePlaces, historical: viewModel.friendFootprints,
                                                     isUnseen: isPOIUnseen)
            let mapRatedPOIs = pinProjection.recent
            let mapFootprints = pinProjection.historical
            let selectedPinID = personalPins.selectedPinID(for: friendStoryMapSelection ?? selectedStoryId)
            // Home shows only the currently browsed Post stop. It never adds
            // the whole historical Posts feed to the map.
            let browsedMapReels = viewModel.isUserScope ? viewModel.mapRenderReels(
                retaining: selectedStoryId,
                selectedMapReel: selectedStandaloneReel
            ) : currentPostPlaceGroup?.posts ?? []
            let mapReels: [RealPost] = {
                if mapPostProbe != nil { return [] }
                guard usesHomePostMap else { return browsedMapReels }
                let recentIDs = Set(postRecommendations.recentPostIDs)
                let recent = postGroups.flatMap(\.pages).compactMap { page -> RealPost? in
                    guard recentIDs.contains(page.memoryID), case let .reel(post) = page.content else { return nil }
                    return post
                }
                let current: [RealPost]
                if isBrowsingPostPreview, case let .reel(post)? = friendStoryNavigation.session?.currentPage?.content {
                    current = [post]
                } else { current = [] }
                var ids = Set<UUID>()
                return (recent + current + (recommendedPost.map { [$0] } ?? []))
                    .filter { ids.insert($0.id).inserted }
                    .filter { post in
                        !usesHomePostMap || (!editablePostMapSnapshot.recordIDs.contains(post.id)
                            && !editablePostMapSnapshot.suppressedNotebookSourceIDs.contains(post.id))
                    }
            }()
            let friendFootprintTopExclusion = MapTalkTopChromeLayout.height(
                safeAreaTop: geometry.safeAreaInsets.top,
                showsStories: usesFriendStories && focusedJourneyHeader == nil
                    ? !friendGroups.isEmpty : !storyItems.isEmpty
            )
            // Pinned places are permanent primary markers. Only ordinary
            // footprints compete for the map's available history slots.
            let friendFootprintLayoutRevision = mapFootprints.map { footprint in
                MapMarkerLayoutRevision(
                    id: footprint.id,
                    latitude: footprint.coordinate.latitude,
                    longitude: footprint.coordinate.longitude,
                    weight: footprint.friendIDs.count
                )
            }
            let currentLocationLayoutRevision = viewModel.userCoordinate.map { coordinate in
                [
                    MapMarkerLayoutRevision(
                        id: "current-location",
                        latitude: coordinate.latitude,
                        longitude: coordinate.longitude,
                        weight: 0
                    )
                ]
            } ?? []
            let primaryPins = personalPins.pins
            let primaryPlaceCoordinates = mapRatedPOIs.map(\.poi.coordinate)
                + primaryPins.map(\.coordinate) + [viewModel.userCoordinate].compactMap { $0 }
            let primaryMarkerLayoutRevision = mapReels.map { real in
                MapMarkerLayoutRevision(
                    id: "reel-\(real.id)",
                    latitude: real.center.latitude,
                    longitude: real.center.longitude,
                    weight: 0
                )
            } + mapRatedPOIs.map { rated in
                MapMarkerLayoutRevision(
                    id: "poi-\(rated.id)",
                    latitude: rated.poi.coordinate.latitude,
                    longitude: rated.poi.coordinate.longitude,
                    weight: 0
                )
            } + primaryPins.map { pin in
                MapMarkerLayoutRevision(id: "pin-\(pin.id)", latitude: pin.latitude,
                                        longitude: pin.longitude, weight: 0)
            } + currentLocationLayoutRevision

            let activityEvents = MapTalkActivityFeed.events(
                reals: viewModel.activityReels,
                ratedPOIs: viewModel.activityPOIs,
                bubbles: environment.myMapArchive.publicBubbleCatalog
                    + environment.myMapArchive.legacyJourneyCatalog,
                currentUserID: environment.myMapArchive.currentUserID,
                userProvider: viewModel.user(for:)
            )
            let unreadActivityCount = activityEvents.reduce(into: 0) { count, event in
                if viewedActivityIDs.contains(event.id) == false {
                    count += 1
                }
            }

            let storyItemIds = storyItems.map(\.id)
            // Map/profile selection still uses this pager. Home story swipes
            // must not merge every place's history for an unused legacy pager.
            let makeSequenceItems = {
                storyItems.map { item -> ExperienceDetailView.SequencePager.Item in
                    switch item.source {
                    case let .real(real):
                        return ExperienceDetailView.SequencePager.Item(
                            id: real.id,
                            mode: .real(real, viewModel.user(for: real.userId))
                        )
                    case let .poi(group):
                        return ExperienceDetailView.SequencePager.Item(
                            id: group.id,
                            mode: .poi(focusedJourneyHeader == nil
                                ? viewModel.publicPlaceDetails(id: group.id) ?? group.ratedPOI
                                : group.ratedPOI)
                        )
                    case let .journey(journey):
                        return ExperienceDetailView.SequencePager.Item(
                            id: journey.id,
                            mode: .journey(journey)
                        )
                    }
                }
            }
            let baseControlsPadding = ControlsLayout.basePadding(for: geometry)
            // Both floating controls use the same card edge and breathing
            // room. Neither should reserve the tab bar's height twice.
            let previewControlsPadding: CGFloat = {
                let accessoryHeight = friendStoryNavigation.isActive
                    && (!isBrowsingPostPreview || friendStoryNavigation.isBrowsingBubble)
                    ? FriendStoryLayout.floatingHeight : 0
                guard showsSocialFeedPreview else {
                    return ControlsLayout.previewPadding(for: geometry,
                        fraction: activePreviewFraction) + accessoryHeight
                }
                // Both root systems share one dock. No native-frame feedback,
                // estimated→measured corrections, or chasing the resizing card.
                let headerFraction = FriendStoryLayout.floatingHeight / max(1, geometry.size.height)
                let fraction = friendStoryNavigation.isBrowsingBubble
                    ? ControlsLayout.postPreviewFraction + headerFraction
                    : max(ControlsLayout.postPreviewFraction,
                          ControlsLayout.previewFraction + headerFraction)
                return max(baseControlsPadding,
                    ControlsLayout.previewPadding(for: geometry, fraction: fraction)
                    - geometry.safeAreaInsets.bottom * (1 - fraction) + 12)
            }()
            let collapseDetent = {
                experiencePresentation.collapseToCompact()
            }
            let storyItemForReal: (RealPost) -> RealStoriesRow.StoryItem? = { real in
                storyItems.first { item in
                    if case let .real(candidate) = item.source {
                        return candidate.id == real.id
                    }
                    return false
                }
            }
            let storyItemForId: (UUID) -> RealStoriesRow.StoryItem? = { id in
                if let match = storyItems.first(where: { $0.id == id }) {
                    return match
                }
                return nil
            }
            let markStoryReadKeyViewed: (String) -> Void = { key in
                withAnimation(.easeOut(duration: 0.14)) {
                    storyReadStore.markViewed(key)
                }
            }
            let markStoryReadKeysViewed: ([String]) -> Void = { keys in
                withAnimation(.easeOut(duration: 0.14)) {
                    storyReadStore.markViewed(keys)
                }
            }
            let isPOIContributorUnseen: ([String]) -> Bool = { keys in
                keys.contains { storyReadStore.isViewed($0) == false }
            }
            let activityContent = MapTalkActivityFlow(
                events: activityEvents,
                reals: viewModel.activityReels,
                places: viewModel.activityPOIs,
                journeyProvider: viewModel.journey(for:),
                userProvider: viewModel.user(for:),
                onPOIContributorViewed: markStoryReadKeysViewed,
                isPOIContributorUnseen: isPOIContributorUnseen
            ) {
                viewedActivityIDs.formUnion(activityEvents.map(\.id))
            }
            let flushPendingViewedStory: (String?) -> Void = { excludingKey in
                guard let pendingKey = pendingViewedStoryKey,
                      pendingKey != excludingKey else {
                    return
                }
                pendingViewedStoryKey = nil
                markStoryReadKeyViewed(pendingKey)
            }
            let isRealUnseen: (RealPost) -> Bool = { real in
                guard let item = storyItemForReal(real) else { return false }
                return isStoryUnseen(item)
            }

            let presentSequenceIfNeeded: (Bool) -> Void = { shouldPresent in
                guard storyItems.isEmpty == false else { return }
                let wasActive = experiencePresentation.isPresented
                guard shouldPresent || wasActive else { return }
                let nonce = (shouldPresent || activeExperience?.sequenceNonce == nil)
                    ? UUID()
                    : (activeExperience?.sequenceNonce ?? UUID())
                activeExperience = .sequence(nonce: nonce)
                configureProfileCardHeight()
                if shouldPresent {
                    experiencePresentation.presentNewContent()
                }
            }

            let selectStoryItem: (RealStoriesRow.StoryItem, Bool, Bool, RegionChangeCause?) -> Void = { item, shouldPresent, shouldFocus, overrideCause in
                if isProfilePostBrowsing, focusedJourneyHeader == nil {
                    if case let .poi(group) = item.source {
                        flushPendingViewedStory(nil)
                        openProfilePlace(group.ratedPOI, focus: shouldFocus)
                        return
                    }
                    // An explicit Post selection replaces a temporary peek;
                    // its later dismissal must not restore an older Post.
                    profilePlacePreview = nil
                }
                viewModel.cancelPendingLocationFocus()
                poiOverviewID = nil
                flushPendingViewedStory(item.readKey)
                viewModel.retainActiveFeedItem(id: item.id)
                selectedFriendFootprintID = nil
                selectedStoryId = item.id
                if shouldPresent || experiencePresentation.isPresented {
                    if case .poi = item.source {
                        pendingViewedStoryKey = nil
                    } else {
                        pendingViewedStoryKey = item.isFresh ? item.readKey : nil
                    }
                }
                switch item.source {
                case let .real(real):
                    let previousSelection = selectedRealId
                    let previousPost = storyItems.compactMap { item -> RealPost? in
                        if case let .real(post) = item.source, post.id == previousSelection { return post }
                        return nil
                    }.first
                    let samePlace = focusedJourneyHeader == nil && (previousPost.map {
                        $0.userId == real.userId && PostPlaceGrouping.placeKey(for: $0) != nil
                            && PostPlaceGrouping.placeKey(for: $0) == PostPlaceGrouping.placeKey(for: real)
                    } ?? false)
                    selectedRealId = real.id
                    if let overrideCause {
                        pendingRegionCause = overrideCause
                    } else if previousSelection == real.id {
                        pendingRegionCause = .other
                    } else if previousSelection == nil && pendingRegionCause == .initial {
                        pendingRegionCause = .initial
                    } else {
                        pendingRegionCause = .real
                    }
                    if shouldFocus && !samePlace {
                        viewModel.focus(on: real)
                    }
                case let .poi(group):
                    if let overrideCause {
                        pendingRegionCause = overrideCause
                    } else if pendingRegionCause == .initial {
                        pendingRegionCause = .initial
                    } else {
                        pendingRegionCause = .poi
                    }
                    selectedRealId = nil
                    if shouldFocus {
                        viewModel.focus(on: group.ratedPOI)
                    }
                case let .journey(journey):
                    if let overrideCause {
                        pendingRegionCause = overrideCause
                    } else if pendingRegionCause == .initial {
                        pendingRegionCause = .initial
                    } else {
                        pendingRegionCause = .journey
                    }
                    selectedRealId = nil
                    if shouldFocus {
                        viewModel.focus(on: journey)
                    }
                }
                presentSequenceIfNeeded(shouldPresent)
            }

            let handleJourneyTap: (JourneyPost, Bool, JourneyPost?) -> Void = { journey, presentSheet, parent in
                profilePlacePreview = nil
                viewModel.cancelPendingLocationFocus()
                poiOverviewID = nil
                selectedFriendFootprintID = nil
                let isTappingCurrentFocusedJourney = (focusedJourneyHeader?.id == journey.id)
                if experiencePresentation.isPresented,
                   experiencePresentation.isExpanded,
                   isTappingCurrentFocusedJourney == false {
                    experiencePresentation.collapseToCompact()
                    if case .sequence = activeExperience {
                        activeExperience = .sequence(nonce: activeExperience?.sequenceNonce ?? UUID())
                    }
                }
                if focusedJourneyHeader == nil {
                    switch activeExperience {
                    case let .real(real, _):
                        journeyEntry = .reel(real)
                    case let .poi(rated, _):
                        journeyEntry = .poi(rated)
                    default:
                        if let identifier = selectedStoryId ?? selectedRealId {
                            journeyEntry = .feedItem(identifier)
                        } else {
                            journeyEntry = nil
                        }
                    }
                }
                if let parent, parent.id != journey.id {
                    journeyStack.append(parent)
                }
                focusedJourneyHeader = journey
                selectedStoryId = journeyStoryItems(journey).first?.id
                if presentSheet,
                   let firstItem = journeyStoryItems(journey).first {
                    flushPendingViewedStory(firstItem.readKey)
                    pendingViewedStoryKey = firstItem.isFresh ? firstItem.readKey : nil
                }
                suppressJourneySelectionUpdate = true
                reelAlignTrigger &+= 1
                if let target = journeyBoundingTarget(
                    for: journey,
                    size: geometry.size,
                    safeAreaBottom: geometry.safeAreaInsets.bottom
                ) {
                    pendingRegionCause = .journey
                    flightController.cancelActiveTransition()
                    withAnimation(.easeInOut(duration: 0.35)) {
                        cameraPosition = .camera(
                            MapCamera(
                                centerCoordinate: target.region.center,
                                distance: target.distance,
                                heading: 0,
                                pitch: 0
                            )
                        )
                    }
                    currentRegion = target.region
                } else {
                    viewModel.focus(on: journey)
                }
                if presentSheet {
                    if isTappingCurrentFocusedJourney,
                       experiencePresentation.isPresented,
                       experiencePresentation.isExpanded {
                        // Already on this journey in large sheet: refresh data but keep detent.
                        activeExperience = .sequence(nonce: activeExperience?.sequenceNonce ?? UUID())
                    } else {
                        activeExperience = .sequence(nonce: UUID())
                        configureProfileCardHeight()
                        experiencePresentation.presentNewContent()
                    }
                }

            }

            let focusJourneyFromBreadcrumb: (JourneyPost) -> Void = { journey in
                if let index = journeyStack.firstIndex(where: { $0.id == journey.id }) {
                    journeyStack = Array(journeyStack.prefix(upTo: index))
                }
                handleJourneyTap(journey, true, nil)
            }

            let ensureSelectionIfNeeded: () -> Void = {
                if case .personalPin = activeExperience { return }
                if viewModel.isUserScope, case .poi = activeExperience { return }
                if storyItems.isEmpty {
                    selectedStoryId = nil
                    selectedRealId = nil
                    return
                }
                if let currentId = selectedStoryId,
                   let currentItem = storyItemForId(currentId) {
                    if case let .real(real) = currentItem.source {
                        selectedRealId = real.id
                    } else {
                        selectedRealId = nil
                    }
                } else {
                    selectedStoryId = nil
                    selectedRealId = nil
                }
            }

            let applyInitialStorySelectionIfNeeded: () -> Void = {
                guard didApplyInitialStorySelection == false,
                      let initialStoryId,
                      let item = storyItemForId(initialStoryId)
                        ?? (viewModel.isUserScope ? allProfileStoryItems.first { $0.id == initialStoryId } : nil) else {
                    return
                }
                didApplyInitialStorySelection = true
                selectStoryItem(item, true, true, .initial)
                reelAlignTrigger &+= 1
            }

            // A stable native surface contains replaceable content. Each flow
            // still owns its detent/callback revision, not the other's state.
            let experienceSheet: (MapTalkFeedPresentation, MapExperiencePresentation) -> AnyView = { flow, presentation in
                let revision = presentation.contentRevision
                let contentIdentity = MapTalkCardContentIdentity(flow: flow, revision: revision)
                let isCurrent: () -> Bool = {
                    cardPresentation.activeFlow == flow
                        && presentation.contentRevision == revision
                }
                let isExpanded = presentation.isExpanded
                let shouldAnimateSelection = isExpanded == false

                let content: AnyView = {
                    @MainActor func makePlaceCard(_ place: RatedPOI) -> AnyView {
                        AnyView(ExperienceDetailView(mode: .poi(place), isExpanded: isExpanded,
                            usesUpdatedPOIStyle: true,
                            poiBrowsingUserID: viewModel.scopedUser?.id,
                            onCollapsedTap: presentation.expand,
                            userProvider: viewModel.user(for:),
                            onPOIContributorViewed: markStoryReadKeysViewed,
                            isPOIContributorUnseen: isPOIContributorUnseen)
                            .environment(\.allowsPersonalPOIPinning, personalPins.store != nil)
                            .environment(\.personalPOIHistoryChronological,
                                viewModel.isUserScope && focusedJourneyHeader == nil))
                    }
                    @MainActor func placeCard(_ rated: RatedPOI) -> AnyView {
                        if MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: viewModel.isUserScope,
                                                               isInsideBubble: focusedJourneyHeader != nil) {
                            return AnyView(PublicPOIPlaceHistoryHost(place: rated, isExpanded: isExpanded,
                                isActive: mapWorkEnabled && isCurrent(), content: makePlaceCard))
                        }
                        return makePlaceCard(rated)
                    }
                    if friendStoryNavigation.isActive {
                        return AnyView(FriendStoryFlow(
                            navigation: friendStoryNavigation,
                            detent: Binding(get: { presentation.detent }, set: { presentation.detent = $0 }),
                            compactDetent: presentation.compactDetent,
                            viewedKeys: storyReadStore.viewedKeys,
                            userProvider: viewModel.user(for:),
                            journeyProvider: viewModel.journey(for:),
                            placeProvider: friendStoryPlace,
                            captureCamera: friendStoryMapSnapshot,
                            restoreCamera: restoreFriendStoryCamera,
                            focusPage: { page in
                                guard isCurrent() else { return }
                                focusFriendStoryPage(page, geometry: geometry)
                            },
                            focusContent: { mode in
                                guard isCurrent() else { return }
                                focusFriendStoryContent(mode, geometry: geometry)
                            },
                            onRead: { key in
                                storyReadStore.markViewed(key)
                                guard usesHomePostMap, flow == .posts, isCurrent(),
                                      friendStoryNavigation.routes.isEmpty,
                                      let page = friendStoryNavigation.session?.currentPage,
                                      page.readKey == key else { return }
                                postRecommendations.markViewed(pageID: page.id)
                            },
                            onClose: {
                                guard isCurrent() else { return }
                                // Keep the current card mounted until native
                                // dismissal completes, then restore the map.
                                cardPresentation.dismiss(preservingDetent: true)
                            },
                            allowsPlayback: mapWorkEnabled && isCurrent() && !isActivityOverExperiencePresented,
                            feedPresentation: flow,
                            readDwellMilliseconds: usesHomePostMap && flow == .posts ? 1_200 : 400,
                            showsBubbleProgress: !viewModel.isUserScope,
                            hasMorePosts: viewModel.hasMorePosts,
                            isLoadingPosts: viewModel.isLoadingPosts,
                            postFeedIssue: viewModel.postFeedIssue,
                            onRetryPosts: viewModel.loadMorePosts
                        ))
                    }
                    switch activeExperience {
                    case let .sequence(nonce):
                        let sequenceItems = makeSequenceItems()
                        if sequenceItems.isEmpty == false {
                            let pager = ExperienceDetailView.SequencePager(items: sequenceItems)
                            let selectionBinding: Binding<UUID>
                            if focusedJourneyHeader != nil {
                            selectionBinding = Binding<UUID>(
                                get: {
                                    if let current = selectedStoryId,
                                       sequenceItems.contains(where: { $0.id == current }) {
                                        return current
                                    }
                                    return sequenceItems.first!.id
                                },
                                set: { newValue in
                                    guard isCurrent() else { return }
                                    if suppressJourneySelectionUpdate {
                                        suppressJourneySelectionUpdate = false
                                        return
                                    }
                                    guard newValue != selectedStoryId else { return }
                                    selectedStoryId = newValue
                                    if let item = storyItemForId(newValue) {
                                        selectStoryItem(item, false, true, nil)
                                    }
                                    reelAlignTrigger += 1
                                }
                            )
                        } else {
                                selectionBinding = Binding<UUID>(
                                    get: {
                                        if let current = selectedStoryId,
                                           sequenceItems.contains(where: { $0.id == current }) {
                                            return current
                                        }
                                        return sequenceItems.first!.id
                                    },
                                    set: { newValue in
                                        guard isCurrent() else { return }
                                        guard newValue != selectedStoryId else { return }
                                        guard let item = storyItemForId(newValue) else { return }
                                        if shouldAnimateSelection {
                                            selectStoryItem(item, false, true, nil)
                                        } else {
                                            let staysAtSamePlace = profilePlaceGroups.contains { group in
                                                group.posts.contains { $0.id == selectedStoryId }
                                                    && group.posts.contains { $0.id == newValue }
                                            }
                                            selectStoryItem(item, false, false, .other)
                                            if !staysAtSamePlace, let region = region(for: item) {
                                                currentRegion = region
                                                cameraPosition = .region(region)
                                            }
                                        }
                                        reelAlignTrigger += 1
                                    }
                                )
                            }

                            return AnyView(
                                MapExperienceCapsule(
                                    pager: pager,
                                    selection: selectionBinding,
                                    isExpanded: isExpanded,
                                    usesClassicPostPreview: viewModel.isUserScope,
                                    usesUpdatedPOIStyle: true,
                                    poiBrowsingUserID: viewModel.scopedUser?.id,
                                    // Personal map pins open the same media slice
                                    // as list entries, not the visitor overview.
                                    poiOverviewID: viewModel.isUserScope ? nil : poiOverviewID,
                                    onCollapsedTap: presentation.expand,
                                    journeyProvider: viewModel.journey(for:),
                                    userProvider: viewModel.user(for:),
                                    onJourneyAvatarStackTap: { journey in
                                        handleJourneyTap(journey, true, focusedJourneyHeader)
                                    },
                                    onPOIContributorViewed: markStoryReadKeysViewed,
                                    isPOIContributorUnseen: isPOIContributorUnseen,
                                    postPlaceGroups: profilePlaceGroups
                                )
                                .environment(\.personalPOIHistoryChronological,
                                             viewModel.isUserScope && focusedJourneyHeader == nil)
                                .id(nonce)
                            )
                        } else {
                            return AnyView(EmptyView())
                        }
                    case let .poi(rated: rated, nonce: nonce):
                        return AnyView(
                            placeCard(rated)
                            .id("\(rated.id)-\(nonce)")
                        )
                    case let .personalPin(pin, publicPlace, ownerID, nonce):
                        guard ownerID == environment.currentUser.id, !viewModel.isUserScope,
                              focusedJourneyHeader == nil else { return AnyView(EmptyView()) }
                        let canonicalID: (UUID) -> UUID = { environment.backend?.canonicalPlaceID(for: $0) ?? $0 }
                        let placeID = canonicalID(pin.id)
                        let local: () -> AnyView = {
                            AnyView(PersonalPinLocalHistory(pin: pin, ownerID: ownerID,
                                archive: environment.myMapArchive, canonicalID: canonicalID, content: makePlaceCard)
                                .environment(\.privateCheckInViewerID, ownerID))
                        }
                        // A pin persists after its public marker has left the feed.
                        // Fetch by place identity, never by an owner's private visits.
                        let preview = environment.backend == nil ? viewModel.publicPlaceDetails(id: placeID) : publicPlace
                        return AnyView(PublicPOIPlaceHistoryHost(placeID: placeID, preview: preview,
                            isExpanded: isExpanded, isActive: mapWorkEnabled && isCurrent(),
                            localPinFallback: local, content: makePlaceCard).id(nonce))
                    case let .real(real: real, nonce: nonce):
                        let pager = ExperienceDetailView.SequencePager(
                            items: [
                                .init(
                                    id: real.id,
                                    mode: .real(real, viewModel.user(for: real.userId))
                                )
                            ]
                        )
                        return AnyView(
                            ExperienceDetailView(
                                sequencePager: pager,
                                selection: .constant(real.id),
                                isExpanded: isExpanded,
                                usesClassicPostPreview: viewModel.isUserScope,
                                onCollapsedTap: presentation.expand,
                                onJourneyAvatarStackTap: { journey in
                                    handleJourneyTap(journey, true, focusedJourneyHeader)
                                },
                                journeyProvider: viewModel.journey(for:),
                                userProvider: viewModel.user(for:)
                            )
                            .id("\(real.id)-\(nonce)")
                        )
                    case let .friendPlace(rated: rated, sourceID: sourceID, nonce: nonce):
                        return AnyView(
                            placeCard(rated)
                            .accessibilityIdentifier("maptalk.friend-place-preview")
                            .id("\(sourceID)-\(nonce)")
                        )
                    default:
                        return AnyView(EmptyView())
                    }
                }()

                return AnyView(content
                    .id(contentIdentity)
                    .environment(\.canControlCardMotion, isCurrent)
                    .environment(\.friendStoryPlaybackEnabled, mapWorkEnabled)
                    .environment(\.snapshotPostAuthority, SharedPostAuthority(focusedJourneyHeader))
                    .environment(\.experienceLiveMediaHydrationEnabled, focusedJourneyHeader == nil)
                    .environment(\.backendSafetyMenuTrailingInset, profilePlacePreview == nil ? 16 : 66)
                    .modifier(MapTalkScopedSheetChrome(isProfile: viewModel.isUserScope,
                                                     profileMotion: profileCardMotion,
                                                     homeMotion: cardPresentation.motion,
                                                     presentation: presentation,
                                                     navigation: friendStoryNavigation,
                                                     feedPresentation: flow))
                    .modifier(ProfileMapCardBackground(isEnabled: viewModel.isUserScope,
                                                       isPost: profileShowsPostCard))
                    .overlay(alignment: .topTrailing) {
                        if viewModel.isUserScope, profilePlacePreview != nil {
                            Button {
                                if !restoreProfilePostAfterPlace() {
                                    cardPresentation.dismiss(preservingDetent: true)
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 30, height: 30)
                                    .background(.regularMaterial, in: Circle())
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 12)
                            .padding(.trailing, 12)
                            .accessibilityLabel(profilePlacePreview?.returnPostID == nil
                                ? "Back to map" : "Back to post")
                            .accessibilityIdentifier("profile.place.close")
                        }
                    }
                    .fullScreenCover(isPresented: $isActivityOverExperiencePresented) {
                        activityContent
                            .presentationBackground(Color(.systemBackground))
                    })
            }

            let finishExperienceSheet: (MapTalkFeedPresentation) -> Void = { flow in
                guard cardPresentation.didDismiss(flow) == false else { return }
                if viewModel.isUserScope {
                    if restoreProfilePostAfterPlace() { return }
                    activeExperience = nil
                    poiOverviewID = nil
                }
                // Closing a feed leaves the map at the last browsed location.
                // Only returning from a nested detail restores its parent camera.
                if friendStoryNavigation.isActive { finishFriendStory(restoreMap: false) }
                flushPendingViewedStory(nil)
                selectedRealId = nil
                selectedStoryId = focusedJourneyHeader != nil ? storyItems.first?.id : nil
                selectedFriendFootprintID = nil
                viewModel.releaseRetainedActiveFeedItem()

                if flow == .personStory { poiTransitionSourceID = nil }
                presentQueuedPublisherIfNeeded()
            }

            let nativeCanvas = MapReader { mapProxy in
                    let refreshFootprints: (MKCoordinateRegion) -> Void = { region in
                        refreshFriendFootprintVisibility(using: mapProxy, canvasSize: geometry.size,
                            topChromeBottom: friendFootprintTopExclusion, region: region,
                            footprints: mapFootprints, primaryCoordinates: primaryPlaceCoordinates,
                            selectedFootprintID: selectedFriendFootprintID)
                    }
                    let showsRecommendationPointer = usesHomePostMap && mapWorkEnabled
                        && recommendedPage?.coordinate != nil && !cardPresentation.isMounted
                        && focusedJourneyHeader == nil && publishDestination == nil && mapPostProbe == nil
                        && !isActivityPresented
                    let updateRecommendationCamera: (MapCamera, MKCoordinateRegion?, Bool) -> Void = { camera, region, force in
                        guard usesHomePostMap else { return }
                        recommendationCamera.observe(camera, region: region, force: force,
                            projectsPointer: showsRecommendationPointer) {
                            recommendedPage?.coordinate.flatMap {
                                mapProxy.convert($0, to: .global) ?? mapProxy.convert($0, to: .local).map {
                                    let origin = geometry.frame(in: .global).origin
                                    return CGPoint(x: $0.x + origin.x, y: $0.y + origin.y)
                                }
                            }
                        }
                    }
                    let selectFriendFootprint: (MapTalkFriendFootprint) -> Void = { tapped in
                        cardPresentation.perform(in: .personStory) {
                            poiTransitionSourceID = .footprint(tapped.id)
                            finishFriendStory(restoreMap: false)
                            viewModel.cancelPendingLocationFocus()
                            let nextID = FriendFootprintTapSelectionPolicy.nextID(
                                tappedID: tapped.id,
                                selectedID: selectedFriendFootprintID,
                                visibleFootprints: mapFootprints
                            )
                            let footprint = mapFootprints.first {
                                $0.id == nextID
                            } ?? tapped

                            flushPendingViewedStory(nil)
                            viewModel.releaseRetainedActiveFeedItem()
                            selectedRealId = nil
                            selectedStoryId = nil
                            let feedback = UISelectionFeedbackGenerator()
                            feedback.prepare()
                            feedback.selectionChanged()
                            withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                                selectedFriendFootprintID = footprint.id
                            }
                            keepFriendFootprintVisible(
                                footprint: footprint,
                                projectedPoint: mapProxy.convert(
                                    footprint.coordinate,
                                    to: .local
                                ),
                                using: mapProxy,
                                canvasSize: geometry.size,
                                topChromeBottom: friendFootprintTopExclusion
                            )
                            activeExperience = .friendPlace(
                                rated: footprint.ratedPOI,
                                sourceID: footprint.id,
                                nonce: UUID()
                            )
                            experiencePresentation.presentNewContent()
                        }
                    }

                    let position = Binding<MapCameraPosition>(get: { cameraPosition }, set: { position in
                        // A fresh native binding write identifies an actual
                        // map gesture. Reading positionedByUser later in camera
                        // callbacks can instead describe a much earlier pan.
                        if position.positionedByUser {
                            flightController.cancelActiveTransition()
                            if editablePostFolderID != nil, !editablePostDrag.isActive {
                                postEditor.closeFolder()
                            }
                        }
                        cameraPositionStore.observeNativePosition(position)
                    })
                    let layers = makeMapLayers {
                        if showsPostPlacementArea {
                            ForEach(mapPostPinCoverage.polygons) { part in
                                if usesNotebookPrototype {
                                    // Keep the eligibility edge legible over both water and road labels.
                                    MapPolygon(part.polygon)
                                        .foregroundStyle(.clear)
                                        .stroke(.white.opacity(0.9), lineWidth: 4)
                                }
                                MapPolygon(part.polygon)
                                    .foregroundStyle(Color(red: 0.23, green: 0.70, blue: 0.55)
                                        .opacity(usesNotebookPrototype ? 0.20 : 0.12))
                                    .stroke(Color(red: 0.17, green: 0.49, blue: 0.38)
                                        .opacity(usesNotebookPrototype ? 0.95 : 0.60),
                                        lineWidth: usesNotebookPrototype ? 2 : 1)
                            }
                        }
                        if renderedJourney == nil,
                           viewModel.isUserScope == false,
                           let friendFootprintVisibility {
                            FriendFootprintOverlay(
                                footprints: mapFootprints,
                                selectedID: selectedFriendFootprintID,
                                visibility: friendFootprintVisibility,
                                allowsCompactActivation: {
                                    friendFootprintInteractionGate.allowsCompactTap()
                                },
                                onTap: selectFriendFootprint,
                                poiTransitionNamespace: cardEntryTransitionNamespace
                            )
                        }

                        MapOverlays(
                            ratedPOIs: renderedJourney?.pois ?? mapRatedPOIs,
                            reals: renderedJourney?.reels ?? mapReels,
                            journeys: [],
                            userCoordinate: renderedJourney == nil ? viewModel.userCoordinate : nil,
                            heroNamespace: journeyNamespace,
                            useTimelineStyle: renderedJourney != nil,
                            displayMode: viewModel.isUserScope ? .content : .people,
                            selectedStoryId: friendStoryMapSelection ?? selectedStoryId,
                            userProvider: viewModel.user(for:),
                            isRealUnseen: isRealUnseen,
                            isPOIUnseen: isPOIUnseen,
                            onTapReal: { real in
                                dismissMapPostProbe()
                                if usesHomePostMap,
                                   let page = postGroups.flatMap(\.pages).first(where: { $0.memoryID == real.id }) {
                                    openMapRecommendation(page, geometry: geometry)
                                    return
                                }
                                if !viewModel.isUserScope, let currentPostPlaceGroup,
                                   currentPostPlaceGroup.posts.contains(where: { $0.id == real.id }) {
                                    experiencePresentation.collapseToCompact()
                                    return
                                }
                                cardPresentation.perform(in: .personStory) {
                                    if isProfilePostBrowsing, focusedJourneyHeader == nil {
                                        profilePlacePreview = nil
                                    }
                                    poiTransitionSourceID = .reel(real.id)
                                    finishFriendStory(restoreMap: false)
                                    viewModel.cancelPendingLocationFocus()
                                    if let item = storyItemForReal(real) {
                                        selectStoryItem(item, true, false, nil)
                                        reelAlignTrigger &+= 1
                                        return
                                    }

                                    flushPendingViewedStory(nil)
                                    viewModel.releaseRetainedActiveFeedItem()
                                    selectedFriendFootprintID = nil
                                    selectedRealId = real.id
                                    selectedStoryId = real.id
                                    activeExperience = .real(real: real, nonce: UUID())
                                    configureProfileCardHeight()
                                    experiencePresentation.presentNewContent()
                                }
                            },
                            onTapPOI: { rated in
                                dismissMapPostProbe()
                                cardPresentation.perform(in: .personStory) {
                                    if MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: viewModel.isUserScope,
                                                                           isInsideBubble: focusedJourneyHeader != nil) {
                                        flushPendingViewedStory(nil)
                                        openHomeMapPlaceHistory(rated)
                                        return
                                    }
                                    if isProfilePostBrowsing, focusedJourneyHeader == nil {
                                        flushPendingViewedStory(nil)
                                        openProfilePlace(rated, focus: false)
                                        return
                                    }
                                    poiTransitionSourceID = .place(rated.id)
                                    finishFriendStory(restoreMap: false)
                                    viewModel.cancelPendingLocationFocus()
                                    if let item = storyItemForPOI(rated) {
                                        selectStoryItem(item, true, false, nil)
                                        // A map pin asks about the place, while the
                                        // profile rail and pager browse its owner's visits.
                                        if viewModel.isUserScope {
                                            poiOverviewID = rated.id
                                        }
                                        reelAlignTrigger &+= 1
                                        return
                                    }

                                    // Personal/Bubble entries without a sequence item
                                    // retain their existing standalone-place fallback.
                                    flushPendingViewedStory(nil)
                                    viewModel.releaseRetainedActiveFeedItem()
                                    pendingViewedStoryKey = nil
                                    selectedFriendFootprintID = nil
                                    selectedRealId = nil
                                    selectedStoryId = rated.id
                                    activeExperience = .poi(rated: rated, nonce: UUID())
                                    configureProfileCardHeight()
                                    experiencePresentation.presentNewContent()
                                }
                            },
                            showsSelectedReelRangeOnly: usesFriendStories && focusedJourneyHeader == nil,
                            poiTransitionNamespace: cardEntryTransitionNamespace,
                            postPlaceGroups: renderedJourney == nil
                                ? (viewModel.isUserScope || usesHomePostMap
                                    ? PostPlaceGrouping.groups(mapReels, mode: .aggregate)
                                    : currentPostPlaceGroup.map { [$0] }) : nil
                        )
                        PersonalPOIPinAnnotations(pins: personalPins.pins,
                            selection: selectedPinID,
                            projection: pinProjection,
                            privateOnlyPlaces: personalPins.pins.isEmpty ? [] :
                                environment.myMapArchive.knownPrivateOnlyPOIIDs(canonicalID: personalPins.canonicalID),
                            namespace: cardEntryTransitionNamespace) { pin in
                                dismissMapPostProbe()
                                cardPresentation.perform(in: .personStory) {
                                    flushPendingViewedStory(nil)
                                    openHomePin(pin)
                                }
                            }
                        if usesHomePostMap {
                            postEditor.annotations()
                        }
                        if let probe = mapPostProbe, !hasEditablePostSelection {
                            MapPostPinAnnotations(coordinate: probe.coordinate, isAllowed: isMapPostPinAllowed(probe))
                        }
                    }
                    let nativeMap = RecordedRoadCanvas(position: position, modes: isMovingEditablePost ? [] : .all,
                        store: showsRecordedRoad ? environment.recordedRoads : nil, permitsTap: allowsRoadMemoryTap,
                        layers: layers)
                    nativeMap.mapStyle(mapLayer.mapStyle)
                    .gesture(postEditor.hold(proxy: mapProxy, frame: geometry.frame(in: .global),
                        top: geometry.frame(in: .global).minY
                            + friendFootprintTopExclusion - geometry.safeAreaInsets.top))
                    .modifier(RecordedRoadInteraction(store: environment.recordedRoads,
                        visible: showsRecordedRoad, permitsTap: allowsRoadMemoryTap, proxy: mapProxy) { road in
                        if environment.recordedRoads.mapPlaybackID == road.id {
                            openMapRoad(road.id, geometry: geometry)
                        } else if let place = FriendStoryFeed.roadStoryPlace(road) {
                            focusFriendStoryContent(.poi(place), geometry: geometry)
                        }
                    })
                    .overlay {
                        if usesHomePostMap {
                            postEditor.overlay(proxy: mapProxy, frame: geometry.frame(in: .global),
                                top: geometry.frame(in: .global).minY
                                    + friendFootprintTopExclusion - geometry.safeAreaInsets.top)
                                .onChange(of: canBeginMapPostProbe) { _, allowed in
                                    if !allowed { postEditor.finishEditing() }
                                }
                        }
                    }
                    .onChange(of: editablePostMapSnapshot.selectedID) { _, _ in
                        keepEditablePostVisible(using: mapProxy, canvasSize: geometry.size,
                            topChromeBottom: friendFootprintTopExclusion)
                    }
                    .environment(\.colorScheme, mapColorScheme)
                    .accessibilityIdentifier("maptalk.map-canvas")
                    .accessibilityHint(usesNotebookPrototype ? "Touch and hold to write here" :
                        (usesHomePostMap ? "Touch and hold an empty point to create a Post" : ""))
                    .accessibilityValue(currentCamera.map {
                        "\($0.centerCoordinate.latitude),\($0.centerCoordinate.longitude)"
                    } ?? "")
                    .overlay {
                        if let recommendedPage, let coordinate = recommendedPage.coordinate,
                           let user = viewModel.user(for: recommendedPage.authorID),
                           showsRecommendationPointer {
                            GeometryReader { mapGeometry in
                                MapFriendRecommendationPointer(user: user,
                                    targetCoordinate: coordinate,
                                    cameraStore: recommendationCamera,
                                    canvasSize: mapGeometry.size,
                                    canvasFrame: mapGeometry.frame(in: .global),
                                    topExclusion: friendFootprintTopExclusion,
                                    bottomExclusion: baseControlsPadding + 160) {
                                        openMapRecommendation(recommendedPage, geometry: geometry)
                                    }
                            }
                        }
                    }
                    .ignoresSafeArea()
                    .onChange(of: showsRecommendationPointer) { _, visible in
                        if visible, let camera = recommendationCamera.camera ?? currentCamera {
                            updateRecommendationCamera(camera, recommendationCamera.region ?? currentRegion, true)
                        }
                    }
                    .onAppear {
                        refreshFootprints(currentRegion ?? viewModel.region)
                    }
                    .onChangeCompat(of: mapWorkEnabled) { active in
                        if active {
                            refreshFootprints(currentRegion ?? viewModel.region)
                        }
                    }
                    .onMapCameraChange(frequency: .continuous) { context in
                        updateRecommendationCamera(context.camera, context.region, false)
                        guard mapWorkEnabled else { return }
                        flightController.observeCamera(region: context.region, camera: context.camera)
                        friendFootprintInteractionGate.noteCameraMotion()
                        friendFootprintLayoutScheduler.noteCameraMotion(region: context.region)
                        if cameraPosition.positionedByUser {
                            viewModel.cancelPendingLocationFocus()
                        }
                    }
                    .onMapCameraChange(frequency: .onEnd) { context in
                        updateRecommendationCamera(context.camera, context.region, true)
                        guard mapWorkEnabled else { return }
                        flightController.observeCamera(region: context.region, camera: context.camera)
                        flightController.observeCameraEnd()
                        friendFootprintLayoutScheduler.noteCameraMotion(region: context.region)
                        // A replaced flight can emit an old onEnd during the
                        // next flight. Do not rebuild around its temporary frame.
                        guard !flightController.isTransitionInProgress else { return }
                        if usesHomePostMap {
                            recommendationIdleRevision &+= 1
                            postRecommendations.expireRecent()
                        }
                        friendFootprintInteractionGate.noteCameraMotion()
                        // Browsing still tracks the visible camera for normal map
                        // behavior. Publishing deliberately ignores this value
                        // and always uses the device's live location instead.
                        currentRegion = context.region
                        currentCamera = context.camera
                        viewModel.rememberVisibleRegion(context.region)
                        settledFriendFootprintRegion = context.region
                        if focusedJourneyHeader == nil {
                            viewModel.searchMap(in: context.region)
                        }
                        refreshFootprints(context.region)
                        keepEditablePostVisible(using: mapProxy, canvasSize: geometry.size,
                            topChromeBottom: friendFootprintTopExclusion)
                    }
                    .onChangeCompat(of: friendFootprintTopExclusion) { _ in
                        refreshFootprints(settledFriendFootprintRegion ?? currentRegion ?? viewModel.region)
                    }
                    .onChangeCompat(of: recommendedPage?.id) { _ in
                        if let camera = recommendationCamera.camera {
                            updateRecommendationCamera(camera, currentRegion, true)
                        }
                    }
                    .onChangeCompat(of: geometry.size) { _ in
                        refreshFootprints(settledFriendFootprintRegion ?? currentRegion ?? viewModel.region)
                    }
                    .onChangeCompat(of: mapControlsFrame) { _ in
                        refreshFootprints(currentRegion ?? viewModel.region)
                    }
                    .onChangeCompat(of: friendFootprintLayoutRevision) { _ in
                        refreshFootprints(settledFriendFootprintRegion ?? currentRegion ?? viewModel.region)
                    }
                    .onChangeCompat(of: selectedFriendFootprintID) { _ in
                        refreshFootprints(settledFriendFootprintRegion ?? currentRegion ?? viewModel.region)
                    }
                    .onChangeCompat(of: primaryMarkerLayoutRevision) { _ in
                        refreshFootprints(settledFriendFootprintRegion ?? currentRegion ?? viewModel.region)
                    }
                }

            return ZStack(alignment: .top) {
                nativeCanvas
                VStack(spacing: MapTalkTopChromeLayout.storySpacing) {
                    if focusedJourneyHeader == nil {
                        ZStack {
                            Group {
                                if let scopedUser = viewModel.scopedUser {
                                    ProfileMapIdentityBadge(user: scopedUser)
                                        .environment(\.colorScheme, usesLightMapChrome ? .dark : .light)
                                } else {
                                    MapTalkHandwrittenBadge(usesLightInk: usesLightMapChrome)
                                }
                            }
                            .allowsHitTesting(false)

                            if viewModel.scopedUser == nil {
                                HStack {
                                    if !usesHomePostMap {
                                        PostPublishButton(action: {
                                            requestPublish(.reel)
                                        }, usesLightInk: usesLightMapChrome)
                                    }
                                    Spacer()
                                    mapActivityControl(unreadCount: unreadActivityCount)
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .frame(height: MapTalkTopChromeLayout.titleHeight)
                    }

                    if let journeyHeader = focusedJourneyHeader {
                        let journeyPath = journeyStack + [journeyHeader]
                        MapJourneyNavigationHeader(
                            path: journeyPath,
                            selectedJourneyId: journeyHeader.id,
                            onSelect: { journey in
                                focusJourneyFromBreadcrumb(journey)
                            },
                            onExit: {
                                exitJourneyFocus(
                                    size: geometry.size,
                                    safeAreaBottom: geometry.safeAreaInsets.bottom
                                )
                            }
                        )
                        .padding(.horizontal, 16)
                    }

                    if usesFriendStories && focusedJourneyHeader == nil {
                        if !friendGroups.isEmpty {
                            FriendStoriesRow(
                                groups: isBrowsingPostPreview ? friendGroups
                                    : friendStoryNavigation.session?.groups ?? friendGroups,
                                selectedAuthorID: isBrowsingPostPreview ? nil
                                    : friendStoryNavigation.session?.currentGroup?.authorID,
                                userProvider: viewModel.user(for:),
                                isUnseen: { group in group.poiReadKeys.contains { !storyReadStore.isViewed($0) } },
                                onSelect: { authorID in
                                    dismissMapPostProbe()
                                    openFriendStory(authorID: authorID, groups: friendGroups, geometry: geometry)
                                },
                                usesLightLabels: usesLightMapChrome,
                                transitionNamespace: cardEntryTransitionNamespace
                            )
                        }
                    } else if storyItems.isEmpty == false {
                        RealStoriesRow(
                            items: railItems,
                            selectedId: railSelection,
                            onSelectReal: { real in
                                guard let item = storyItemForReal(real) else { return }
                                cardPresentation.perform(in: .personStory) {
                                    poiTransitionSourceID = .story(item.id)
                                    finishFriendStory(restoreMap: false)
                                    selectStoryItem(item, true, true, nil)
                                }
                            },
                            onSelectPOIGroup: { group in
#if DEBUG
                                let userHandle = group.primarySharers.first?.user?.handle ?? "unknown"
                                print("[MapTalkView] Row tap poi=\(group.poiName) id=\(group.ratedPOI.id) topSharer=\(userHandle) hasRecent=\(group.ratedPOI.hasRecentPhotoShare)")
#endif
                                if let item = storyItemForPOI(group.ratedPOI) {
                                    cardPresentation.perform(in: .personStory) {
                                        poiTransitionSourceID = .story(item.id)
                                        finishFriendStory(restoreMap: false)
                                        selectStoryItem(item, true, true, nil)
                                    }
                                }
                            },
                            onSelectJourney: { _ in },
                            userProvider: viewModel.user(for:),
                            alignTrigger: reelAlignTrigger,
                            displayMode: viewModel.isUserScope ? .content : .people,
                            usesPostMediaCollage: viewModel.isUserScope,
                            isUnseen: isStoryUnseen,
                            usesLightLabels: usesLightMapChrome,
                            transitionNamespace: cardEntryTransitionNamespace
                        )
                    }
                }
                .padding(.horizontal, 0)
                .padding(.top, geometry.safeAreaInsets.top + MapTalkTopChromeLayout.topPadding)
                .padding(.bottom, MapTalkTopChromeLayout.bottomPadding)
                .frame(maxWidth: .infinity, alignment: .top)
                .background {
                    // Satellite imagery stays unobscured. Contrast belongs to
                    // the labels and local controls, not a map-wide white veil.
                    if mapLayer == .standard {
                        Rectangle()
                            .fill(.ultraThinMaterial.opacity(0.65))
                            .overlay(Color.white.opacity(0.06))
                            .mask {
                                LinearGradient(
                                    colors: [.white, .white, .white.opacity(0)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                            .allowsHitTesting(false)
                    }
                }
                .environment(\.colorScheme, mapColorScheme)
                .ignoresSafeArea(edges: .top)
                .opacity(!previewingFolderPost && publishDestination == nil && !(friendStoryNavigation.isActive && experiencePresentation.isExpanded && !isBrowsingPostPreview) ? 1 : 0)
                .allowsHitTesting(!previewingFolderPost && publishDestination == nil && !(friendStoryNavigation.isActive && experiencePresentation.isExpanded && !isBrowsingPostPreview))
                .animation(.easeOut(duration: 0.16), value: publishDestination)
                .animation(.easeOut(duration: 0.16), value: experiencePresentation.isExpanded)

                // Keep the draggable entry's state while the sheet is open.
                if hasPostPreviewEntry && !usesHomePostMap {
                    MapTalkPostCoverEntry(post: previewPost,
                        isResuming: postPreviewResumePageID != nil,
                        isVisible: showsPostPreviewEntry,
                        isActive: postSurfaceMounted,
                        isReturning: postSurfaceReturning,
                        needsCardClearance: cardPresentation.mountedFlow == .personStory
                            && cardPresentation.closingContent == nil,
                        canvasSize: geometry.size,
                        idleBottomInset: baseControlsPadding,
                        bottomInset: controlsBottomPadding,
                        position: $postEntryPosition,
                        excludedFrame: mapControlsFrame.isEmpty ? .null : mapControlsFrame.offsetBy(
                            dx: -geometry.frame(in: .global).minX,
                            dy: -geometry.frame(in: .global).minY),
                        topInset: friendFootprintTopExclusion) {
                            if let page = previewPage {
                                resumePostPreview(pageID: page.id, geometry: geometry)
                            } else {
                                viewModel.refreshPosts()
                            }
                    }
                    // Keep its placement/float state and zoom anchor alive when
                    // covered by an expanded POI, a publisher or another modal.
                    // Visibility also pauses its timeline without unmounting it.
                    .opacity(showsPostPreviewEntry || postSurfaceMounted ? 1 : 0)
                    .allowsHitTesting(showsPostPreviewEntry)
                    .accessibilityHidden(!showsPostPreviewEntry)
                    .zIndex(1)
                }

                if focusedJourneyHeader == nil && mapPostProbe == nil && !hasEditablePostFolder {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            MapTalkControls(
                                mapLayer: $mapLayer,
                                onTapLocate: {
                                    profilePlacePreview = nil
                                    // Keep the departing card's live content
                                    // intact until native dismissal completes.
                                    if !cardPresentation.isMounted {
                                        finishFriendStory(restoreMap: false)
                                        selectedRealId = nil
                                        selectedStoryId = nil
                                        activeExperience = nil
                                        flushPendingViewedStory(nil)
                                        viewModel.releaseRetainedActiveFeedItem()
                                    }
                                    flightController.cancelActiveTransition()
                                    if let region = currentRegion,
                                       let coordinate = viewModel.userCoordinate,
                                       region.center.distance(to: coordinate) < 500 {
                                        pendingRegionCause = .other
                                    } else {
                                        pendingRegionCause = .user
                                    }
                                    cardPresentation.dismiss()
                                    viewModel.centerOnUser()
                                },
                                onTapPlace: {
                                    requestPublish(.place)
                                },
                                showsPublishActions: viewModel.isUserScope == false,
                                usesPostPreviewLayout: showsSocialFeedPreview
                            )
                            .environment(\.colorScheme, mapColorScheme)
                            .onGeometryChange(for: CGRect.self) { controlsGeometry in
                                controlsGeometry.frame(in: .global)
                            } action: { frame in
                                mapControlsFrame = frame
                            }
                        }
                        .padding(.trailing, 20)
                        .padding(.bottom, controlsBottomPadding)
                        .opacity(publishDestination == nil ? 1 : 0)
                        .allowsHitTesting(publishDestination == nil)
                        .animation(.easeOut(duration: 0.16), value: publishDestination)
                    }
                }
            }
            .environment(\.mapTalkCardSources, viewModel.isUserScope ? nil : cardPresentation.sources)
            .modifier(MapTalkExperienceSheetHost(isProfile: viewModel.isUserScope,
                requiresExplicitExit: friendStoryNavigation.isBrowsingBubble,
                presentation: cardPresentation,
                compactFraction: activePreviewFraction,
                expandedTopInset: friendStoryNavigation.isActive
                    && ((cardPresentation.activeFlow == .personStory && friendStoryNavigation.routes.isEmpty)
                        || friendStoryNavigation.isBrowsingBubble)
                    ? FriendStoryLayout.floatingHeight : 0,
                selectedSource: cardPresentation.activeFlow == .posts
                    ? (usesHomePostMap ? nil : .posts)
                    : poiTransitionSourceID.map(MapTalkCardTransitionID.poi),
                usesPostBackdrop: cardPresentation.activeFlow == .posts
                    && friendStoryNavigation.routes.isEmpty,
                sheetContent: experienceSheet(cardPresentation.activeFlow, cardPresentation.current),
                onDismiss: { finishExperienceSheet(cardPresentation.activeFlow) }))
            .overlay(alignment: .top) {
                if let publishAcknowledgement, savedPlaceFeedback == nil {
                    Label(publishAcknowledgement, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.9), in: Capsule())
                        .padding(.top, 70)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("maptalk.publish.saved")
                }
            }
            .task(id: publishAcknowledgementID) {
                guard publishAcknowledgement != nil else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                publishAcknowledgement = nil
            }
            .task(id: "\(canOfferMapRecommendation):\(recommendationIdleRevision)") {
                guard canOfferMapRecommendation else { return }
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                while !Task.isCancelled, mapWorkEnabled, !cardPresentation.isMounted {
                    let remaining = recommendationCamera.timeUntilStill(for: 6)
                    if remaining > 0 {
                        // A late camera update need not change the task ID.
                        // Await its remaining quiet time instead of losing the offer.
                        do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                        continue
                    }
                    if !friendFootprintInteractionGate.allowsCompactTap() {
                        do {
                            try await Task.sleep(for: .seconds(FriendFootprintMapInteractionGate.settleDelay))
                        } catch { return }
                        continue
                    }
                    postRecommendations.revealNext()
                    return
                }
            }
            .sheet(item: $publishDestination, onDismiss: {
                viewModel.setPublishingLocationActive(false)
                // Finish closing the composer, then fade in the small glass
                // prompt. It is not another sheet or a changing sheet detent.
                savedPlaceFeedback = queuedPlaceFeedback
                queuedPlaceFeedback = nil
            }) { destination in
                MapTalkPublishComposer(
                    destination: destination,
                    nearbyPlaces: destination == .place ? viewModel.publishableLiveLocation.map {
                        viewModel.nearbyPlaceOptions(near: $0)
                    } ?? [] : [],
                    isLoadingNearbyPlaces: viewModel.isLoadingNearbyPlaces,
                    nearbyPlaceIssue: viewModel.nearbyPlaceIssue,
                    postLocationLibrary: viewModel.postLocationLibrary,
                    liveLocationKey: viewModel.publishableLiveLocation.map {
                        String(format: "%.3f,%.3f", $0.coordinate.latitude, $0.coordinate.longitude)
                    } ?? "unavailable",
                    liveLocation: viewModel.publishableLiveLocation,
                    folders: environment.myMapArchive.journeyFolders,
                    myMapRecords: myMapBubbleRecords,
                    currentUserID: environment.myMapArchive.currentUserID,
                    userProvider: viewModel.user(for:),
                    hasLiveLocation: viewModel.publishableLiveLocation != nil,
                    locationAuthorization: viewModel.locationAuthorization,
                    onCancel: {
                        publishDestination = nil
                    },
                    onPublish: { draft, audience, requestID in
                        try await completePublishing(
                            draft,
                            audience: audience,
                            destination: destination,
                            requestID: requestID
                        )
                    },
                    onSearchNearbyPlaces: searchNearbyPlaces,
                    onRetryNearbyPlaces: { viewModel.refreshNearbyPlaces() },
                    onRoadSaved: { memory, _ in environment.recordedRoads.focusSaved(memory.id) }
                )
                .presentationDetents([.fraction(0.84)])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(30)
                .presentationBackground(Color.white)
                .presentationCompactAdaptation(.sheet)
                .interactiveDismissDisabled()
            }
            .fullScreenCover(isPresented: $isActivityPresented) {
                activityContent
                    .presentationBackground(Color(.systemBackground))
            }
            .onChange(of: activityEvents.map(\.id)) { _, identifiers in
                guard isActivityPresented || isActivityOverExperiencePresented else { return }
                viewedActivityIDs.formUnion(identifiers)
            }
            .onAppear {
                updateMapActivity()
                selectMapRecommendationIfNeeded(in: postGroups)
                if usesHomePostMap {
                    // Native projection may not exist on the very first frame;
                    // the initial region still gives the arrow its true bearing.
                    recommendationCamera.observe(currentCamera ?? MapCamera(
                        centerCoordinate: viewModel.region.center, distance: 20_000), force: true)
                }
                storyReadStore.configure(
                    accountID: environment.currentUser.id,
                    server: environment.backend?.api.baseURL.absoluteString ?? "preview"
                )
                if currentRegion == nil {
                    let initialRegion = viewModel.region
                    cameraPosition = .region(initialRegion)
                    currentRegion = initialRegion
                    settledFriendFootprintRegion = initialRegion
                    pendingRegionCause = .initial
                }
                controlsBottomPadding = baseControlsPadding
                if mapWorkEnabled {
                    viewModel.onAppear()
                    ensureSelectionIfNeeded()
                    applyInitialStorySelectionIfNeeded()
                }
                initializeEditablePostPreview()
            }
            .onReceive(viewModel.$region.dropFirst()) { newRegion in
                guard mapWorkEnabled, mapPostProbe == nil else { return }
                let cause = pendingRegionCause
                pendingRegionCause = .other
                if (cause == .initial || cause == .user),
                   (currentRegion?.span.latitudeDelta ?? 0) >= 90 {
                    // Startup should settle at the person's city, not preserve
                    // the temporary world zoom or fly from a demo city.
                    flightController.cancelActiveTransition()
                    cameraPosition = .region(newRegion)
                    currentRegion = newRegion
                    return
                }
                flightController.handleRegionChange(
                    currentRegion: currentRegion,
                    targetRegion: newRegion,
                    cause: cause,
                    cameraPosition: cameraPositionStore.commandBinding
                ) { updated in
                    currentRegion = updated
                }
            }
            .onChangeCompat(of: storyItemIds) { ids in
                guard !friendStoryNavigation.isActive else { return }
                // Feed membership belongs to the sequence pager. A standalone
                // map-search preview has its own selected snapshot and must not
                // lose that selection when the public feed refreshes or expires.
                switch activeExperience {
                case .real, .poi, .friendPlace, .personalPin:
                    return
                default:
                    break
                }

                if ids.isEmpty {
                    selectedRealId = nil
                    selectedStoryId = nil
                    if case .sequence = activeExperience {
                        activeExperience = nil
                        cardPresentation.dismiss()
                    }
                    flushPendingViewedStory(nil)
                    return
                }
                if let currentId = selectedStoryId {
                    if ids.contains(currentId) == false {
                        flushPendingViewedStory(nil)
                        selectedStoryId = nil
                        selectedRealId = nil
                    }
                } else {
                    flushPendingViewedStory(nil)
                    selectedStoryId = nil
                    selectedRealId = nil
                }
                applyInitialStorySelectionIfNeeded()
            }
            .onChangeCompat(of: allProfileStoryItems.map(\.id)) { _ in
                // A saved POI link may arrive without any Posts. Its source
                // still exists even though it is no longer in the Post pager.
                guard viewModel.isUserScope else { return }
                applyInitialStorySelectionIfNeeded()
            }
            .onChangeCompat(of: scenePhase) { phase in
                if phase != .active {
                    postEditor.finishEditing()
                    if usesHomePostMap { editablePostPreview.commitPendingEdits() }
                }
                updateMapActivity()
                if phase == .active && isTabActive {
                    if usesHomePostMap { postRecommendations.expireRecent() }
                    initializeEditablePostPreview()
                    if usesHomePostMap { editablePostPreview.resumeSync() }
                    ensureSelectionIfNeeded()
                    applyInitialStorySelectionIfNeeded()
                    reconcileFriendStories(geometry: geometry)
                }
            }
            .onChangeCompat(of: publishDestination) { destination in
                viewModel.setPublishingLocationActive(destination != nil || mapPostProbe != nil)
            }
            .onDisappear {
                postEditor.finishEditing()
                editablePostDrag.clearCardLiftActions()
                if usesHomePostMap { editablePostPreview.commitPendingEdits() }
                friendFootprintLayoutScheduler.cancel()
                viewModel.setPublishingLocationActive(false)
                viewModel.setMapActivity(false)
            }
            .onChangeCompat(of: isTabActive) { active in
                if !active { dismissMapPostProbe() }
                updateMapActivity()
                if active && scenePhase == .active {
                    ensureSelectionIfNeeded()
                    applyInitialStorySelectionIfNeeded()
                    reconcileFriendStories(geometry: geometry)
                }
            }
            .onChange(of: friendStoryRevision(allFriendGroups)) { _, _ in
                guard mapWorkEnabled, !isBrowsingPostPreview else { return }
                reconcileFriendStories(geometry: geometry)
            }
            .onChange(of: environment.recordedRoads.mapPlaybackRevision) { _, _ in
                if environment.recordedRoads.mapPlaybackID != nil { reconcileFriendStories(geometry: geometry) }
            }
            .onChange(of: friendStoryRevision(postGroups)) { _, _ in
                selectMapRecommendationIfNeeded(in: postGroups)
                guard mapWorkEnabled, isBrowsingPostPreview else { return }
                reconcileFriendStories(geometry: geometry)
            }
            .onChange(of: environment.currentUser.id) { _, accountID in
                if case .personalPin = activeExperience { dismissWithdrawnPreview() }
                postEditor.finishEditing()
                if usesHomePostMap { editablePostPreview.close() }
                configureEditablePostStore()
                didOpenEditablePostPreview = false
                mapPostProbe = nil
                mapPostPinName = ""
                profilePlacePreview = nil
                if friendStoryNavigation.isActive {
                    finishFriendStory(restoreMap: false)
                    cardPresentation.dismiss()
                }
                postPreviewResumePageID = nil
                postEntryPosition = nil
                previewStoryResumePageIDs = [:]
                selectMapRecommendationIfNeeded(in: postGroups)
                if usesHomePostMap { recommendationIdleRevision &+= 1 }
                storyReadStore.configure(accountID: accountID,
                    server: environment.backend?.api.baseURL.absoluteString ?? "preview")
            }
            .onReceive(viewModel.$ratedPOIs) { places in
                updateStandalonePlacePreview(from: places)
            }
            .onReceive(viewModel.$friendFootprints) { footprints in
                updateStandalonePlacePreview(from: footprints.map(\.ratedPOI))
            }
            .onChangeCompat(of: viewModel.withdrawnPublicMemoryIDs) { ids in
                if friendStoryNavigation.isActive {
                    reconcileFriendStories(geometry: geometry)
                }
                if case let .reel(parent) = journeyEntry, ids.contains(parent.id) {
                    journeyEntry = nil
                    focusedJourneyHeader = nil
                    journeyStack = []
                    dismissWithdrawnPreview()
                    return
                }
                // A standalone preview is deliberately independent of feed
                // paging, but never independent of an actual withdrawal.
                switch activeExperience {
                case let .real(real, _):
                    guard ids.contains(real.id) else { return }
                case let .poi(rated, nonce):
                    guard rated.checkIns.contains(where: { ids.contains($0.id) }) else { return }
                    if let remaining = viewModel.removingWithdrawnVisits(from: rated) {
                        activeExperience = .poi(rated: remaining, nonce: nonce)
                        return
                    }
                case let .friendPlace(rated, sourceID, nonce):
                    guard rated.checkIns.contains(where: { ids.contains($0.id) }) else { return }
                    if let remaining = viewModel.removingWithdrawnVisits(from: rated) {
                        activeExperience = .friendPlace(rated: remaining, sourceID: sourceID, nonce: nonce)
                        return
                    }
                default:
                    return
                }
                dismissWithdrawnPreview()
            }
            .task(id: mapWorkEnabled ? focusedJourneyHeader?.id : nil) {
                guard mapWorkEnabled, let id = focusedJourneyHeader?.id,
                      let backend = environment.backend else { return }
                do {
                    // A published Bubble reads its authorized frozen parent,
                    // never the current private versions of its child records.
                    try await backend.ensureMedia(for: [id])
                } catch { }
                guard !Task.isCancelled, focusedJourneyHeader?.id == id,
                      let journey = backend.journey(for: id, publicOnly: true) else { return }
                focusedJourneyHeader = journey
            }
            .onChangeCompat(of: focusedJourneyHeader?.id) { identifier in
                if identifier != nil {
                    return
                }
                guard let entry = journeyEntry else { return }
                journeyEntry = nil

                switch entry {
                case let .feedItem(identifier):
                    if let item = storyItemForId(identifier) {
                        selectStoryItem(item, true, true, nil)
                    } else {
                        selectedStoryId = nil
                        selectedRealId = nil
                        activeExperience = nil
                        cardPresentation.dismiss()
                    }
                case let .reel(real):
                    guard !viewModel.withdrawnPublicMemoryIDs.contains(real.id) else {
                        dismissWithdrawnPreview()
                        return
                    }
                    selectedFriendFootprintID = nil
                    selectedStoryId = real.id
                    selectedRealId = real.id
                    pendingRegionCause = .real
                    viewModel.focus(on: real)
                    activeExperience = .real(real: real, nonce: UUID())
                    configureProfileCardHeight()
                    experiencePresentation.presentNewContent()
                case let .poi(rated):
                    guard let rated = viewModel.removingWithdrawnVisits(from: rated) else {
                        dismissWithdrawnPreview()
                        return
                    }
                    selectedFriendFootprintID = nil
                    selectedStoryId = rated.id
                    selectedRealId = nil
                    pendingRegionCause = .poi
                    viewModel.focus(on: rated)
                    activeExperience = .poi(rated: rated, nonce: UUID())
                    configureProfileCardHeight()
                    experiencePresentation.presentNewContent()
                }
            }
            .onChangeCompat(of: experiencePresentation.isPresented) { isActive in
                if isActive { dismissMapPostProbe() }
                if isActive == false {
                    flushPendingViewedStory(nil)
                }
                let target = isActive ? previewControlsPadding : baseControlsPadding
                setControlsPaddingForPresentation(target)
            }
            .onChangeCompat(of: cardPresentation.closingContent != nil) { isClosing in
                // Move the dock with the start of a native return, not a
                // second time after its completion. A cancelled pull restores
                // clearance for the card that remains on screen.
                setControlsPaddingForPresentation(isClosing || !cardPresentation.isPresented
                    ? baseControlsPadding : previewControlsPadding)
            }
            .onChangeCompat(of: experiencePresentation.detent) { detent in
                if friendStoryNavigation.isActive,
                   detent == experiencePresentation.compactDetent,
                   let page = friendStoryNavigation.session?.currentPage,
                   friendStoryNavigation.routes.isEmpty {
                    focusFriendStoryPage(page, geometry: geometry)
                }
                if detent == experiencePresentation.compactDetent, experiencePresentation.isPresented {
                    setControlsPaddingForPresentation(previewControlsPadding)
                } else if experiencePresentation.isPresented == false {
                    setControlsPaddingForPresentation(baseControlsPadding)
                }
            }
            .onChangeCompat(of: geometry.size) { _ in
                controlsBottomPadding = experiencePresentation.isPresented
                    ? previewControlsPadding : baseControlsPadding
                if friendStoryNavigation.isActive, friendStoryNavigation.routes.isEmpty,
                   let page = friendStoryNavigation.session?.currentPage {
                    focusFriendStoryPage(page, geometry: geometry)
                }
            }
            .onChangeCompat(of: activePreviewFraction) { _ in
                configureProfileCardHeight()
            }
            .onChangeCompat(of: baseControlsPadding) { newValue in
                guard experiencePresentation.isPresented == false else { return }
                controlsBottomPadding = newValue
            }
            .onChangeCompat(of: previewControlsPadding) { newValue in
                guard experiencePresentation.isPresented,
                      cardPresentation.closingContent == nil else { return }
                setControlsPaddingForPresentation(newValue)
            }
            .onChangeCompat(of: viewModel.mode) { _ in
                collapseDetent()
            }
    }

    private func makeMapLayers<Layers: MapContent>(@MapContentBuilder _ content: () -> Layers) -> Layers { content() }
}

private extension MapTalkView {
    var isProfilePostBrowsing: Bool {
        viewModel.isUserScope && profileBrowsingMode == .posts
    }

    /// View Map explores all public memories; a Post row stays in Post history.
    /// The rail, pager and compact-card height resolve from the same scope.
    var rootStoryItems: [RealStoriesRow.StoryItem] {
        let items = viewModel.activeFeedItems.filter {
            if !isProfilePostBrowsing { return true }
            if case .real = $0.source { return true }
            return false
        }
        guard viewModel.isUserScope else { return items }
        let groups = PostPlaceGrouping.groups(items.compactMap {
            if case let .real(post) = $0.source { return post }
            return nil
        }, mode: .aggregate)
        let byPost = Dictionary(groups.flatMap { group in group.posts.map { ($0.id, group) } },
                                uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var emitted = Set<String>()
        return items.flatMap { item -> [RealStoriesRow.StoryItem] in
            guard case .real = item.source, let group = byPost[item.id] else { return [item] }
            guard emitted.insert(group.id).inserted else { return [] }
            return group.posts.compactMap { byID[$0.id] }
        }
    }

    func profileRailItems(_ items: [RealStoriesRow.StoryItem], groups: [PostPlaceGroup]) -> [RealStoriesRow.StoryItem] {
        guard !groups.isEmpty else { return items }
        let hidden = Set(groups.flatMap { $0.posts.dropFirst().map(\.id) })
        return items.filter { !hidden.contains($0.id) }
    }

    var profileShowsPostCard: Bool {
        guard viewModel.isUserScope else { return false }
        switch activeExperience {
        case .real:
            return true
        case .sequence:
            let items = focusedJourneyHeader.map {
                MapJourneyScope(journey: $0, userProvider: viewModel.user(for:)).storyItems
            } ?? rootStoryItems
            guard let item = items.first(where: { $0.id == selectedStoryId }) ?? items.first else {
                return false
            }
            if case .real = item.source { return true }
            return false
        default:
            return false
        }
    }

    func configureProfileCardHeight() {
        guard viewModel.isUserScope else { return }
        // The stable paging stage owns in-flight height interpolation. The
        // navigation model only commits a compact height once a page lands.
        if !profileCardMotion.isPaging {
            profileCardMotion.setCompactFraction(activePreviewFraction,
                animated: cardPresentation.poi.isPresented)
        }
        cardPresentation.poi.configureCompactDetent(.fraction(activePreviewFraction))
    }

    var activePreviewFraction: CGFloat {
        if viewModel.isUserScope {
            return profileShowsPostCard ? ControlsLayout.postPreviewFraction : ControlsLayout.previewFraction
        }
        if let fraction = friendStoryNavigation.bubbleCompactFraction { return fraction }
        // Outside a Bubble, the two home feeds retain their independent sizes.
        return cardPresentation.activeFlow == .posts
            ? ControlsLayout.postPreviewFraction : ControlsLayout.previewFraction
    }

    func setControlsPaddingForPresentation(_ padding: CGFloat) {
        guard abs(controlsBottomPadding - padding) >= 1 else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            controlsBottomPadding = padding
        }
    }

    func updateMapActivity() {
        viewModel.setMapActivity(mapWorkEnabled)
        viewModel.setPublishingLocationActive(mapWorkEnabled
            && (publishDestination != nil || mapPostProbe != nil))
        guard !mapWorkEnabled else { return }
        friendFootprintLayoutScheduler.cancel()
        // Finish at the selected post while offscreen, without animating or
        // leaving a queued flight to fight the newly selected tab.
        let landing = flightController.pendingLandingRegion
        flightController.cancelActiveTransition()
        if let landing {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { cameraPosition = .region(landing) }
            currentRegion = landing
            settledFriendFootprintRegion = landing
            currentCamera = nil
            viewModel.rememberVisibleRegion(landing)
        }
    }

    var usesFriendStories: Bool {
        guard !viewModel.isUserScope else { return false }
#if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("--legacy-stories")
#else
        return true
#endif
    }

    var showsSocialFeedPreview: Bool {
        // The presentation works with the active environment's feed. Mock
        // data remains an explicit launch option, never a UI requirement.
        !viewModel.isUserScope
    }

    private var usesHomePostMap: Bool {
        guard !viewModel.isUserScope else { return false }
        if environment.backend != nil { return true }
#if DEBUG && targetEnvironment(simulator)
        // A normal mock home offers the same map flow as a signed-in home.
        return !ProcessInfo.processInfo.arguments.contains("--legacy-stories")
#elseif MAP_INLINE_POST_DEVICE_PREVIEW
        return true
#else
        return false
#endif
    }

    private var usesNotebookPrototype: Bool {
        usesHomePostMap && editablePostPreview.supportsNotebookEditing
    }

    private func configureEditablePostStore() {
        guard usesHomePostMap else { return }
        if let backend = environment.backend {
            editablePostPreview.configure(backend: backend)
        } else {
            editablePostPreview.configure(accountID: environment.currentUser.id)
#if DEBUG && targetEnvironment(simulator)
            if MapNotebookMergePreview.requested { return }
#endif
            editablePostPreview.reconcileOrganizerLibrary(viewModel.postLocationLibrary)
        }
    }

    private func organizerJourney(for id: UUID) -> JourneyPost? {
        if let backend = environment.backend { return backend.journey(for: id) }
        let archive = environment.myMapArchive
        return archive.privateBubbleCatalog.first { $0.id == id }
            ?? archive.legacyJourneyCatalog.first { $0.id == id }
    }

    private var hasEditablePostSelection: Bool {
        usesHomePostMap && editablePostMapSnapshot.hasSelection
    }

    private var canBeginMapPostProbe: Bool {
        usesHomePostMap && mapWorkEnabled
            && !cardPresentation.isMounted && publishDestination == nil
            && queuedPublishDestination == nil && focusedJourneyHeader == nil
            && !isActivityPresented && !isActivityOverExperiencePresented
            && savedPlaceFeedback == nil && queuedPlaceFeedback == nil
    }

    private var isMovingEditablePost: Bool {
        editablePostDrag.isActive
    }

    private var isEditingPostMap: Bool {
        usesHomePostMap && editablePostDrag.isEditingMap
    }

    private var hasEditablePostFolder: Bool {
        usesHomePostMap && editablePostFolderID != nil
    }

    private var previewingFolderPost: Bool {
        hasEditablePostFolder && isEditablePostSheetMounted
    }

    /// This is the existing geographic permission area, not the dragged Post’s
    /// path. Reveal it before pickup and keep it visible across the handoff from
    /// the open collection to the map. Ordinary map browsing stays unshaded.
    private var showsPostPlacementArea: Bool {
        mapPostProbe != nil || isEditingPostMap
            || (usesHomePostMap && editablePostFolderID != nil && !isEditablePostSheetMounted)
    }

    @ViewBuilder
    private func mapActivityControl(unreadCount: Int) -> some View {
        if isEditingPostMap {
            Button("Done") { postEditor.finishEditing() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(.regularMaterial, in: Capsule())
                .buttonStyle(.plain)
                .environment(\.colorScheme, usesLightMapChrome ? .dark : .light)
                .disabled(editablePostDrag.isActive)
                .accessibilityLabel("Finish editing map")
                .accessibilityIdentifier("maptalk.editable-post.finish-map-edit")
        } else {
            MapTalkActivityButton(unreadCount: unreadCount, usesDarkMaterial: usesLightMapChrome,
                action: requestActivity)
        }
    }



    private func beginMapPostProbe(at coordinate: CLLocationCoordinate2D) {
        guard canBeginMapPostProbe, CLLocationCoordinate2DIsValid(coordinate) else { return }
        postEditor.closeFolder()
        flightController.cancelActiveTransition()
        viewModel.cancelPendingLocationFocus()
        mapPostPinName = ""
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // The same home Map owns the pin. Neither its viewport nor its identity changes.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            mapPostProbe = .init(accountID: environment.currentUser.id, coordinate: coordinate)
        }
        configureEditablePostStore()
        if viewModel.postLocationLibrary.coverage.contains(coordinate,
            currentLocation: viewModel.publishableLiveLocation) {
            editablePostPreview.openNew(at: coordinate)
            presentEditablePostSheet()
        } else if isEditablePostSheetMounted {
            postProbeAfterEditableSheet = mapPostProbe
            isEditablePostSheetPresented = false
        } else {
            editablePostPreview.close()
        }
        refreshMapPostPinCoverage()
    }

    private func dismissMapPostProbe() {
        editablePostDrag.cancel()
        if usesHomePostMap, mapPostProbe != nil || isEditablePostSheetMounted {
            if isEditablePostSheetMounted {
                // Retain the record and its parent folder until the native
                // slide finishes. Close and swipe-down have the same return.
                postProbeAfterEditableSheet = nil
                isEditablePostSheetPresented = false
                return
            }
            editablePostPreview.close()
            positionedEditablePostLocationID = nil
        }
        postEditor.closeFolder()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { mapPostProbe = nil; mapPostPinName = "" }
    }

    private func finishMapPostProbe() {
        guard usesHomePostMap, let probe = mapPostProbe, isMapPostPinAllowed(probe) else { return }
        configureEditablePostStore()
        editablePostPreview.openNew(at: probe.coordinate)
        if !usesNotebookPrototype, var record = editablePostPreview.selectedRecord {
            record.placeName = mapPostPinName
            editablePostPreview.update(record)
        }
        presentEditablePostSheet()
    }

    private func isMapPostPinAllowed(_ probe: MapPostProbeRequest) -> Bool {
        guard probe.accountID == environment.currentUser.id else { return false }
        return viewModel.postLocationLibrary.coverage.contains(probe.coordinate,
            currentLocation: viewModel.publishableLiveLocation)
    }

    private func refreshMapPostPinCoverage() {
        guard showsPostPlacementArea else { return }
        mapPostPinCoverage.update(library: viewModel.postLocationLibrary, origin: viewModel.publishableLiveLocation)
    }

    // The home map supplies publication policy and sheet navigation. All pin and
    // folder interactions are owned by the same editor as the profile map.
    private var postEditor: MapPostEditor {
        let owner = environment.currentUser.id
        return MapPostEditor(drag: editablePostDrag, ownerID: owner, editingEnvironment: environment,
            snapshot: { editablePostMapSnapshot }, store: { editablePostPreview },
            enabled: { environment.currentUser.id == owner && canBeginMapPostProbe },
            sheetVisible: { isEditablePostSheetMounted },
            expanded: { isEditablePostSheetMounted && editablePostDetent == .large },
            previewID: { editablePostPreview.selectedID },
            preview: { openEditablePostRecord($0, exact: $1) }, dismissPreview: dismissMapPostProbe,
            create: beginMapPostProbe,
            permits: { viewModel.postLocationLibrary.coverage.contains($0, currentLocation: viewModel.publishableLiveLocation) },
            beforeLift: {
                flightController.cancelActiveTransition()
                viewModel.cancelPendingLocationFocus()
                mapPostPinCoverage.update(library: viewModel.postLocationLibrary, origin: viewModel.publishableLiveLocation)
            },
            beforeOpen: { id in
                flightController.cancelActiveTransition()
                viewModel.cancelPendingLocationFocus()
                if isEditablePostSheetMounted {
                    pendingEditablePostFolderID = id
                    postProbeAfterEditableSheet = nil
                    cardPresentation.discardPendingPresentation()
                    isEditablePostSheetPresented = false
                    return false
                }
                editablePostPreview.close()
                positionedEditablePostLocationID = nil
                mapPostProbe = nil
                return true
            },
            didClose: { pendingEditablePostFolderID = nil },
            didMoveSelection: { selected in
                positionedEditablePostLocationID = selected.locationID
                mapPostProbe = .init(accountID: owner, coordinate: selected.coordinate)
            },
            usesPlaceNames: environment.backend != nil)
    }

    private func initializeEditablePostPreview() {
        configureEditablePostStore()
        guard environment.backend == nil,
              canBeginMapPostProbe, !didOpenEditablePostPreview else { return }
#if DEBUG && targetEnvironment(simulator)
        // An opt-in visual check on the real home map. It changes only the
        // starting camera/mode, never GPS, visits, saved entries or eligibility.
        let previewArguments = ProcessInfo.processInfo.arguments
        // The road demo has its own starting camera. Don't let the unrelated notebook demo
        // jump it back to a city view when its asynchronously loaded records arrive.
        if previewArguments.contains("--road-memory-demo") { return }
        if usesNotebookPrototype, MapNotebookMergePreview.requested
            || previewArguments.contains("--preview-post-placement-area") {
            let coverage = viewModel.postLocationLibrary.coverage
            let snapshot = editablePostPreview.mapObservation.snapshot
            let region: MKCoordinateRegion
            if MapNotebookMergePreview.requested {
                // The isolated notebook fixture also works on a fresh simulator
                // before its synthetic check-in archive has been hydrated.
                let anchor = coverage.areas.first?.coordinate ?? CLLocationCoordinate2D(latitude: 47.61, longitude: -122.33)
                guard let framed = MapNotebookMergePreview.seed(editablePostPreview, near: anchor) else { return }
                region = framed
            } else {
                guard let visited = coverage.areas.first else { return }
                let pin = snapshot.places.lazy.map(\.cover.coordinate).first { coverage.contains($0, currentLocation: nil) }
                region = MKCoordinateRegion(center: pin ?? visited.coordinate,
                                            latitudinalMeters: 16_000, longitudinalMeters: 16_000)
            }
            didOpenEditablePostPreview = true
            cameraPosition = .region(region)
            currentRegion = region
            if editablePostPreview.previewsPublication,
               let example = editablePostPreview.records.first(where: { $0.title == MapNotebookMergePreview.openingTitle }) {
                openEditablePostRecord(example.id, exact: true)
                return
            }
            editablePostDrag.startEditing()
            return
        }
#endif
        let places = editablePostPreview.mapObservation.snapshot.places
        guard let first = places.first else { return }
        didOpenEditablePostPreview = true
        let exampleID = (usesNotebookPrototype ? places.first(where: { $0.count > 1 }) ?? first : first).cover.id
        if !usesNotebookPrototype { openEditablePostRecord(exampleID) }
        // Frame the notebook example but let a real tap open it. Before the
        // launch camera settles there is no reliable on-screen folder anchor.
        let example = usesNotebookPrototype
            ? editablePostPreview.records.first(where: { $0.id == exampleID }) : editablePostPreview.selectedRecord
        if let record = example {
            // Frame this launch-only mock example above the card. Normal POI
            // flights and subsequent manual map movement are not changed.
            let region = MKCoordinateRegion(center: .init(
                latitude: max(-85, record.latitude - 0.016), longitude: record.longitude),
                span: .init(latitudeDelta: 0.08, longitudeDelta: 0.08))
            cameraPosition = .region(region)
            currentRegion = region
            positionedEditablePostLocationID = record.locationID
        }
    }

    private func openEditablePostRecord(_ id: UUID, exact: Bool = false) {
        // A sibling tap changes the existing pager, not the native sheet,
        // pending map probe or map camera.
        if exact, previewingFolderPost {
            guard isEditablePostSheetPresented, editablePostDetent != .large,
                  !editablePostDrag.isActive, let folder = editablePostFolderID,
                  editablePostPreview.records.contains(where: { $0.id == id && $0.locationID == folder })
            else { return }
            editablePostPreview.select(id)
            return
        }
        guard canBeginMapPostProbe,
              let record = editablePostPreview.records.first(where: { $0.id == id }) else { return }
        flightController.cancelActiveTransition()
        viewModel.cancelPendingLocationFocus()
        // A tile opens a child preview, not a new map destination. Keep its
        // folder/anchor behind the sheet so either close gesture returns here.
        let openedFromFolder = exact && editablePostFolderID == record.locationID
        if !openedFromFolder { postEditor.closeFolder() }
        if exact { editablePostPreview.select(id) }
        else if usesNotebookPrototype { editablePostPreview.openNotebookAtPlace(containing: id) }
        else { editablePostPreview.openLatestRecordAtPlace(containing: id) }
        if openedFromFolder {
            positionedEditablePostLocationID = record.locationID
        }
        mapPostProbe = .init(accountID: environment.currentUser.id, coordinate: record.coordinate)
        refreshMapPostPinCoverage()
        presentEditablePostSheet()
    }

    private func presentEditablePostSheet() {
        guard usesHomePostMap, editablePostPreview.selectedRecord != nil,
              !isEditablePostSheetMounted else { return }
        editablePostDetent = .fraction(ProfileCardPagingLayout.postFraction)
        postProbeAfterEditableSheet = nil
        isEditablePostSheetMounted = true
        // Existing feed selections wait for this native sheet's actual dismissal,
        // rather than trying to present a second controller over the editor.
        cardPresentation.nativePresentationBegan()
        isEditablePostSheetPresented = true
    }

    private func finishEditablePostSheet() {
        organizerBubble = nil
        editablePostDrag.cancel()
        editablePostDrag.sheetFrame = .zero
        isEditablePostSheetMounted = false
        editablePostPreview.close()
        positionedEditablePostLocationID = nil
        mapPostProbe = postProbeAfterEditableSheet
        postProbeAfterEditableSheet = nil
        mapPostPinName = ""
        cardPresentation.nativeTransitionEnded()
        if let locationID = pendingEditablePostFolderID {
            pendingEditablePostFolderID = nil
            editablePostFolderID = locationID
            editablePostDrag.folderFrame = .zero
            cardPresentation.discardPendingPresentation()
            return
        }
        if let locationID = editablePostFolderID,
           !editablePostPreview.mapObservation.snapshot.places.contains(where: { $0.id == locationID && $0.count > 1 }) {
            postEditor.closeFolder()
        }
        _ = cardPresentation.resumePendingPresentation()
    }

    private func keepEditablePostVisible(using mapProxy: MapProxy, canvasSize: CGSize,
                                         topChromeBottom: CGFloat) {
        guard mapWorkEnabled, usesHomePostMap, !editablePostDrag.isActive, mapPostProbe != nil,
              let record = editablePostPreview.selectedRecord,
              positionedEditablePostLocationID != record.locationID,
              let camera = currentCamera,
              let projected = mapProxy.convert(record.coordinate, to: .local) else { return }
        // Reveal a place once; paging/adding its Posts must not recenter the map.
        // Subsequent map gestures remain entirely the user's.
        positionedEditablePostLocationID = record.locationID
        guard let target = FriendFootprintSelectionCameraPolicy.targetPoint(
            projectedPoint: projected, canvasSize: canvasSize,
            topChromeBottom: topChromeBottom,
            compactSheetFraction: min(0.65, 416 / max(1, canvasSize.height))),
              let targetCoordinate = mapProxy.convert(target, from: .local) else { return }
        let center = FriendFootprintSelectionCameraPolicy.adjustedCenter(
            selectedCoordinate: record.coordinate, coordinateAtTargetPoint: targetCoordinate,
            currentCenter: camera.centerCoordinate)
        flightController.cancelActiveTransition()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            cameraPosition = .camera(.init(centerCoordinate: center, distance: camera.distance,
                heading: camera.heading, pitch: camera.pitch))
        }
    }

    private func selectMapRecommendationIfNeeded(in groups: [FriendStoryGroup]) {
        guard usesHomePostMap else { return }
        postRecommendations.configure(accountID: environment.currentUser.id,
            pages: groups.flatMap(\.pages).filter { viewModel.user(for: $0.authorID) != nil },
            authorizedFriendIDs: Set((viewModel.postFeedRecords ?? []).filter { $0.visibility == "friends" }.map(\.id)),
            usesDemoGeography: environment.backend == nil)
    }

    private func openMapRecommendation(_ page: FriendStoryPage, geometry: GeometryProxy) {
        guard usesHomePostMap,
              let current = postFeedGroups.flatMap(\.pages).first(where: {
                  $0.id == page.id && $0.authorID == page.authorID
              }) else { return }
        let order = postRecommendations.beginBrowsing(pageID: current.id)
        guard !order.isEmpty else { return }
        let ids = Set(order)
        let groups = postFeedGroups.compactMap { group -> FriendStoryGroup? in
            let pages = group.pages.filter { ids.contains($0.id) }
            guard !pages.isEmpty else { return nil }
            return FriendStoryGroup(authorID: group.authorID, user: group.user,
                pages: pages, viewedKeys: storyReadStore.viewedKeys)
        }
        openFriendStory(authorID: current.authorID, groups: groups,
            geometry: geometry, postPreviewPageID: current.id, postRecommendationOrder: order)
    }

    // Split the existing feed for presentation without changing membership
    // or publication visibility on the server.
    func previewGroups(_ groups: [FriendStoryGroup], posts: Bool) -> [FriendStoryGroup] {
        groups.compactMap { group in
            let pages = group.pages.filter { page in
                if case .reel = page.content { return posts }
                return !posts
            }
            guard !pages.isEmpty else { return nil }
            return FriendStoryGroup(authorID: group.authorID, user: group.user,
                pages: pages, viewedKeys: storyReadStore.viewedKeys)
        }
    }

    func postPreviewPage(in groups: [FriendStoryGroup]) -> FriendStoryPage? {
        MapTalkPostEntryPage.resolve(in: groups, resumePageID: postPreviewResumePageID)
    }

    @discardableResult
    func resumePostPreview(pageID: String, geometry: GeometryProxy) -> Bool {
        guard showsSocialFeedPreview, mapWorkEnabled,
              publishDestination == nil, queuedPublishDestination == nil,
              !isActivityPresented, !isActivityOverExperiencePresented else { return false }
        let groups = postFeedGroups
        guard let page = MapTalkPostEntryPage.resolve(in: groups, resumePageID: pageID) else {
            return false
        }
        // Fly from the visible map. The original return camera stays stored
        // in navigation; restoring it here would teleport before the flight.
        openFriendStory(authorID: page.authorID, groups: groups,
            geometry: geometry, postPreviewPageID: page.id)
        return true
    }

    func refreshPostPreview(groups: [FriendStoryGroup], geometry: GeometryProxy) {
        guard showsSocialFeedPreview,
              let page = MapTalkPostEntryPage.refreshTarget(in: groups,
                currentPageID: friendStoryNavigation.session?.currentPage?.id,
                viewedKeys: storyReadStore.viewedKeys) else { return }
        // A deliberate refresh adopts the latest mock feed snapshot, while
        // keeping the native card open and the POI/map browsing state separate.
        openFriendStory(authorID: page.authorID, groups: groups,
            geometry: geometry, postPreviewPageID: page.id)
    }

    func rememberPreviewCursor() {
        guard showsSocialFeedPreview, environment.recordedRoads.mapPlaybackID == nil,
              let session = friendStoryNavigation.session else { return }
        if isBrowsingPostPreview {
            postPreviewResumePageID = session.currentPage?.id ?? postPreviewResumePageID
        } else {
            previewStoryResumePageIDs.merge(session.resumePageIDs) { _, latest in latest }
        }
    }

    var friendStoryGroups: [FriendStoryGroup] {
        let roadPlaces: [RatedPOI]
        if showsRecordedRoad {
            let recent = environment.recordedRoads.records.filter { StoryReadKeys.isFresh($0.createdAt, asOf: .now) }
            roadPlaces = FriendStoryFeed.roadStoryPlaces(recent)
        } else { roadPlaces = [] }
        let ownRoads: FriendStoryFeed.OwnRoads? = environment.backend.flatMap { store in
            guard showsRecordedRoad, store.isActive, store.user.id == environment.currentUser.id else { return nil }
            return .init(viewerID: store.user.id, records: store.roadRecords.value)
        }
        return FriendStoryFeed.groups(
            reals: viewModel.activityReels,
            ratedPOIs: viewModel.activityPOIs,
            roadPlaces: roadPlaces,
            backendRecords: viewModel.friendStoryRecords,
            ownRoads: ownRoads,
            viewedKeys: storyReadStore.viewedKeys,
            userProvider: viewModel.user(for:)
        )
    }

    var postFeedGroups: [FriendStoryGroup] {
        FriendStoryFeed.postGroups(
            reals: viewModel.postFeedRecords == nil ? viewModel.activityReels : viewModel.postFeedReels,
            backendRecords: viewModel.postFeedRecords,
            viewedKeys: storyReadStore.viewedKeys,
            userProvider: viewModel.user(for:)
        )
    }

    /// Compare payload changes too: RealPost equality intentionally only compares
    /// identity, which otherwise hides progressive media and caption updates.
    func friendStoryRevision(_ groups: [FriendStoryGroup]) -> [String] {
        groups.flatMap { group in
            [group.id.uuidString, group.user?.handle ?? "", group.user?.avatarURL?.absoluteString ?? ""] + group.pages.map { page in
                var hash = Hasher()
                hash.combine(page.id)
                hash.combine(page.publishedAt)
                hash.combine(page.expiresAt)
                hash.combine(page.readKey)
                hash.combine(page.locationKey)
                hash.combine(page.coordinate?.latitude)
                hash.combine(page.coordinate?.longitude)
                hash.combine(page.expectedMedia)
                switch page.content {
                case let .reel(reel):
                    hash.combine(reel.message)
                    hash.combine(reel.attachments)
                    hash.combine(reel.capsuleId)
                case let .poi(place, checkIn, media):
                    hash.combine(place.id)
                    hash.combine(place.poi.name)
                    hash.combine(place.poi.category)
                    hash.combine(checkIn)
                    hash.combine(media)
                }
                return String(hash.finalize())
            }
        }
    }

    func friendStoryMapSnapshot() -> FriendStoryNavigation.MapSnapshot {
        if let landing = flightController.pendingLandingRegion {
            return .init(camera: nil, region: landing)
        }
        return .init(camera: currentCamera, region: currentRegion)
    }

    func restoreFriendStoryCamera(_ snapshot: FriendStoryNavigation.MapSnapshot) {
        flightController.cancelActiveTransition()
        pendingRegionCause = .other
        if let camera = snapshot.camera { cameraPosition = .camera(camera) }
        else if let region = snapshot.region { cameraPosition = .region(region) }
        currentRegion = snapshot.region
        currentCamera = snapshot.camera
    }

    /// Profile places are a temporary map detail, not another page in the
    /// author's Post history. Repeated pin taps keep the first return point.
    func openProfilePlace(_ rated: RatedPOI, focus: Bool) {
        guard isProfilePostBrowsing, focusedJourneyHeader == nil,
              let place = viewModel.publicPlaceDetails(id: rated.id, latestPublicPlace: rated) else { return }
        if profilePlacePreview == nil {
            let postID = experiencePresentation.isPresented && profileShowsPostCard
                ? selectedRealId : nil
            profilePlacePreview = ProfilePlacePreview(
                returnPostID: postID,
                returnWasExpanded: experiencePresentation.isExpanded,
                returnCamera: friendStoryMapSnapshot()
            )
        }
        viewModel.cancelPendingLocationFocus()
        flightController.cancelActiveTransition()
        poiTransitionSourceID = .place(place.id)
        poiOverviewID = place.id
        pendingViewedStoryKey = nil
        selectedFriendFootprintID = nil
        selectedRealId = nil
        selectedStoryId = place.id
        activeExperience = .poi(rated: place, nonce: UUID())
        profileCardMotion.isPaging = false
        configureProfileCardHeight()
        if focus {
            pendingRegionCause = .poi
            viewModel.focus(on: place)
        }
        experiencePresentation.presentNewContent()
    }

    /// Both the close button and native swipe dismissal return to the same
    /// still-public Post. Never resurrect an old selection from a closed card.
    @discardableResult
    func restoreProfilePostAfterPlace() -> Bool {
        guard let preview = profilePlacePreview else { return false }
        profilePlacePreview = nil
        guard isProfilePostBrowsing, focusedJourneyHeader == nil,
              let postID = preview.returnPostID,
              !viewModel.withdrawnPublicMemoryIDs.contains(postID),
              let post = viewModel.mapRenderReels(retaining: nil).first(where: { $0.id == postID }) else {
            return false
        }
        viewModel.cancelPendingLocationFocus()
        poiOverviewID = nil
        poiTransitionSourceID = nil
        selectedFriendFootprintID = nil
        selectedStoryId = postID
        selectedRealId = postID
        if let item = viewModel.activeFeedItems.first(where: { $0.id == postID }),
           case .real = item.source {
            viewModel.retainActiveFeedItem(id: postID)
            pendingViewedStoryKey = item.isFresh ? item.readKey : nil
            activeExperience = .sequence(nonce: UUID())
        } else {
            viewModel.releaseRetainedActiveFeedItem()
            pendingViewedStoryKey = nil
            activeExperience = .real(real: post, nonce: UUID())
        }
        profileCardMotion.isPaging = false
        configureProfileCardHeight()
        restoreFriendStoryCamera(preview.returnCamera)
        if preview.returnWasExpanded {
            experiencePresentation.presentExpandedContent()
        } else {
            experiencePresentation.presentNewContent()
        }
        reelAlignTrigger &+= 1
        return true
    }

    /// All home POI pins use the same standalone place history as older
    /// footprints. Opening a place neither creates nor consumes a people feed.
    func openHomeMapPlaceHistory(_ rated: RatedPOI) {
        openHomePlace(id: rated.id, experience: .poi(rated: rated, nonce: UUID()))
    }

    private func homePinLayer(insideBubble: Bool = false) -> HomeMapPersonalPOILayer {
        let store = !viewModel.isUserScope && !insideBubble
            && environment.myMapArchive.currentUserID == environment.currentUser.id
            ? environment.personalPOIPins : nil
        return HomeMapPersonalPOILayer(store: store, canonicalID: {
            environment.backend?.canonicalPlaceID(for: $0) ?? $0
        })
    }

    private func openHomePin(_ pin: PersonalPOIPin) {
        guard MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: viewModel.isUserScope, isInsideBubble: focusedJourneyHeader != nil),
              environment.personalPOIPins.ownerID == environment.currentUser.id,
              environment.myMapArchive.currentUserID == environment.currentUser.id,
              environment.personalPOIPins.pins[pin.id] != nil else { return }
        let publicID = environment.backend?.canonicalPlaceID(for: pin.id) ?? pin.id
        openHomePlace(id: pin.id, experience: .personalPin(pin: pin,
            publicPlace: viewModel.publicPlaceDetails(id: publicID),
            ownerID: environment.currentUser.id, nonce: UUID()))
    }

    private func openHomePlace(id: UUID, experience: ActiveExperience) {
        guard mapWorkEnabled, publishDestination == nil, queuedPublishDestination == nil else { return }
        finishFriendStory(restoreMap: false)
        viewModel.cancelPendingLocationFocus()
        flightController.cancelActiveTransition()
        pendingViewedStoryKey = nil
        poiTransitionSourceID = .place(id)
        isBrowsingPostPreview = false
        poiOverviewID = nil
        selectedFriendFootprintID = nil
        selectedStoryId = id
        selectedRealId = nil
        viewModel.releaseRetainedActiveFeedItem()
        activeExperience = experience
        experiencePresentation.presentNewContent()
    }

    private func mapRoadGroup(_ id: UUID) -> FriendStoryGroup? {
        guard let road = environment.recordedRoads.road(id: id) else { return nil }
        let backend = environment.backend
        let owner = environment.currentUser.id
        let record = backend?.roadRecords.value.first { $0.id == id }
        guard backend == nil || (backend?.isActive == true && backend?.user.id == owner && record != nil) else { return nil }
        return FriendStoryFeed.mapRoadGroup(for: road, record: record, viewerID: owner, user: viewModel.user(for: road.ownerID))
    }

    private func openMapRoad(_ id: UUID, geometry: GeometryProxy) {
        guard allowsRoadMemoryTap else {
            environment.recordedRoads.clearMapSelection()
            return
        }
        cardPresentation.perform(in: .personStory) {
            guard environment.recordedRoads.mapPlaybackID == id else { return }
            guard allowsRoadMemoryTap, let group = mapRoadGroup(id) else {
                environment.recordedRoads.clearMapSelection()
                return
            }
            poiTransitionSourceID = nil // A line is not an avatar or a place annotation.
            showFriendStory(authorID: group.authorID, groups: [group], geometry: geometry,
                            postPreviewPageID: nil, fromMapRoad: true)
        }
    }

    func openFriendStory(authorID: UUID, groups: [FriendStoryGroup], geometry: GeometryProxy,
                         postPreviewPageID: String? = nil, postRecommendationOrder: [String]? = nil) {
        let flow: MapTalkFeedPresentation = showsSocialFeedPreview && postPreviewPageID != nil
            ? .posts : .personStory
        cardPresentation.perform(in: flow) {
            guard mapWorkEnabled, publishDestination == nil, queuedPublishDestination == nil else { return }
            if flow == .personStory { poiTransitionSourceID = .author(authorID) }
            showFriendStory(authorID: authorID, groups: groups, geometry: geometry,
                            postPreviewPageID: postPreviewPageID, postRecommendationOrder: postRecommendationOrder)
        }
    }

    /// A root selection replaces content inside the existing card surface.
    func showFriendStory(authorID: UUID, groups: [FriendStoryGroup], geometry: GeometryProxy,
                         postPreviewPageID: String?, postRecommendationOrder: [String]? = nil, fromMapRoad: Bool = false) {
        rememberPreviewCursor()
        if !fromMapRoad { environment.recordedRoads.clearMapSelection() }
        if usesHomePostMap && postPreviewPageID == nil { postRecommendations.endBrowsing() }
        isBrowsingPostPreview = showsSocialFeedPreview && postPreviewPageID != nil
        viewModel.cancelPendingLocationFocus()
        pendingViewedStoryKey = nil
        // Choosing a new root isn't Back, even within the same feed. Fly
        // directly from the visible child; don't restore its parent first.
        if !friendStoryNavigation.routes.isEmpty {
            friendStoryNavigation.lastLocationKey = nil
            friendStoryNavigation.lastViewportSize = nil
            friendStoryNavigation.lastFocusedAuthorID = nil
        }
        friendStoryNavigation.begin(groups: groups, authorID: authorID,
            viewedKeys: storyReadStore.viewedKeys, origin: friendStoryMapSnapshot())
        if let postRecommendationOrder {
            friendStoryNavigation.session?.applyPostRecommendationOrder(postRecommendationOrder)
            // Ranking may start with a different author than a revisited pin.
            _ = friendStoryNavigation.session?.selectAuthor(id: authorID)
        }
        if showsSocialFeedPreview, !fromMapRoad,
           let pageID = postPreviewPageID ?? previewStoryResumePageIDs[authorID] {
            friendStoryNavigation.session?.selectPage(id: pageID)
        }
        guard let page = friendStoryNavigation.session?.currentPage else { return }
        activeExperience = nil
        focusedJourneyHeader = nil
        journeyEntry = nil
        journeyStack = []
        selectedFriendFootprintID = nil
        // An explicit root tap (avatar, Posts entry) follows the same policy
        // as a map marker: start compact in place. Horizontal paging keeps
        // its current detent and never goes through this root-opening path.
        experiencePresentation.presentNewContent()
        focusFriendStoryPage(page, geometry: geometry)
    }

    func finishFriendStory(restoreMap: Bool) {
        if showsRecordedRoad { environment.recordedRoads.setStoryRoad(nil) }
        guard friendStoryNavigation.isActive || friendStoryNavigation.origin != nil else { return }
        rememberPreviewCursor()
        environment.recordedRoads.clearMapSelection()
        if usesHomePostMap { postRecommendations.endBrowsing() }
        isBrowsingPostPreview = false
        flightController.cancelActiveTransition()
        if restoreMap, let origin = friendStoryNavigation.origin { restoreFriendStoryCamera(origin) }
        friendStoryNavigation.clear()
        selectedStoryId = nil
        selectedRealId = nil
        selectedFriendFootprintID = nil
        activeExperience = nil
        pendingViewedStoryKey = nil
        viewModel.releaseRetainedActiveFeedItem()
    }

    func reconcileFriendStories(geometry: GeometryProxy) {
        guard friendStoryNavigation.isActive else { return }
        let previousPage = friendStoryNavigation.session?.currentPage?.id
        var unavailable = viewModel.withdrawnPublicMemoryIDs
        if !isBrowsingPostPreview, !unavailable.isEmpty, let store = environment.backend,
           store.isActive, store.user.id == environment.currentUser.id {
            // Withdrawing one's road removes public access, not one's own copy.
            for road in store.roadRecords.value where road.ownerId == store.user.id { unavailable.remove(road.id) }
        }
        friendStoryNavigation.session?.invalidate(memoryIDs: unavailable,
            chronologicalPosts: isBrowsingPostPreview)
        if isBrowsingPostPreview {
            friendStoryNavigation.session?.reconcilePosts(with: postFeedGroups)
        } else if let id = environment.recordedRoads.mapPlaybackID {
            // The source of a line tap is the authorized map snapshot, not the
            // 24-hour avatar rail. A withdrawal/deletion still closes the card.
            friendStoryNavigation.session?.reconcile(with: mapRoadGroup(id).map { [$0] } ?? [])
        } else {
            let refreshedGroups = showsSocialFeedPreview
                ? previewGroups(friendStoryGroups, posts: false) : friendStoryGroups
            friendStoryNavigation.session?.reconcile(with: refreshedGroups)
        }
        guard let page = friendStoryNavigation.session?.currentPage else {
            finishFriendStory(restoreMap: false)
            cardPresentation.dismiss()
            return
        }
        // A revoked member cannot survive through a previously opened child.
        let withdrawn = viewModel.withdrawnPublicMemoryIDs
        if friendStoryNavigation.routes.contains(where: { route in
            switch route.content {
            case let .reel(reel): return withdrawn.contains(reel.id)
            case let .place(place): return place.checkIns.contains { withdrawn.contains($0.id) }
            case let .bubble(scope):
                return scope.journey.reels.contains { withdrawn.contains($0.id) }
                    || scope.journey.pois.contains { $0.checkIns.contains { withdrawn.contains($0.id) } }
            }
        }) {
            if let parent = friendStoryNavigation.routes.first {
                restoreFriendStoryCamera(parent.returnCamera)
                experiencePresentation.detent = parent.returnDetent == .large ? .large : experiencePresentation.compactDetent
            }
            friendStoryNavigation.routes = []
        }
        if previousPage != page.id {
            // A child may be focused somewhere else. Restore its parent before
            // applying same-place suppression for the replacement story page.
            if let parent = friendStoryNavigation.routes.first {
                restoreFriendStoryCamera(parent.returnCamera)
                experiencePresentation.detent = parent.returnDetent == .large ? .large : experiencePresentation.compactDetent
            }
            friendStoryNavigation.routes = []
            focusFriendStoryPage(page, geometry: geometry)
        }
    }

    func friendStoryPlace(_ id: UUID) -> RatedPOI? {
        // The expanded original card has public place history; the compact
        // story continues to reference only its exact original check-in.
        viewModel.publicPlaceDetails(id: id)
            ?? friendStoryNavigation.session?.groups.flatMap(\.pages).compactMap { page in
                if case let .poi(place, _, _) = page.content, place.id == id { return place }
                return nil
            }.first
    }

    func focusFriendStoryPage(_ page: FriendStoryPage, geometry: GeometryProxy) {
        guard mapWorkEnabled else { return }
        let road = showsRecordedRoad && !isBrowsingPostPreview
            ? environment.recordedRoads.records.first { $0.id == page.memoryID } : nil
        if showsRecordedRoad { environment.recordedRoads.setStoryRoad(road?.id) }
        let previousStoryID = selectedStoryId
        if showsSocialFeedPreview && isBrowsingPostPreview && friendStoryNavigation.routes.isEmpty {
            postPreviewResumePageID = page.id
            viewModel.postFeedDidSelect(memoryID: page.memoryID)
            // Posts keep their own cursor and pagination, but share the map
            // camera: every selected Post should show where it happened.
        }
        switch page.content {
        case let .reel(reel):
            selectedStoryId = reel.id
            selectedRealId = reel.id
        case let .poi(place, _, _):
            selectedStoryId = place.id
            selectedRealId = nil
        }
        if selectedStoryId != previousStoryID || friendStoryNavigation.lastFocusedAuthorID != page.authorID {
            reelAlignTrigger &+= 1
        }
        guard let locationKey = page.locationKey else {
            // A location-less update must not finish the previous person's
            // delayed dive after the author has already changed.
            flightController.cancelActiveTransition()
            friendStoryNavigation.lastLocationKey = nil
            friendStoryNavigation.lastViewportSize = nil
            friendStoryNavigation.lastFocusedAuthorID = nil
            return
        }
        guard friendStoryNavigation.needsMapFocus(locationKey: locationKey,
            viewportSize: geometry.size, authorID: page.authorID) else { return }
        // A chronological Post is one destination, not a route containing
        // every place this author has ever published. POI story framing stays.
        let browsingCoordinates = isBrowsingPostPreview ? nil
            : friendStoryNavigation.session?.currentGroup?.pages.compactMap(\.coordinate)
        // Both detents share one selection and camera. Switching a post while
        // expanded must not leave the map at the previous post on return.
        friendStoryNavigation.lastLocationKey = locationKey
        friendStoryNavigation.lastViewportSize = geometry.size
        friendStoryNavigation.lastFocusedAuthorID = page.authorID
        switch page.content {
        case let .reel(reel):
            focusFriendStoryContent(.real(reel, viewModel.user(for: reel.userId)),
                geometry: geometry, browsingCoordinates: browsingCoordinates)
        case let .poi(place, _, _):
            focusFriendStoryContent(.poi(place), geometry: geometry, browsingCoordinates: browsingCoordinates)
        }
    }

    func focusFriendStoryContent(_ mode: ExperienceDetailView.Mode, geometry: GeometryProxy,
                                 browsingCoordinates: [CLLocationCoordinate2D]? = nil) {
        guard mapWorkEnabled else { return }
        viewModel.cancelPendingLocationFocus()
        let region: MKCoordinateRegion
        let cause: RegionChangeCause
        switch mode {
        case let .real(reel, _):
            guard CLLocationCoordinate2DIsValid(reel.center) else { return }
            region = viewModel.region(for: reel)
            cause = .real
        case let .poi(place):
            guard CLLocationCoordinate2DIsValid(place.poi.coordinate) else { return }
            region = viewModel.region(for: place)
            cause = .poi
        case let .journey(journey):
            let bubbleHeaderFraction = friendStoryNavigation.isBrowsingBubble
                ? FriendStoryLayout.floatingHeight / max(1, geometry.size.height) : 0
            guard let target = MapJourneyCamera.target(for: journey, size: geometry.size,
                safeAreaBottom: geometry.safeAreaInsets.bottom,
                compactFraction: activePreviewFraction + bubbleHeaderFraction) else { return }
            flightController.cancelActiveTransition()
            withAnimation(.easeInOut(duration: 0.28)) { cameraPosition = .region(target.region) }
            currentRegion = target.region
            return
        }
        // The Map ignores safe areas, while this outer GeometryReader does
        // not. Use the full canvas before subtracting chrome; otherwise the
        // same safe areas shrink the useful map twice and inflate lift height.
        let canvasSize = CGSize(
            width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
            height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom)
        let viewport = MapCameraViewport(size: canvasSize,
            topInset: MapTalkTopChromeLayout.height(safeAreaTop: geometry.safeAreaInsets.top, showsStories: true),
            bottomInset: geometry.size.height * activePreviewFraction
                + geometry.safeAreaInsets.bottom
                + (isBrowsingPostPreview && !friendStoryNavigation.isBrowsingBubble
                    ? 0 : FriendStoryLayout.floatingHeight))
        flightController.handleRegionChange(currentRegion: currentRegion, targetRegion: region,
            cause: cause, viewport: viewport, browsingCoordinates: browsingCoordinates,
            cameraPosition: cameraPositionStore.commandBinding) { currentRegion = $0 }
    }

    func searchNearbyPlaces(_ query: String) async -> MapTalkNearbyPlaceSearchResult {
        guard let location = viewModel.publishableLiveLocation else { return .init(options: []) }
        let publisher = environment.nearbyPOIRepo.searchResult(query, near: location.coordinate)
        for await result in publisher.values {
            guard !Task.isCancelled,
                  let currentLocation = viewModel.publishableLiveLocation else { return .init(options: []) }
            let places = result.places
            var matchingIDs = Set<UUID>()
            for place in places {
                let canonicalID = environment.backend?.canonicalPlaceForSelection(place.poi).id ?? place.id
                matchingIDs.insert(canonicalID)
            }
            // GPS can change while Apple's request is in flight. Revalidate
            // every candidate against the current fix before displaying it.
            let options = viewModel.nearbyPlaceOptions(near: currentLocation,
                withinMeters: POISelectionPolicy.searchRadius, matching: places)
            let matchingOptions = options.filter { option in
                query.isEmpty || matchingIDs.contains(option.id) || option.place.poi.name.localizedStandardContains(query)
            }
            return .init(options: MapTalkNearbyPlaceOption.ranked(matchingOptions, query: query), issue: result.issue)
        }
        return .init(options: [], issue: .temporarilyUnavailable)
    }

    func updateStandalonePlacePreview(from places: [RatedPOI]) {
        // Metadata renders before media downloads. Refresh the selected card in
        // place as photos arrive, preserving its detent, identity and map camera.
        switch activeExperience {
        case let .poi(previous, nonce):
            if let current = viewModel.publicPlaceDetails(id: previous.id,
                latestPublicPlace: places.first { $0.id == previous.id }), current != previous {
                activeExperience = .poi(rated: current, nonce: nonce)
            }
        case let .friendPlace(previous, sourceID, nonce):
            if let current = viewModel.publicPlaceDetails(id: previous.id,
                latestPublicPlace: places.first { $0.id == previous.id }), current != previous {
                activeExperience = .friendPlace(rated: current, sourceID: sourceID, nonce: nonce)
            }
        default:
            break
        }
    }

    func dismissWithdrawnPreview() {
        selectedRealId = nil
        selectedStoryId = nil
        selectedFriendFootprintID = nil
        activeExperience = nil
        cardPresentation.dismiss()
        pendingViewedStoryKey = nil
    }

    var selectedStandalonePOI: RatedPOI? {
        if case let .place(place)? = friendStoryNavigation.routes.last?.content { return place }
        if friendStoryNavigation.routes.isEmpty,
           case let .poi(place, _, _)? = friendStoryNavigation.session?.currentPage?.content {
            // Only the story pager uses a synthetic POI wrapper. Never retain its category pin on the map.
            if showsRecordedRoad, environment.recordedRoads.road(id: place.id) != nil { return nil }
            return place
        }
        guard case let .poi(rated, _)? = activeExperience else { return nil }
        return rated
    }

    var selectedStandaloneReel: RealPost? {
        if case let .reel(reel)? = friendStoryNavigation.routes.last?.content { return reel }
        if friendStoryNavigation.routes.isEmpty,
           case let .reel(reel)? = friendStoryNavigation.session?.currentPage?.content { return reel }
        guard case let .real(real, _)? = activeExperience else { return nil }
        return real
    }

    var friendStoryMapSelection: UUID? {
        if let route = friendStoryNavigation.routes.last {
            switch route.content {
            case let .place(place): return place.id
            case let .reel(reel): return reel.id
            case .bubble: return route.selectedID
            }
        }
        guard let page = friendStoryNavigation.session?.currentPage else { return nil }
        switch page.content {
        case let .reel(reel): return reel.id
        case let .poi(place, _, _): return place.id
        }
    }

    func refreshFriendFootprintVisibility(
        using mapProxy: MapProxy,
        canvasSize: CGSize,
        topChromeBottom: CGFloat,
        region: MKCoordinateRegion,
        footprints: [MapTalkFriendFootprint],
        primaryCoordinates: [CLLocationCoordinate2D],
        selectedFootprintID: String?
    ) {
        guard mapWorkEnabled else { return }
        guard focusedJourneyHeader == nil, viewModel.isUserScope == false else {
            friendFootprintLayoutScheduler.cancel()
            friendFootprintVisibility = nil
            return
        }

        // Data, GPS and chrome changes can arrive during a pan or flight.
        // Project them only after the actual camera settles, using the latest
        // settled region rather than pairing an old region with a moving MapProxy.
        friendFootprintLayoutScheduler.request(canApply: {
            mapWorkEnabled && !flightController.isTransitionInProgress
        }) {
            applyFriendFootprintVisibility(
                using: mapProxy, canvasSize: canvasSize,
                topChromeBottom: topChromeBottom,
                region: friendFootprintLayoutScheduler.visibleRegion
                    ?? settledFriendFootprintRegion ?? region,
                footprints: footprints,
                primaryCoordinates: primaryCoordinates,
                selectedFootprintID: selectedFootprintID
            )
        }
    }

    func applyFriendFootprintVisibility(
        using mapProxy: MapProxy,
        canvasSize: CGSize,
        topChromeBottom: CGFloat,
        region: MKCoordinateRegion,
        footprints: [MapTalkFriendFootprint],
        primaryCoordinates: [CLLocationCoordinate2D],
        selectedFootprintID: String?
    ) {
        guard mapWorkEnabled, focusedJourneyHeader == nil, !viewModel.isUserScope else { return }
        // A data refresh at the same zoom keeps existing representatives.
        // Only an actual scale change gets a fresh spatial sample.
        let preserveVisibleRepresentatives = FriendFootprintSamplingContinuityPolicy
            .shouldPreserveRepresentatives(from: friendFootprintLayoutRegion, to: region)

        let layout = FriendFootprintViewportPolicy.layout(
            footprints: footprints,
            in: region,
            retaining: selectedFootprintID
        )
        let projectedPlaces = layout.places.compactMap { footprint in
            guard let point = mapProxy.convert(footprint.coordinate, to: .local),
                  let screenPoint = mapProxy.convert(footprint.coordinate, to: .global),
                  !FriendFootprintScreenOcclusionPolicy.isCoveredByControls(
                    projectedPoint: screenPoint, controlsFrame: mapControlsFrame
                  ) else { return nil as FriendFootprintProjectedPlace? }
            return FriendFootprintProjectedPlace(
                id: footprint.id,
                point: point,
                friendCount: footprint.friendIDs.count
            )
        }
        let reservedPoints = Array(
            primaryCoordinates.lazy.filter { coordinate in
                FriendFootprintViewportPolicy.contains(
                    coordinate,
                    in: region,
                    overscanFactor: 1.25
                )
            }.compactMap { coordinate in
                mapProxy.convert(coordinate, to: .local)
            }
        )
        let newVisibility = FriendFootprintScreenLayoutPolicy.visibility(
            projectedPlaces: projectedPlaces,
            reservedPoints: reservedPoints,
            canvasSize: canvasSize,
            topChromeBottom: topChromeBottom,
            selectedID: selectedFootprintID,
            previouslyVisibleIDs: preserveVisibleRepresentatives
                ? friendFootprintVisibility?.placeIDs ?? []
                : [],
            previouslyExpandedIDs: friendFootprintVisibility?.expandedPlaceIDs ?? [],
            previousDensityStyle: friendFootprintVisibility?.densityStyle
        )

        // Automatic layout must not inherit a sheet/flight animation and blink
        // annotations. A deliberate marker tap keeps its own selection feedback.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            friendFootprintLayoutRegion = region
            if friendFootprintVisibility != newVisibility {
                friendFootprintVisibility = newVisibility
            }
        }
    }

    func keepFriendFootprintVisible(
        footprint: MapTalkFriendFootprint,
        projectedPoint: CGPoint?,
        using mapProxy: MapProxy,
        canvasSize: CGSize,
        topChromeBottom: CGFloat
    ) {
        guard let camera = currentCamera,
              let targetPoint = FriendFootprintSelectionCameraPolicy.targetPoint(
            projectedPoint: projectedPoint,
            canvasSize: canvasSize,
            topChromeBottom: topChromeBottom,
            compactSheetFraction: ControlsLayout.previewFraction
        ),
              let coordinateAtTarget = mapProxy.convert(targetPoint, from: .local) else {
            return
        }
        let adjustedCenter = FriendFootprintSelectionCameraPolicy.adjustedCenter(
            selectedCoordinate: footprint.coordinate,
            coordinateAtTargetPoint: coordinateAtTarget,
            currentCenter: camera.centerCoordinate
        )
        let adjustedCamera = MapCamera(
            centerCoordinate: adjustedCenter,
            distance: camera.distance,
            heading: camera.heading,
            pitch: camera.pitch
        )

        pendingRegionCause = .other
        flightController.cancelActiveTransition()
        withAnimation(.easeOut(duration: 0.16)) {
            cameraPosition = .camera(adjustedCamera)
        }
    }

    /// The Bubble picker is another view of the person's private MyMap, not of
    /// the public map underneath the composer. POIs are projected to this
    /// person's check-ins so a shared landmark never leaks somebody else's
    /// activity into a Bubble preview.
    var myMapBubbleRecords: [UserMapRecord] {
        let archive = environment.myMapArchive
        let ownerID = archive.currentUserID

        let reelRecords = archive.privateReels
            .filter { $0.userId == ownerID }
            .map { reel in
                UserMapRecord(id: reel.id, timestamp: reel.activityDate, kind: .reel(reel))
            }

        let placeRecords = archive.privatePOIs.compactMap { rated -> UserMapRecord? in
            let personalVisits = rated.checkIns.filter { $0.userId == ownerID }
            guard let latestVisit = personalVisits.map(\.activityDate).max() else { return nil }

            var personalPlace = rated
            personalPlace.media = []
            personalPlace.checkIns = personalVisits
            personalPlace.comments = []
            personalPlace.endorsements = .init(hype: 0, solid: 0, meh: 0, questionable: 0)
            personalPlace.tags = []
            personalPlace.favoritesCount = 0
            return UserMapRecord(
                id: personalPlace.id,
                timestamp: latestVisit,
                kind: .poi(personalPlace)
            )
        }

        return (reelRecords + placeRecords)
            .sorted { $0.timestamp > $1.timestamp }
    }

    func completePublishing(
        _ draft: MapTalkPublishDraft,
        audience: MapPublishAudience,
        destination: MapTalkPublishDestination,
        requestID: UUID
    ) async throws {
        // POI is a live check-in. A Post can revisit an owned historical place
        // or a visited area, without pretending the person is there right now.
        let location: CLLocation
        switch draft {
        case let .reel(post):
            guard let selected = post.location else {
                throw BackendClientError.message("Choose a place for this post.")
            }
            guard let chosenLocation = viewModel.postPublicationLocation(for: selected) else {
                throw BackendClientError.message("Choose one of your post locations, or a point within 5 km of you or a place you've checked in.")
            }
            location = chosenLocation
        case .place:
            guard let liveLocation = viewModel.publishLocation(for: destination) else {
                environment.location.requestWhenInUse()
                throw BackendClientError.message("Finding your current location. Try again in a moment.")
            }
            location = liveLocation
        }

        let result: BackendPublishResult
        if let backend = environment.backend {
            result = try await backend.enqueuePublish(
                draft,
                audience: audience,
                location: location,
                requestID: requestID
            )
        } else {
            switch draft {
            case let .place(placeDraft):
                guard let place = viewModel.publishPlace(
                    placeDraft,
                    at: location,
                    audience: audience,
                    checkInID: requestID
                ) else {
                    throw BackendClientError.message("This place is no longer nearby. Choose a place at your current location.")
                }
                result = .poi(place)
            case let .reel(reelDraft):
                guard let reel = viewModel.publishReel(
                    reelDraft,
                    at: location,
                    audience: audience
                ) else {
                    throw BackendClientError.message("The reel couldn't be saved. Your draft is still here; try again.")
                }
                result = .reel(reel)
            }
        }

        // Public posts are available immediately. Still honor a server-side
        // takedown when reconciling a retry of an older publish request.
        let status = environment.backend?.ownedMemories[requestID]?.moderationStatus
        let visiblePublicly = audience == .livePublic && (status == nil || status == "approved")
            && environment.backend?.pendingPublications[requestID] == nil
        switch result {
        case let .poi(place):
            if visiblePublicly {
                selectedRealId = nil
                selectedStoryId = place.id
            }
        case let .reel(reel):
            if visiblePublicly {
                selectedRealId = reel.id
                selectedStoryId = reel.id
            }
        }

        // A private or queued post has no public marker yet. Acknowledge the
        // durable local save without claiming a network upload has completed.
        if environment.backend?.pendingPublications[requestID] != nil {
            publishAcknowledgement = "Saved · syncing in background"
        } else if audience == .privateMyMap {
            publishAcknowledgement = "Saved privately"
        } else {
            publishAcknowledgement = visiblePublicly ? "Posted" : "Saved to your profile"
        }
        publishAcknowledgementID = UUID()
        pendingRegionCause = .other
        reelAlignTrigger += 1
        if case let .poi(place) = result {
            // The visit is already durable. Show the optional glass prompt
            // only after the publishing sheet has actually dismissed.
            publishAcknowledgement = nil
            queuedPlaceFeedback = SavedPlaceFeedback(memoryID: requestID,
                placeName: place.poi.name, audience: audience)
        }
        publishDestination = nil
        if environment.backend != nil, visiblePublicly {
            viewModel.searchMap(in: currentRegion ?? viewModel.region)
        }
    }

    func requestPublish(_ destination: MapTalkPublishDestination) {
        guard publishDestination == nil, queuedPlaceFeedback == nil, savedPlaceFeedback == nil else { return }
        dismissMapPostProbe()
        if !cardPresentation.isMounted { finishFriendStory(restoreMap: false) }
        flightController.cancelActiveTransition()

        if destination == .place { viewModel.refreshNearbyPlaces() }

        if viewModel.publishLocation(for: destination) == nil {
            // Both publishers open immediately. Location and nearby POIs can
            // arrive while the person is already composing.
            environment.location.requestWhenInUse()
        }

        centerMapOnLivePublishLocation(for: destination)

        if cardPresentation.isMounted {
            // Native sheets cannot hand off cleanly to one another. Finish
            // reading the current capsule first, then open the chosen creator.
            queuedPublishDestination = destination
            cardPresentation.dismiss()
        } else {
            withAnimation(.easeOut(duration: 0.18)) {
                publishDestination = destination
            }
        }
    }

    func requestActivity() {
        guard isActivityPresented == false,
              isActivityOverExperiencePresented == false,
              publishDestination == nil else {
            return
        }
        dismissMapPostProbe()

        if experiencePresentation.isPresented {
            // Present from the existing capsule so its selection and detent
            // remain intact underneath this independent notification flow.
            isActivityOverExperiencePresented = true
        } else {
            isActivityPresented = true
        }
    }

    /// Only a live POI check-in needs to recenter on the current GPS. A Post's
    /// subject can be a historical place and is chosen inside its own picker.
    func centerMapOnLivePublishLocation(for destination: MapTalkPublishDestination) {
        guard destination == .place else { return }
        guard let coordinate = viewModel.publishLocation(for: destination)?.coordinate else { return }
        let region = MKCoordinateRegion(
            center: coordinate,
            span: currentRegion?.span ?? viewModel.region.span
        )

        flightController.cancelActiveTransition()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cameraPosition = .region(region)
        }
        currentRegion = region
    }

    func presentQueuedPublisherIfNeeded() {
        guard let destination = queuedPublishDestination else { return }
        queuedPublishDestination = nil
        if destination == .place { viewModel.refreshNearbyPlaces() }

        if viewModel.publishLocation(for: destination) == nil {
            environment.location.requestWhenInUse()
        }
        withAnimation(.easeOut(duration: 0.18)) {
            publishDestination = destination
        }
    }

    func journeyBoundingTarget(
        for journey: JourneyPost,
        size: CGSize,
        safeAreaBottom: CGFloat
    ) -> (region: MKCoordinateRegion, distance: CLLocationDistance)? {
        guard let target = MapJourneyCamera.target(
            for: journey,
            size: size,
            safeAreaBottom: safeAreaBottom,
            compactFraction: ControlsLayout.previewFraction
        ) else {
            return nil
        }
        return (target.region, target.distance)
    }

    func region(for item: RealStoriesRow.StoryItem) -> MKCoordinateRegion? {
        switch item.source {
        case let .real(real):
            return viewModel.region(for: real)
        case let .poi(group):
            return viewModel.region(for: group.ratedPOI)
        case let .journey(journey):
            return viewModel.region(for: journey)
        }
    }

    func exitJourneyFocus(size: CGSize, safeAreaBottom: CGFloat) {
        let currentJourney = focusedJourneyHeader
        if let parent = journeyStack.popLast() {
            focusedJourneyHeader = parent
            if let target = journeyBoundingTarget(
                for: parent,
                size: size,
                safeAreaBottom: safeAreaBottom
            ) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    cameraPosition = .camera(
                        MapCamera(
                            centerCoordinate: target.region.center,
                            distance: target.distance,
                            heading: 0,
                            pitch: 0
                        )
                    )
                }
                currentRegion = target.region
            } else {
                let region = viewModel.region(for: parent)
                withAnimation(.easeInOut(duration: 0.35)) {
                    cameraPosition = .region(region)
                }
                currentRegion = region
            }
            activeExperience = .sequence(nonce: UUID())
            configureProfileCardHeight()
            experiencePresentation.presentNewContent()
            return
        }

        focusedJourneyHeader = nil
        if journeyEntry == nil, currentJourney == nil {
            activeExperience = nil
            cardPresentation.dismiss()
        }
    }
}

private struct MapTalkHandwrittenBadge: View {
    let usesLightInk: Bool

    private var inkGradient: LinearGradient {
        LinearGradient(
            colors: usesLightInk ? [.white, .white.opacity(0.97), .white] : [
                Color.black.opacity(0.98),
                Color.black.opacity(0.94),
                Color.black.opacity(0.98)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    var body: some View {
        MapFlickWordmark()
            .foregroundStyle(inkGradient)
            .shadow(color: .black.opacity(usesLightInk ? 0.7 : 0), radius: 3, y: 1)
            .accessibilityLabel(AppBrand.name)
    }
}

private struct MapTalkActivityButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let unreadCount: Int
    let usesDarkMaterial: Bool
    let action: () -> Void

    private var badgeText: String {
        unreadCount > 99 ? "99+" : unreadCount.formatted()
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: unreadCount > 0 ? "bell.fill" : "bell")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(usesDarkMaterial ? Color.white.opacity(0.94) : Color.black.opacity(0.84))
                    .frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay {
                        Circle()
                            .stroke(Color.white.opacity(usesDarkMaterial ? 0.18 : 0.48), lineWidth: 1)
                    }
                    .environment(\.colorScheme, usesDarkMaterial ? .dark : colorScheme)

                if unreadCount > 0 {
                    Text(badgeText)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, unreadCount > 9 ? 4 : 0)
                        .frame(minWidth: 17, minHeight: 17)
                        .background(Color.red, in: Capsule())
                        .overlay {
                            Capsule()
                                .stroke(Color.white, lineWidth: 1.5)
                        }
                        .offset(x: 5, y: -4)
                }
            }
            .shadow(color: Color.black.opacity(0.10), radius: 7, y: 3)
        }
        .buttonStyle(.plain)
        .frame(width: 48, height: 48)
        .contentShape(Rectangle())
        .accessibilityLabel("Activity")
        .accessibilityValue(unreadCount == 0 ? "No new messages" : "\(unreadCount) new messages")
        .accessibilityIdentifier("maptalk.activity")
    }
}

struct ProfileMapIdentityBadge: View {
    let user: User
    var title: String? = nil
    var accessorySymbol: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            avatar

            Text(PostCaption.visibleText(title) ?? "@\(user.handle)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let accessorySymbol {
                Image(systemName: accessorySymbol)
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.35), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.08), radius: 8, y: 3)
    }

    private var avatar: some View {
        ZStack {
            if let url = user.avatarURL {
                MapImage(url: url) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .empty:
                        placeholder
                            .overlay {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
        .overlay {
            Circle()
                .stroke(Color.white.opacity(0.55), lineWidth: 1)
        }
    }

    private var placeholder: some View {
        Text(String(user.handle.prefix(2)).uppercased())
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.6))
    }
}

private struct MapTalkControls: View {
    @Binding var mapLayer: MapTalkMapLayer
    let onTapLocate: () -> Void
    let onTapPlace: () -> Void
    let showsPublishActions: Bool
    var usesPostPreviewLayout = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            if showsPublishActions {
                MapNavigationControls(selection: $mapLayer, onLocate: onTapLocate)
                    .frame(width: ControlsLayout.controlButtonSize)
            } else {
                LocateButton(action: onTapLocate)
                    .frame(width: ControlsLayout.controlButtonSize, height: ControlsLayout.controlButtonSize)
                    .accessibilityIdentifier("maptalk.locate")
            }
            if showsPublishActions {
                PlacePublishButton(action: onTapPlace, usesMomentMark: usesPostPreviewLayout)
                    .frame(width: ControlsLayout.controlButtonSize, height: ControlsLayout.controlButtonSize)
            }
        }
    }
}

/// Profile keeps a mixed history pager. Its native sheet follows the selected
/// card's backdrop; each page owns its own colors so neighbors never inherit it.
private struct MapTalkScopedSheetChrome: ViewModifier {
    let isProfile: Bool
    let profileMotion: ProfileCardSheetMotion
    let homeMotion: ProfileCardSheetMotion
    let presentation: MapExperiencePresentation
    let navigation: FriendStoryNavigation
    let feedPresentation: MapTalkFeedPresentation

    @ViewBuilder
    func body(content: Content) -> some View {
        if isProfile {
            content
                .environment(\.profileCardSheetMotion, profileMotion)
                .modifier(ProfileCardSheetChrome(presentation: presentation, motion: profileMotion))
        } else {
            content.modifier(FriendStorySheetChrome(presentation: presentation,
                navigation: navigation, motion: homeMotion, feedPresentation: feedPresentation))
        }
    }
}

private struct MapTalkExperienceSheetHost: ViewModifier {
    let isProfile: Bool
    let requiresExplicitExit: Bool
    @ObservedObject var presentation: MapTalkCardPresentation
    let compactFraction: CGFloat
    let expandedTopInset: CGFloat
    let selectedSource: MapTalkCardTransitionID?
    let usesPostBackdrop: Bool
    let sheetContent: AnyView
    let onDismiss: () -> Void
    @AppStorage(PostCardPalette.storageKey) private var palette: PostCardPalette = .white

    @ViewBuilder
    func body(content: Content) -> some View {
        if isProfile {
            content.sheet(isPresented: Binding(get: { presentation.isPresented },
                set: presentation.nativePresentationChanged), onDismiss: onDismiss) {
                    sheetContent.interactiveDismissDisabled(requiresExplicitExit || presentation.current.isExpanded)
                }
        } else {
            content.background(HomeCardNativePresenter(presentation: presentation,
                compactFraction: compactFraction, expandedTopInset: expandedTopInset,
                selectedSource: selectedSource,
                requiresExplicitExit: requiresExplicitExit,
                backgroundColor: usesPostBackdrop ? UIColor(palette.background) : .clear,
                content: sheetContent, onDismiss: onDismiss)
                .allowsHitTesting(false))
        }
    }
}

private struct ProfileMapCardBackground: ViewModifier {
    let isEnabled: Bool
    let isPost: Bool
    @AppStorage(PostCardPalette.storageKey) private var palette: PostCardPalette = .white

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.presentationBackground(isPost
                ? AnyShapeStyle(palette.background) : AnyShapeStyle(.thinMaterial))
        } else {
            content
        }
    }
}

private struct ProfilePlacePreview {
    let returnPostID: UUID?
    let returnWasExpanded: Bool
    let returnCamera: FriendStoryNavigation.MapSnapshot
}

private enum ActiveExperience: Identifiable {
    case sequence(nonce: UUID)
    case journey(journey: JourneyPost, nonce: UUID)
    case real(real: RealPost, nonce: UUID)
    case poi(rated: RatedPOI, nonce: UUID)
    case personalPin(pin: PersonalPOIPin, publicPlace: RatedPOI?, ownerID: UUID, nonce: UUID)
    case friendPlace(rated: RatedPOI, sourceID: String, nonce: UUID)

    var id: UUID {
        switch self {
        case let .sequence(nonce):
            return nonce
        case let .journey(_, nonce):
            return nonce
        case let .real(_, nonce):
            return nonce
        case let .poi(_, nonce):
            return nonce
        case let .personalPin(_, _, _, nonce):
            return nonce
        case let .friendPlace(_, _, nonce):
            return nonce
        }
    }

    var sequenceNonce: UUID? {
        switch self {
        case let .sequence(nonce):
            return nonce
        default:
            return nil
        }
    }
}

private enum JourneyEntry {
    case feedItem(UUID)
    case reel(RealPost)
    case poi(RatedPOI)
}

private enum MapTalkTopChromeLayout {
    static let topPadding: CGFloat = 10
    static let titleHeight: CGFloat = 52
    static let storySpacing: CGFloat = 6
    static let bottomPadding: CGFloat = 10

    static func height(safeAreaTop: CGFloat, showsStories: Bool) -> CGFloat {
        safeAreaTop
            + topPadding
            + titleHeight
            + (showsStories ? storySpacing + RealStoriesRow.layoutHeight : 0)
            + bottomPadding
    }
}

/// Equatable layout input, separate from model identity. A marker that moves or
/// gains friend activity must refresh ranking and collision even when its ID is
/// unchanged.
private struct MapMarkerLayoutRevision: Equatable {
    let id: String
    let latitude: CLLocationDegrees
    let longitude: CLLocationDegrees
    let weight: Int
}

private enum ControlsLayout {
    static let baseInset: CGFloat = 0.2
    static let baseSafeAreaMultiplier: CGFloat = 0.2
    static let previewGap: CGFloat = 1
    static let previewFraction: CGFloat = 0.35
    // Leave a separate fixed footer without squeezing the photo grid.
    static let postPreviewFraction: CGFloat = ProfileCardPagingLayout.postFraction
    static let controlButtonSize: CGFloat = 54

    static func basePadding(for geometry: GeometryProxy) -> CGFloat {
        geometry.safeAreaInsets.bottom * baseSafeAreaMultiplier + baseInset
    }

    static func previewPadding(for geometry: GeometryProxy, fraction: CGFloat = previewFraction) -> CGFloat {
        basePadding(for: geometry) + geometry.size.height * fraction + previewGap
    }
}

private extension Double {
    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
}
