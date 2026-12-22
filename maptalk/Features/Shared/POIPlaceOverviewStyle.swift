import Combine
import SwiftUI

private enum ExpandedPlaceDetent: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        max(1, context.maxDetentValue - FriendStoryLayout.floatingHeight)
    }
}

/// Share the story's height so its floating person bar follows the visible sheet.
struct POIMediaStack<Media: View, Detail: View>: View {
    private struct Selection: Identifiable {
        let id: UUID
        let entryDetent: PresentationDetent
    }

    let pageID: String?
    let compactDetent: PresentationDetent
    @Binding var detent: PresentationDetent
    @ViewBuilder let media: (Binding<UUID?>) -> Media
    @ViewBuilder let detail: (UUID) -> Detail
    @State private var selection: Selection?
    @Environment(\.postCardPalette) private var palette

    var body: some View {
        let expanded = PresentationDetent.custom(ExpandedPlaceDetent.self)
        let height = Binding<PresentationDetent>(
            get: { detent == .large ? expanded : compactDetent },
            set: { detent = $0 == expanded ? .large : compactDetent }
        )
        // The opening height is the lowest stop. Pulling below it returns to the story.
        media(Binding(get: { selection?.id }, set: { id in
            selection = id.map { Selection(id: $0, entryDetent: height.wrappedValue) }
        }))
            .onChangeCompat(of: pageID) { _ in selection = nil }
            .allowsHitTesting(selection == nil)
            .accessibilityHidden(selection != nil)
            .sheet(item: $selection) { item in
                detail(item.id)
                    .mapExperienceSheetChrome(compactDetent: item.entryDetent, expandedDetent: expanded,
                                              selection: height, background: palette.background)
                    .presentationCornerRadius(30)
                    .presentationDragIndicator(.visible)
                    .accessibilityAction(.escape) {
                        height.wrappedValue = item.entryDetent
                        selection = nil
                    }
            }
    }
}

struct POIPlaceOverview: View {
    let place: RatedPOI
    let userProvider: (UUID) -> User?
    var isExpanded = false
    var expand: (() -> Void)?
    var onUserSelected: (User) -> Void = { _ in }
#if DEBUG
    var preview: POIOverviewSample?
#endif
    @Environment(\.postCardPalette) private var palette

    @Environment(\.appEnv) private var environment
    @State private var overview: BackendPlaceOverview?
    @State private var refresh = 0
    @State private var archivePlace: RatedPOI?
    @State private var friends: [User] = []
    @Environment(\.friendStoryChildPresentationChanged) private var childPresentationChanged
    @Environment(\.friendStoryPlaybackEnabled) private var parentPlaybackEnabled
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback: Playback?
    @State private var showsHistory = false
    @State private var historyMedia: UUID?
    @State private var preparation: Preparation?
    @State private var isVisible = false
    @State private var deferredProfile: User?
    @State private var showsMediaUnavailable = false
    @State private var childPresentationID = UUID()
    @Namespace private var transition

    private struct Playback: Identifiable {
        let id = UUID()
        let contributors: [ExperienceDetailView.POIStoryContributor]
        let initialItemIndex: Int
        let source: ExperienceDetailView.POIRecentSharersRow.TransitionID
        let accentColor: Color
    }

    private struct Preparation: Identifiable {
        let id = UUID()
        let place: RatedPOI
        let personID: UUID
        let startMediaID: UUID?
        let visitIDs: [UUID]
        let revision: Int
    }

    private var me: User { environment.currentUser }

    private var card: some View {
        var mine = archivePlace ?? place
        var visitors = friends
        var summary = overview
        var bookmark = AnyView(POIStorySaveButton(place: place, ink: palette.primary))
        var shared = environment.backend?.cachedSnapshot(for: overview?.active.map(\.id) ?? [], publicOnly: true)
            .pois.first { $0.id == place.id }?.checkIns ?? []
#if DEBUG
        if let preview, environment.backend == nil {
            mine = place
            visitors = preview.friends
            summary = preview.overview
            shared = place.checkIns.filter { $0.userId != me.id && $0.ownerOnly != true }
            bookmark = preview.bookmark
        }
#endif
        var scoped = mine
        scoped.checkIns = mine.checkIns.filter { $0.userId == me.id }
        let person = scoped.checkInPeople().first
        let visits = scoped.checkIns + shared.filter { StoryReadKeys.isFresh($0.activityDate) }
        let records = environment.backend?.cachedRecords(for: visits.map(\.id)) ?? []
        var mediaIDs: [UUID: [UUID]] = [:]
        for record in records where !record.media.isEmpty { mediaIDs[record.id] = record.media.map(\.id) }
        let playable = visits.filter { !$0.media.isEmpty || mediaIDs[$0.id] != nil }
        let active = Set(playable.map(\.userId))
        let unread = environment.storyReadStore.unreadVisitors(at: place.id, visits: playable, mediaIDs: mediaIDs)
        let nextExpiry = playable.map { StoryReadKeys.expiresAt(forActivityAt: $0.activityDate) }
            .filter { $0 > .now }.min()
        return ScrollView {
            VStack(spacing: isExpanded ? 30 : 14) {
                POIStoryPlaceHeading(place: place, trailingAction: AnyView(HStack(spacing: 0) {
                    if let destination = MapDirectionsDestination(name: place.poi.name, coordinate: place.poi.coordinate) {
                        PlaceDirectionsButton(destination: destination, ink: palette.primary)
                    }
                    bookmark
                }), palette: palette)
                PlaceVisitors(me: me, friends: visitors.filter { active.contains($0.id) } + visitors.filter { !active.contains($0.id) },
                    metrics: PlaceMetrics(mine: person, overview: summary), myVisitCount: person?.visitDayCount ?? 0,
                    unread: unread, active: active, expanded: isExpanded, expand: expand, showHistory: {
                        guard preparation == nil, playback == nil else { return }
                        showsHistory = true
                    }, select: { user in
                        guard playback == nil, preparation == nil, isVisible, parentPlaybackEnabled else { return }
                        guard active.contains(user.id) else { onUserSelected(user); return }
                        var queue = place
                        queue.checkIns = playable.filter { ($0.userId == me.id) == (user.id == me.id) }
                        openContributor(user.id, in: queue)
                    }, store: overview?.canDiscuss == true ? environment.backend : nil, placeID: place.id, transition: transition)
            }
            .padding(.horizontal, 23).padding(.top, isExpanded ? 26 : 18).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .contentShape(Rectangle())
        .collapsedPreviewTap(isExpanded ? nil : expand)
        .background(palette.background.ignoresSafeArea())
        .sheet(isPresented: $showsHistory) {
            let mine = Array((person?.checkIns ?? []).reversed())
            let current = historyMedia.flatMap { id in
                mine.first { mediaIDs[$0.id]?.contains(id) == true || $0.media.contains { $0.id == id } }?.id
            }
            POIVisitHistory(place: place.poi, visits: mine, mediaIDs: mediaIDs,
                            current: current, zoom: transition) { mediaID in
                guard preparation == nil, playback == nil else { return }
                historyMedia = mediaID
                var queue = scoped
                queue.checkIns = playable.filter { $0.userId == me.id }
                openContributor(me.id, in: queue, startMediaID: mediaID)
            }
            .preferredColorScheme(palette.colorScheme)
            .fullScreenCover(item: $playback, onDismiss: finishPlayback) { session in
                player(session)
                    .navigationTransition(.zoom(sourceID: current ?? place.id, in: transition))
            }
            .alert("Media isn't ready yet", isPresented: $showsMediaUnavailable) {
                Button("OK", role: .cancel) {}
            }
        }
        .task(id: nextExpiry) {
            guard let nextExpiry else { return }
            do { try await Task.sleep(for: .seconds(max(0, nextExpiry.timeIntervalSinceNow))) }
            catch { return }
            if playback?.contributors.first?.userId != me.id { playback = nil }
            refresh &+= 1
        }
    }

    private func player(_ session: Playback) -> some View {
        ExperienceDetailView.POIStoryViewer(
            contributors: session.contributors,
            initialIndex: 0,
            initialItemIndex: session.initialItemIndex,
            accentColor: session.accentColor,
            onUserSelected: { user in
                if !showsHistory { deferredProfile = user }
                playback = nil
            },
            onPageViewed: { item in
                if showsHistory { historyMedia = item.id }
                environment.storyReadStore.markViewed(item.readKey)
            },
            usesQuietChrome: true,
            onClose: { playback = nil }
        )
        // Keep appearance local so the underlying map cannot flash.
        .environment(\.colorScheme, .dark)
        .environment(\.privateCheckInViewerID, session.contributors.first?.userId == me.id ? me.id : nil)
        .environment(\.friendStoryExpectedMedia, [])
        .environment(\.friendStoryOnMediaReady, nil)
        .environment(\.friendStoryPlaybackEnabled, true)
        .environment(\.friendStoryChildPresentationChanged, nil)
        .environment(\.postPlaceChromeIDs, [])
        .environment(\.allowsPersonalPOIPinning, false)
    }

    var body: some View {
        card
            .task(id: refresh) {
                guard let backend = environment.backend else { return }
                do {
                    let result = try await backend.placeOverview(place.id)
                    overview = result
                    friends = backend.placeVisitors(result)
                    for visitor in result.friends where visitor.user.avatar != nil {
                        try Task.checkCancellation()
                        try? await backend.prepareProfileAvatar(visitor.user)
                    }
                    try Task.checkCancellation()
                    friends = backend.placeVisitors(result)
                } catch {
                    if !Task.isCancelled { overview = nil; friends = [] }
                }
            }
            .fullScreenCover(item: showsHistory ? .constant(nil) : $playback, onDismiss: finishPlayback) { session in
                player(session)
                    .navigationTransition(.zoom(sourceID: session.source, in: transition))
            }
            .onChangeCompat(of: playback != nil || showsHistory) { presented in
                childPresentationChanged?(childPresentationID, presented)
            }
            .onAppear { isVisible = true }
            .task(id: preparation?.id) {
                guard let preparation else { return }
                await preparePlayback(preparation)
            }
            .onChangeCompat(of: showsHistory) { showing in
                if !showing {
                    preparation = nil
                    historyMedia = nil
                }
            }
            .onChangeCompat(of: parentPlaybackEnabled) { enabled in
                if !enabled && !showsHistory { preparation = nil }
            }
            .onChangeCompat(of: scenePhase) { phase in
                if phase != .active {
                    preparation = nil
                    if phase == .background {
                        overview = nil
                        friends = []
                        if playback?.contributors.first?.userId != me.id { playback = nil }
                    }
                } else { refresh &+= 1 }
            }
            .onReceive(environment.myMapArchive.$privatePOIs) { places in
                archivePlace = places.first { $0.id == place.id }
            }
            .onReceive(environment.backend?.placeHistoryChanges.eraseToAnyPublisher()
                ?? Empty<Set<UUID>, Never>().eraseToAnyPublisher()) { _ in
                overview = nil; friends = []; refresh &+= 1
                // The pending bytes and frozen viewer belong to one access
                // revision; never present a result from a revoked scope.
                preparation = nil
                playback = nil
            }
            .alert("Media isn't ready yet", isPresented: showsHistory ? .constant(false) : $showsMediaUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Couldn't finish loading this person's media. Tap their avatar to retry.")
            }
            .onDisappear {
                isVisible = false
                preparation = nil
                if playback == nil { childPresentationChanged?(childPresentationID, false) }
            }
    }

    private func openContributor(_ personID: UUID, in place: RatedPOI, startMediaID: UUID? = nil) {
        let ids = place.checkIns.map(\.id)
        guard !ids.isEmpty else { return }
        guard let backend = environment.backend,
              ids.contains(where: { !backend.hasPreparedMedia(for: $0) }) else {
            presentPlayback(for: personID, in: place, startMediaID: startMediaID)
            return
        }
        // Only tapping an avatar or history thumbnail starts preparation. Freeze the
        // permitted loaded scope now; pagination cannot widen this request.
        preparation = .init(place: place, personID: personID, startMediaID: startMediaID, visitIDs: ids,
                            revision: backend.publicContentRevision)
    }

    private func preparePlayback(_ request: Preparation) async {
        guard let backend = environment.backend else { return }
        do {
            _ = try await backend.ensureMedia(for: request.visitIDs)
            guard !Task.isCancelled, preparation?.id == request.id else { return }
            // Presenting History pauses the parent story, not the visible timeline.
            guard isVisible, parentPlaybackEnabled || showsHistory, scenePhase == .active,
                  request.revision == backend.publicContentRevision else {
                preparation = nil
                return
            }
            preparation = nil
            presentPlayback(for: request.personID, in: request.place, startMediaID: request.startMediaID)
        } catch {
            guard !Task.isCancelled, preparation?.id == request.id else { return }
            preparation = nil
            showsMediaUnavailable = true
        }
    }

    private func presentPlayback(for personID: UUID, in scopedPlace: RatedPOI, startMediaID: UUID?) {
        if personID != me.id && scopedPlace.checkIns.contains(where: { !StoryReadKeys.isFresh($0.activityDate) }) { return }
        let snapshot = environment.backend?.cachedSnapshot(for: scopedPlace.checkIns.map(\.id))
        var playbackPlace = ExperienceDetailView.mergingMedia(into: scopedPlace,
            from: snapshot?.pois.first(where: { $0.id == scopedPlace.id }))
        playbackPlace.checkIns.removeAll { $0.media.isEmpty }
        let ready = POIPlaceHistoryPresentation.contributors(for: playbackPlace,
            privateViewerID: me.id, userProvider: { $0 == me.id ? me : environment.backend?.user(for: $0) ?? userProvider($0) })
        guard let index = ready.firstIndex(where: { $0.userId == personID }),
              let start = POIPlaceHistoryPresentation.startIndex(in: ready[index], mediaID: startMediaID) else {
            showsMediaUnavailable = true
            return
        }
        playback = Playback(contributors: Array(ready[index...] + ready[..<index]),
            initialItemIndex: start,
            source: .init(placeID: scopedPlace.id, userID: personID),
            accentColor: scopedPlace.poi.category.accentColor)
    }

    private func finishPlayback() {
        guard !showsHistory else { return }
        childPresentationChanged?(childPresentationID, false)
        if let user = deferredProfile {
            deferredProfile = nil
            onUserSelected(user)
        }
    }
}

enum POIPlaceHistoryPresentation {
    /// Only the avatar has no explicit target. A missing thumbnail must never play another visit.
    static func startIndex(in contributor: ExperienceDetailView.POIStoryContributor, mediaID: UUID?) -> Int? {
        guard let mediaID else { return contributor.items.indices.first }
        return contributor.items.firstIndex { $0.id == mediaID }
    }

    /// Only use the supplied visibility-scoped projection. No global/private
    /// lookup, age filter, or borrowed media is allowed here.
    static func contributors(for place: RatedPOI,
                             privateViewerID: UUID? = nil,
                             userProvider: (UUID) -> User?) -> [ExperienceDetailView.POIStoryContributor] {
        place.checkInPeople().map { person in
            .init(id: person.userID, userId: person.userID, user: userProvider(person.userID),
                  items: person.checkIns.sorted {
                      if $0.activityDate != $1.activityDate { return $0.activityDate > $1.activityDate }
                      return $0.id.uuidString < $1.id.uuidString
                  }.flatMap { visit in
                      if visit.media.isEmpty {
                          return [ExperienceDetailView.POIStoryContributor.Item(
                              id: visit.id, media: .init(id: visit.id, content: .emoji("📍")),
                              timestamp: visit.activityDate,
                              readKey: StoryReadKeys.poiVisit(poiId: place.id,
                                  checkInId: visit.id, timestamp: visit.activityDate),
                              showsPrivateLock: visit.isPrivate(to: privateViewerID))]
                      }
                      return visit.media.map { media in
                          let content: ExperienceDetailView.MediaDisplayItem.Content
                          switch media.kind {
                          case let .photo(url): content = .photo(url)
                          case let .video(url, poster): content = .video(url: url, poster: poster, metadata: nil)
                          }
                          return ExperienceDetailView.POIStoryContributor.Item(
                              id: media.id, media: .init(id: media.id, content: content),
                              timestamp: visit.activityDate,
                              readKey: StoryReadKeys.poiStoryPage(poiId: place.id,
                                  checkInId: visit.id, mediaId: media.id, timestamp: visit.activityDate),
                              showsPrivateLock: visit.isPrivate(to: privateViewerID))
                      }
                  }, mostRecent: person.latest.activityDate)
        }
    }
}
