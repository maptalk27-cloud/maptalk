import MapKit
import SwiftUI

/// A live-linked Bubble is presented as the same map Journey as an older
/// publication, but never registered as a folder, frozen snapshot, or feed item.
@MainActor
enum PublishedInlineReplayProjection {
    static func scope(id: UUID, parent: BackendMemory, rows: [BackendMemory],
                      project: (BackendMemory) -> (poi: RatedPOI?, post: RealPost?),
                      user: @escaping (UUID) -> User?) -> MapJourneyScope? {
        scope(id: id, owner: parent.ownerId, title: PostCaption.displayTitle(parent.title, createdAt: parent.createdAt),
            coordinate: .init(latitude: parent.location.latitude, longitude: parent.location.longitude),
            date: parent.activityDate, rows: rows, project: { row in
                let value = project(row)
                return (row.id, value.poi, value.post)
            }, user: user)
    }

    /// Different grants supply different rows; the map, visit identity and
    /// authored order must not depend on how the parent Post was opened.
    static func scope<Row>(id: UUID, owner: UUID, title: String, coordinate: CLLocationCoordinate2D,
                      date: Date, rows: [Row], project: (Row) -> (id: UUID, poi: RatedPOI?, post: RealPost?),
                      isFrozenSnapshot: Bool = false,
                      user: @escaping (UUID) -> User?) -> MapJourneyScope? {
        var posts: [RealPost] = [], places: [RatedPOI] = []
        var items: [RealStoriesRow.StoryItem] = []
        for row in rows {
            let member = project(row)
            if let post = member.post {
                posts.append(post)
                items.append(.init(real: post))
            } else if let place = member.poi,
                      var group = MapStoryFeed.poiGroup(for: place, onlyRecentStories: false, userProvider: user) {
                // Preserve the real landmark identity for its map coordinates
                // and POI actions, while paging by the exact referenced visit.
                group.visitID = member.id
                places.append(place)
                items.append(.init(poiGroup: group))
            }
        }
        guard !items.isEmpty else { return nil }
        let journey = JourneyPost(id: id, userId: owner, title: title, content: "",
            coordinate: coordinate, createdAt: date, reels: posts, pois: places, likes: [], comments: [],
            isPublishedSnapshot: isFrozenSnapshot)
        return MapJourneyScope(journey: journey, userProvider: user, storyItems: items)
    }
}

struct PublishedInlineBubbleReplay: View {
    let backend: BackendStore
    let parent: BackendMemory
    let bubble: MapPostInlineBubble

    @Environment(\.scenePhase) private var phase
    @State private var routeID = UUID()
    @State private var generation = 0
    @State private var loading = true
    @State private var rows: [BackendMemory] = []
    @State private var scope: MapJourneyScope?
    @State private var failedMediaID: UUID?
    @State private var deniedMembers: Set<UUID> = []

    var body: some View {
        Group {
            if phase == .active, backend.isActive, let scope {
                PostBubbleReplayMap(scope: scope, userProvider: backend.user(for:),
                                    loadPage: hydrate, failedPage: failedMediaID)
            } else {
                PostBubbleReplayStatus(loading: loading && backend.isActive, retry: invalidate)
            }
        }
        .task(id: generation) {
            let started = generation
            guard phase == .active, backend.isActive else { return }
            do {
                let allowed = try await backend.readInlineBubbleMembers(parentID: parent.id,
                    offset: bubble.offset, requestedIDs: bubble.memberIds)
                guard isCurrent(started) else { return }
                setRows(allowed.filter { !deniedMembers.contains($0.id) })
            } catch {
                if isCurrent(started) { setRows([]) }
            }
        }
        .onChange(of: phase) { _, _ in invalidate() }
        .onReceive(backend.inlineBubbleAccessChanges) { _ in invalidate() }
        .onReceive(backend.publicContentChanges) { changed in
            if changed.contains(parent.id) || !changed.isDisjoint(with: bubble.memberIds) { invalidate() }
        }
        .onReceive(backend.updatedPublicCheckIns) { changed in
            if !changed.isDisjoint(with: bubble.memberIds) { invalidate() }
        }
    }

    private func isCurrent(_ started: Int) -> Bool {
        !Task.isCancelled && backend.isActive && phase == .active && started == generation
    }

    private func invalidate() {
        deniedMembers.removeAll()
        reload()
    }

    private func reload() {
        rows = []
        scope = nil
        failedMediaID = nil
        loading = true
        generation &+= 1
    }

    private func setRows(_ authorized: [BackendMemory]) {
        rows = authorized
        scope = PublishedInlineReplayProjection.scope(id: routeID, parent: parent, rows: authorized,
            project: backend.projectInlineBubbleMember, user: backend.user(for:))
        loading = false
    }

    private func hydrate(_ id: UUID) async {
        let started = generation
        failedMediaID = nil
        do {
            let updated = try await backend.hydrateInlineBubbleMember(parentID: parent.id,
                offset: bubble.offset, memberID: id, matching: bubble.memberIds)
            guard isCurrent(started), let i = rows.firstIndex(where: { $0.id == id }) else { return }
            if let updated {
                var next = rows
                next[i] = updated
                setRows(next)
            } else {
                // If this page lost its grant, check all remaining links before
                // displaying the next one (the group itself may have been removed).
                deniedMembers.insert(id)
                reload()
            }
        } catch is CancellationError { return }
        catch {
            guard isCurrent(started) else { return }
            switch error {
            case BackendClientError.unauthorized:
                setRows([])
            case let BackendClientError.http(status, _, _) where [401, 403, 404, 410].contains(status):
                // A member denial is already returned as nil by the scoped API;
                // a denial thrown from the parent read invalidates the whole link.
                setRows([])
            default:
                // A timeout on one video's bytes doesn't erase the other pages.
                failedMediaID = id
            }
        }
    }
}
