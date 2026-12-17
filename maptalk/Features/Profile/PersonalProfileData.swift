import Combine
import CoreLocation
import Foundation
import Observation

enum ProfileATrialKind: String, CaseIterable, Hashable {
    case post, visit, saved
}

/// A read-only projection. A bookmark never creates a visit; two visits to the
/// same place stay distinct in the list and share a placeID for the map.
struct ProfileATrialEntry: Identifiable {
    let id: String
    let kind: ProfileATrialKind
    let title: String
    let subtitle: String
    var date: Date
    var coordinate: CLLocationCoordinate2D?
    let placeID: String?
    let thumbnailURL: URL?
    let isPrivate: Bool
    var post: RealPost? = nil
    var checkIn: RatedPOI.CheckIn? = nil
    var poi: RatedPOI? = nil
    var savedCategory: POICategory? = nil
    var isGuestProjection = false
    /// Only the owner's committed notebook projection sets this. nil means
    /// no local membership override; [] means the author removed them all.
    var ownerOriginalBubbleIDs: [UUID]?
    /// A road is an owner check-in row, not a synthetic directory landmark.
    var recordedRoad: RecordedRoad? = nil
    var isPendingRoad = false

    // Owner rows use confirmed publication, never the requested audience on an outbox item.
    var isPublishedPost: Bool { kind == .post && !isPrivate }

    /// A bookmark opens a place, never the single owner's check-in that may
    /// happen to share its pin. The live history host authorizes every visit.
    @MainActor func savedPlaceForHistory(in environment: AppEnvironment) -> RatedPOI? {
        guard kind == .saved, !isGuestProjection, let placeID = placeID.flatMap(UUID.init(uuidString:)),
              let coordinate, CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        let id = environment.backend?.canonicalPlaceID(for: placeID) ?? placeID
        let landmark = RatedPOI.bookmarkedLandmark(.init(id: id, name: title, coordinate: coordinate,
                                                         category: savedCategory ?? .other))
        guard environment.backend == nil else { return landmark }

        // Exact IDs and explicitly public demo projections only. The personal
        // snapshot may contain private visits to this same place.
        let archive = environment.myMapArchive
        guard var shared = archive.publicPOIOverlays.first(where: { $0.id == id })
            ?? PreviewData.chengsiPublishedProfile.pois.first(where: { $0.id == id })
            ?? PreviewData.sampleRatedPOIs.first(where: { $0.id == id }) else { return landmark }
        let removed = archive.demoRemovedVisitIDs.value
        if shared.checkIns.contains(where: { removed.contains($0.id) }) {
            shared.checkIns.removeAll { removed.contains($0.id) }
            guard !shared.checkIns.isEmpty else { return landmark }
            shared.media = shared.checkIns.flatMap(\.media)
            shared.refreshEndorsementSummary()
        }
        shared.isFavoritedByCurrentUser = true
        return shared
    }
}

@MainActor
final class ProfileATrialSource: ObservableObject {
    @Published private(set) var entries: [ProfileATrialEntry] = []
    private(set) var ownerPostGrid: [ProfileATrialEntry] = []
    @Published private(set) var guestEntries: [ProfileATrialEntry] = []
    @Published private(set) var featuredGuestCities: [String] = []
    @Published private(set) var user: User
    @Published private(set) var savedIssue: String?
    @Published private(set) var hasMoreSaved = false
    @Published private(set) var visitCountRevision = 0
    private var ownerVisitCounts: [UUID: Int] = [:]
    private var requestedCountPlaceIDs = Set<UUID>()
    private let environment: AppEnvironment
    private var subscriptions = Set<AnyCancellable>()
    private var archiveEntries: [ProfileATrialEntry] = []
    private var archiveVisits: [ProfileATrialEntry] = []
    private var ownerRoadRows: [ProfileATrialEntry] = []
    private var notebookRecords: [MapEditablePostRecord] = []
    private var notebookPlacements: [UUID: MapEditablePostPreviewStore.OwnerProfileSnapshot.Placement] = [:]
    private var removedNotebookIDs: Set<UUID> = []
    private var savedEntries: [ProfileATrialEntry] = []
    private var sharedVisitIDs = Set<UUID>()
    private var sharedPostIDs = Set<UUID>()
    private(set) var publishedPostCount = 0
    private var savedRead: Task<Bool,Never>?
    private var lastBookmarkRefresh: Date?
    var hasExactSavedCount: Bool {
        environment.backend == nil || (lastBookmarkRefresh != nil && !hasMoreSaved && savedIssue == nil)
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        user = environment.currentUser
        let archive = environment.myMapArchive
        if let backend = environment.backend {
            backend.roadRecords.sink { [weak self, weak backend] records in
                guard let self, let backend else { return }
                let owner = archive.currentUserID
                guard backend.isActive, backend.user.id == owner else { replaceRoadRows([]); return }
                replaceRoadRows(records.compactMap { record in
                    guard record.ownerId == owner, record.owner.id == owner,
                          let road = RecordedRoadStore.mapRecord(record) else { return nil }
                    return Self.roadRow(road, owner: owner, date: record.createdAt,
                        isPrivate: record.visibility != "public", pending: record.moderationStatus == "local_pending",
                        poster: backend.cachedRoadPoster(for: record))
                })
            }.store(in: &subscriptions)
            backend.$poiVisitDayCounts.sink { [weak self] counts in
                self?.applyLiveVisitCounts(counts)
            }.store(in: &subscriptions)
            backend.$poiVisitCountRevision.removeDuplicates().sink { [weak self] revision in
                guard let self, visitCountRevision != revision else { return }
                visitCountRevision = revision
            }.store(in: &subscriptions)
            backend.$user.sink { [weak self] in self?.user = $0 }.store(in: &subscriptions)
            // This is the same durable, moderation-filtered projection used by the public
            // profile; the recent feed is not the access rule for an older shared pin.
            backend.ownPublicSnapshots.sink { [weak self] snapshot in
                self?.updateGuest(pois: snapshot.pois, posts: snapshot.reels)
            }.store(in: &subscriptions)
            archive.privateSnapshots.sink { [weak self] snap in
                self?.updateArchive(snap)
            }.store(in: &subscriptions)
            backend.$savedPlaces.sink { [weak self] values in
                guard let self else { return }
                savedEntries = values.map { value in
                    let place = value.place
                    let category = POICategory(rawValue: place.category)
                    return ProfileATrialEntry(id: "saved:" + place.id.uuidString, kind: .saved, title: place.name,
                        subtitle: category?.displayName ?? place.category, date: value.savedAt,
                        coordinate: CLLocationCoordinate2D(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude),
                        placeID: place.id.uuidString, thumbnailURL: nil, isPrivate: true, savedCategory: category)
                }
                publish()
            }.store(in: &subscriptions)
        } else {
#if DEBUG && targetEnvironment(simulator)
            if RecordedRoadStore.isPreviewEnabled { observeMockRoads() }
#endif
            let profile = PreviewData.chengsiPublishedProfile
            let publicPlaces = PreviewData.profileRatedPOIs(for: profile.user, customPOIs: profile.pois)
            archive.$publicPOIOverlays.combineLatest(archive.$publicReelOverlays, archive.demoRemovedVisitIDs).sink { [weak self] pois, posts, removed in
                guard let self else { return }
                let archive = self.environment.myMapArchive
                let replacedPlaces = Set(pois.map(\.id)), replacedPosts = Set(posts.map(\.id)).union(archive.demoEditedPostIDs)
                let friends = archive.privateReels.filter {
                    archive.demoEditedPostIDs.contains($0.id) && $0.visibility == .friendsOnly
                }
                self.updateGuest(pois: pois + publicPlaces.filter { !replacedPlaces.contains($0.id) },
                                  posts: posts + friends + profile.reels.filter { !replacedPosts.contains($0.id) },
                                  excludingVisits: removed)
            }.store(in: &subscriptions)
            archive.privateSnapshots.sink { [weak self] snap in
                guard let self else { return }
                var seen = Set<UUID>()
                savedEntries = (snap.pois + PreviewData.sampleRatedPOIs).filter {
                    $0.isFavoritedByCurrentUser && !self.environment.myMapArchive.demoUnsavedPlaceIDs.contains($0.poi.id) && seen.insert($0.poi.id).inserted
                }.map { place in
                    // The demo's bookmarks have no saved-at timestamp. Do not invent a visit date.
                    ProfileATrialEntry(id: "saved:" + place.poi.id.uuidString, kind: .saved, title: place.poi.name,
                        subtitle: place.poi.category.displayName, date: .distantPast, coordinate: place.poi.coordinate,
                        placeID: place.poi.id.uuidString, thumbnailURL: Self.poster(place.media), isPrivate: true,
                        savedCategory: place.poi.category)
                }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                updateArchive(snap)
            }.store(in: &subscriptions)
        }
        // Selection and folder-cover changes aren't edits. The map's committed
        // projection also keeps each keystroke from rebuilding the owner grid.
        environment.mapPostNotebook.ownerProfileSnapshots(in: environment).sink { [weak self] snapshot in
            guard let self else { return }
            notebookRecords = snapshot.records
            notebookPlacements = snapshot.placements
            removedNotebookIDs = snapshot.suppressedNotebookSourceIDs
            if !removedNotebookIDs.isEmpty {
                guestEntries.removeAll { entry in entry.post.map { self.removedNotebookIDs.contains($0.id) } == true }
            }
            publishOwnerArchive(archive.privateSnapshots.value.reels)
        }.store(in: &subscriptions)
    }

    static func roadRow(_ road: RecordedRoad, owner: UUID, date: Date, isPrivate: Bool,
                        pending: Bool = false, poster: URL? = nil) -> ProfileATrialEntry? {
        guard road.ownerID == owner, road.coordinates.count >= 2 else { return nil }
        let name = road.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty || name == "Recorded stretch" ? "On the road" : name
        return .init(id: "road:" + road.id.uuidString, kind: .visit, title: title,
            subtitle: pending ? "Road video · Not synced" : "Road video", date: date,
            coordinate: road.coordinates[road.coordinates.count / 2], placeID: nil,
            thumbnailURL: poster, isPrivate: isPrivate, recordedRoad: road, isPendingRoad: pending)
    }

    private func replaceRoadRows(_ rows: [ProfileATrialEntry]) {
        let rows = Self.timeline(rows)
        // A public-feed refresh also emits all owned roads. An unrelated friend's
        // activity must not re-sort our personal archive or reload its thumbnails.
        guard !ownerRoadRows.elementsEqual(rows, by: { old, new in
            old.id == new.id && old.date == new.date && old.title == new.title
                && old.isPrivate == new.isPrivate && old.isPendingRoad == new.isPendingRoad
                && old.thumbnailURL == new.thumbnailURL
        }) else { return }
        ownerRoadRows = rows
        archiveEntries = Self.timeline(archiveEntries.filter { $0.recordedRoad == nil } + rows)
        publish()
    }

#if DEBUG && targetEnvironment(simulator)
    private func observeMockRoads() {
        let roads = withObservationTracking { environment.recordedRoads.records } onChange: { [weak self] in
            Task { @MainActor in self?.observeMockRoads() }
        }
        let owner = environment.myMapArchive.currentUserID
        replaceRoadRows(roads.compactMap { Self.roadRow($0, owner: owner, date: $0.createdAt, isPrivate: true) })
    }
#endif

    private func ownerCountPlaceID(_ entry: ProfileATrialEntry) -> UUID? {
        guard !entry.isGuestProjection,
              entry.kind == .saved || (entry.kind == .visit && entry.checkIn?.userId == environment.myMapArchive.currentUserID),
              let placeID = entry.placeID.flatMap(UUID.init(uuidString:)) else { return nil }
        return environment.backend?.canonicalPlaceID(for: placeID) ?? placeID
    }

    func visitCount(for entry: ProfileATrialEntry) -> Int? {
        guard environment.backend?.isActive != false, let placeID = ownerCountPlaceID(entry) else { return nil }
        return ownerVisitCounts[placeID]
    }

    func loadVisitCounts(for entries: [ProfileATrialEntry]) async {
        guard let backend = environment.backend, backend.isActive, !Task.isCancelled else { return }
        let placeIDs = Set(entries.compactMap(ownerCountPlaceID))
        guard !placeIDs.isEmpty else { return }
        let oldSize = requestedCountPlaceIDs.count
        requestedCountPlaceIDs.formUnion(placeIDs)
        if requestedCountPlaceIDs.count != oldSize { applyLiveVisitCounts(backend.poiVisitDayCounts) }
        let owner = environment.myMapArchive.currentUserID
        // Another visible group may contain this place too. Let the bounded,
        // deduplicated read finish even when the first group scrolls away.
        await Task { @MainActor in
            await backend.ensurePOIVisitDayCounts(placeIDs.map { .init(placeId: $0, ownerId: owner) })
        }.value
    }

    private func applyLiveVisitCounts(_ counts: [BackendPOIVisitCountKey: Int]) {
        guard !requestedCountPlaceIDs.isEmpty else { return }
        let owner = environment.myMapArchive.currentUserID
        var relevant = [UUID: Int]()
        for placeID in requestedCountPlaceIDs {
            if let n = counts[.init(placeId: placeID, ownerId: owner)], n > 0 { relevant[placeID] = n }
        }
        guard relevant != ownerVisitCounts else { return }
        objectWillChange.send()
        ownerVisitCounts = relevant
    }

    /// Act on the current owner's canonical row, not the cell's cached place or
    /// filtered index. Visits are memories; bookmarks are place relationships.
    func removePlaceRow(_ entry: ProfileATrialEntry) async throws {
        guard entry.kind != .post else { throw BackendClientError.message("This action is only for check-ins and saved places.") }
        guard let row = entries.first(where: { $0.id == entry.id && $0.kind == entry.kind }) else { return }
        let archive = environment.myMapArchive
        let backend = environment.backend
        if let backend, !backend.isActive || backend.user.id != archive.currentUserID {
            throw BackendClientError.unauthorized
        }
        switch row.kind {
        case .visit:
            if let road = row.recordedRoad {
                guard let backend, road.ownerID == archive.currentUserID,
                      backend.roadRecords.value.contains(where: { $0.id == road.id && $0.ownerId == road.ownerID })
                else { throw BackendClientError.message("This recording is not available.") }
                try await backend.deletePost(memoryID: road.id)
                return
            }
            guard let visit = row.checkIn, visit.userId == archive.currentUserID, let place = row.poi else {
                throw BackendClientError.message("This check-in cannot be deleted.")
            }
            if let backend {
                // Includes cancellation of this exact queued publication when not yet uploaded.
                try await backend.deletePost(memoryID: visit.id)
            } else {
                archive.removeDemoVisit(visit.id, at: place.id)
            }
        case .saved:
            guard let placeID = row.placeID.flatMap(UUID.init(uuidString:)) else {
                throw BackendClientError.message("This saved place cannot be removed.")
            }
            if let backend {
                try await backend.setPlaceSaved(placeID, saved: false)
                guard !backend.savedPlaces.contains(where: { $0.id == placeID }) else {
                    throw BackendClientError.message("Your bookmark is being updated. Try again.")
                }
            } else {
                archive.unsaveDemoPlace(placeID)
            }
        case .post:
            throw BackendClientError.message("This action is only for check-ins and saved places.")
        }
    }

    func prepareBookmarks(all:Bool) async {
        guard environment.backend != nil else { return }
        if lastBookmarkRefresh.map({Date.now.timeIntervalSince($0) > 90}) ?? true {
            guard await loadSaved(more:false) else { return }
        }
        while all && hasMoreSaved && !Task.isCancelled {
            guard await loadSaved(more:true) else { return }
        }
    }
    func refreshSaved() async { _ = await loadSaved(more:false) }
    func loadMoreSaved() async { _ = await loadSaved(more:true) }
    private func loadSaved(more:Bool) async -> Bool {
        if let current=savedRead { return await current.value }
        guard let store=environment.backend, !more || store.hasMoreSavedPlaces else { return false }
        let task=Task { @MainActor in
            defer { self.savedRead=nil; self.hasMoreSaved=store.hasMoreSavedPlaces }
            do {
                try await store.loadSavedPlaces(more:more)
                if !more { self.lastBookmarkRefresh = .now }; self.savedIssue=nil
                return true
            } catch { if !(error is CancellationError) {self.savedIssue="Couldn’t refresh saved places."}; return false }
        }
        savedRead=task
        return await task.value
    }

    static func poster(_ media: [RatedPOI.Media]) -> URL? {
        for item in media {
            switch item.kind {
            case .photo(let url): return url
            case .video(_, let poster): if let poster { return poster }
            }
        }
        return nil
    }

    static func poster(_ reel: RealPost) -> URL? {
        for asset in reel.attachments {
            switch asset.kind {
            case .photo(let url): return url
            case .video(_, let poster): if let poster { return poster }
            case .emoji: break
            }
        }
        return nil
    }

    private func postEntry(_ reel: RealPost, isPrivate: Bool, titleOverride: String? = nil) -> ProfileATrialEntry {
        let title = titleOverride ?? RealPost.titleLine(in: reel.message) ?? reel.locationName ?? "Post"
        // A Post's custom location identity is never a directory POI or proof of a visit.
        return .init(id: "post:" + reel.id.uuidString, kind: .post, title: title, subtitle: reel.locationName ?? "",
            date: reel.activityDate, coordinate: reel.center, placeID: reel.locationID.map { "post:" + $0.uuidString },
            thumbnailURL: Self.poster(reel), isPrivate: isPrivate, post: reel)
    }

    private func visitEntries(in places: [RatedPOI], forGuest: Bool) -> [ProfileATrialEntry] {
        let owner = environment.myMapArchive.currentUserID
        return places.flatMap { place in
            let id = environment.backend?.canonicalPlaceID(for: place.id) ?? place.id
            return place.checkIns.filter { $0.userId == owner }.map { archived in
                var visit = archived
                if forGuest {
                    visit.ownerOnly = false
                } else if visit.ownerOnly == nil, environment.backend == nil {
                    // Legacy demo fixtures don't carry an audience. The demo
                    // owns the complete shared-ID set, unlike a server feed.
                    visit.ownerOnly = !sharedVisitIDs.contains(visit.id)
                }
                let comment = visit.comment?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let meta = [visit.customEmoji, comment.isEmpty ? nil : comment].compactMap { $0 }.joined(separator: " · ")
                var slice = place
                slice.checkIns = [visit]; slice.media = visit.media; slice.comments = []
                if forGuest {
                    slice.highlight = nil; slice.secondary = nil
                    slice.isFavoritedByCurrentUser = false; slice.favoritesCount = 0
                    slice.tags = visit.tag.map { [.init(tag: $0, count: 1)] } ?? []
                    slice.refreshEndorsementSummary()
                }
                return ProfileATrialEntry(id: "visit:" + visit.id.uuidString, kind: .visit, title: place.poi.name,
                    subtitle: meta.isEmpty ? place.poi.category.displayName : meta, date: visit.activityDate,
                    coordinate: place.poi.coordinate, placeID: id.uuidString, thumbnailURL: Self.poster(visit.media),
                    isPrivate: !forGuest && !sharedVisitIDs.contains(visit.id), checkIn: visit, poi: slice, isGuestProjection: forGuest)
            }
        }
    }

    private static func timeline(_ values: [ProfileATrialEntry]) -> [ProfileATrialEntry] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.id).inserted }.sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }
    }

    private func updateGuest(pois: [RatedPOI], posts: [RealPost], excludingVisits removed: Set<UUID> = []) {
        let owner = environment.myMapArchive.currentUserID
        let allowedPosts = posts.filter {
            $0.userId == owner && !removedNotebookIDs.contains($0.id)
                && ($0.visibility == .publicAll || $0.visibility == .friendsOnly)
        }
        let guestVisits = visitEntries(in: pois, forGuest: true)
        let visits = removed.isEmpty ? guestVisits : guestVisits.filter { entry in
            guard let visit = entry.checkIn else { return false }
            return !removed.contains(visit.id)
        }
        // Guest detail, thumbnail and caption all come from the shared record itself,
        // not from a private record that happens to have the same id.
        guestEntries = Self.timeline(allowedPosts.map { postEntry($0, isPrivate: false) } + visits)

        // Mock profile owner's deliberately featured cities. There is no corresponding
        // consent/locality field on real accounts; leave them empty rather than infer it.
        if environment.backend == nil, owner == PreviewData.chengsiPublishedProfile.user.id {
            let visited = Set(visits.compactMap { visit in
                visit.poi.flatMap { PreviewData.locationLabel(for: $0.id) }.flatMap(UserMapCity.city(from:))
            })
            featuredGuestCities = ["Bangkok", "Los Angeles"].filter(visited.contains)
        }

        let visitIDs = Set(visits.compactMap { $0.checkIn?.id }), postIDs = Set(allowedPosts.map(\.id))
        if sharedVisitIDs != visitIDs || sharedPostIDs != postIDs {
            sharedVisitIDs = visitIDs; sharedPostIDs = postIDs
            updateArchive(environment.myMapArchive.privateSnapshots.value)
        }
    }

    private func updateArchive(_ snap: MyMapArchiveStore.Snapshot) {
        let me = environment.myMapArchive.currentUserID
        if environment.backend == nil {
            // The demo owns the full local archive, unlike a loaded feed or a filtered row slice.
            var days: [UUID: Set<String>] = [:]
            for place in snap.pois {
                for visit in place.checkIns where visit.userId == me {
                    days[place.id, default: []].insert(POIVisitDay.key(for: visit, coordinate: place.poi.coordinate))
                }
            }
            ownerVisitCounts = days.mapValues(\.count)
        }
        archiveVisits = visitEntries(in: snap.pois, forGuest: false)
        publishOwnerArchive(snap.reels)
    }

    private func publishOwnerArchive(_ reels: [RealPost]) {
        let owner = environment.myMapArchive.currentUserID
        let forbidden = environment.backend?.privateMapEditorUnavailableIDs ?? []
        let tombstones = environment.backend?.privateMapEditorDeletedIDs ?? []
        var occupied = Set(reels.map(\.id))
        occupied.formUnion(sharedPostIDs)
        let candidates = notebookRecords.filter {
            $0.audience == .privateOnly && !forbidden.contains($0.id) && !removedNotebookIDs.contains($0.id)
        }
        let local = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        var posts = reels.compactMap { original -> ProfileATrialEntry? in
            guard original.userId == owner, !tombstones.contains(original.id), !removedNotebookIDs.contains(original.id) else { return nil }
            if environment.backend == nil, environment.myMapArchive.demoEditedPostIDs.contains(original.id) {
                return postEntry(original, isPrivate: original.visibility == .privateOnly)
            }
            // The archive also contains autosaved private drafts.
            if original.visibility == .privateOnly, local[original.id] == nil, notebookPlacements[original.id] == nil,
               !sharedPostIDs.contains(original.id) { return nil }
            if original.visibility == .privateOnly, original.capsuleId == nil || local[original.id]?.legacyBubbleMemberIDs != nil, !sharedPostIDs.contains(original.id) {
                if let record = local[original.id] { return notebookEntry(record, original: original, owner: owner) }
            }
            var post = original
            if (original.visibility != .privateOnly || original.capsuleId != nil),
               let placement = notebookPlacements[original.id] {
                post.center = .init(latitude: placement.latitude, longitude: placement.longitude)
                post.locationID = placement.locationID
            }
            let isShared: Bool
            if let backend = environment.backend, let receipt = backend.ownedMemories[post.id] {
                isShared = receipt.ownerId == owner && receipt.owner.id == owner && receipt.kind == "reel"
                    && (receipt.visibility == "public" || receipt.visibility == "friends")
                    && (receipt.moderationStatus == nil || receipt.moderationStatus == "approved")
            } else {
                isShared = sharedPostIDs.contains(post.id) || (environment.backend == nil
                    && post.visibility == .friendsOnly && environment.myMapArchive.demoFriendSharedPostIDs.contains(post.id))
            }
            return postEntry(post, isPrivate: original.visibility == .privateOnly || !isShared)
        }
        // A saved offline entry need not exist in the backend archive yet. An
        // imported copy of a published/Post/Bubble ID never creates a second row.
        posts += candidates.filter { !occupied.contains($0.id) }.map { notebookEntry($0, original: nil, owner: owner) }
        archiveEntries = Self.timeline(posts + archiveVisits + ownerRoadRows)
        // The owner finds a note by when it was recorded, even after sharing
        // it later. Leave guest and map activity dates/queues untouched.
        ownerPostGrid = Self.timeline(posts.map { entry in
            var row = entry
            row.date = entry.post?.createdAt ?? entry.date
            return row
        })
        publishedPostCount = ownerPostGrid.lazy.filter(\.isPublishedPost).count
        publish()
    }

    private func notebookEntry(_ record: MapEditablePostRecord, original: RealPost?, owner: UUID) -> ProfileATrialEntry {
        let edited = record.mapPost(ownerID: owner)
        var post = original ?? edited
        post.center = edited.center
        post.locationID = edited.locationID
        post.locationName = edited.locationName
        post.message = edited.message
        post.albumTitle = edited.albumTitle
        post.albumBody = edited.albumBody
        post.inlineBubbles = edited.inlineBubbles
        post.inlineBubbleBody = edited.inlineBubbleBody
        // Keep the editor's new ordering/deletions; reuse a matching original
        // asset if it's already readable but the editor only has its opaque ID.
        let originals = Dictionary((original?.attachments ?? []).map { ($0.id, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        post.attachments = edited.attachments.map { item in
            guard let old = originals[item.id] else { return item }
            switch (item.kind, old.kind) {
            case (.photo(let url), .photo) where url.scheme == "mapflick-media": return old
            case (.video(let url, let poster), .video(let oldURL, let oldPoster)):
                var merged = item
                merged.kind = .video(url: url.scheme == "mapflick-media" ? oldURL : url, poster: poster ?? oldPoster)
                merged.videoMetadata = old.videoMetadata
                return merged
            default: return item
            }
        }
        // Use the same Title the owner edits on the map. Without one, postEntry
        // falls back to the caption; published originals keep their own title.
        let title = record.notebookTitle ?? (environment.backend != nil ? edited.locationName : nil)
        var entry = postEntry(post, isPrivate: true, titleOverride: title)
        entry.ownerOriginalBubbleIDs = record.legacyBubbleMemberIDs
        return entry
    }

    private func publish() { entries = archiveEntries + savedEntries }
}
