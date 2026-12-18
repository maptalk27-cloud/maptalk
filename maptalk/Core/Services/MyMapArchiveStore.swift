import Combine
import CoreLocation
import Foundation

/// The destination a new memory takes at the moment it is made.
///
/// A live post is also part of its author's MyMap history; a private memory
/// lives only in that history until a later publishing flow promotes it.
enum MapPublishAudience: Hashable {
    case livePublic
    case privateMyMap
}

/// Shared, in-memory ownership for the current person's map memories.
///
/// The app still uses read-only mock repositories for the world map. This
/// store is their local companion: it preserves newly made content across the
/// MapTalk and MyMap tabs without pretending mock data has been written back
/// to a server. One instance is owned by `AppEnvironment`, so its preview
/// baseline is seeded once per app environment rather than once per view.
@MainActor
final class MyMapArchiveStore: ObservableObject {
    struct Snapshot {
        let pois: [RatedPOI]
        let reels: [RealPost]
        let bubbles: [JourneyPost]
        let folders: [JourneyFolder]
    }

    /// Consumers that derive a complete timeline observe one committed value,
    /// never the intermediate POI/Reel/Bubble assignments of a server refresh.
    let privateSnapshots = CurrentValueSubject<Snapshot, Never>(
        Snapshot(pois: [], reels: [], bubbles: [], folders: []))
    // Home and Profile use the same account-wide visit index, independent of map filters.
    private var postLocations = MapTalkPostLocationCache()
    var postLocationLibrary: MapTalkPostLocationLibrary { postLocations.library }
    private var snapshotUpdateDepth = 0
    private var hasPendingSnapshot = false

    /// New public content that MapTalk can overlay on top of its read-only
    /// repository stream.
    @Published private(set) var publicPOIOverlays: [RatedPOI] { didSet { privateOnlyPOICache = nil } }
    @Published private(set) var publicReelOverlays: [RealPost]
    // Demo repository seeds are immutable. Keep removals in the account's shared
    // demo store so reopening Profile cannot bring a seed visit/bookmark back.
    let demoRemovedVisitIDs = CurrentValueSubject<Set<UUID>, Never>([])
    private(set) var demoUnsavedPlaceIDs = Set<UUID>()
    /// A seeded Friends Post was actually shared, even though the public demo
    /// profile correctly omits it. Used only for the owner's publication stamp.
    private(set) var demoFriendSharedPostIDs = Set<UUID>()
    private(set) var demoEditedPostIDs = Set<UUID>()

    /// Change the existing demo original, never a map's display copy or its placement.
    func updateDemoPost(_ id: UUID, change: (inout RealPost) -> Void) throws {
        guard folderStorageURL == nil,
              let index = privateReels.firstIndex(where: { $0.id == id && $0.userId == currentUserID }) else {
            throw BackendClientError.message("This Post is no longer available.")
        }
        var post = privateReels[index]
        change(&post)
        demoEditedPostIDs.insert(id)
        if post.visibility == .friendsOnly { demoFriendSharedPostIDs.insert(id) }
        else { demoFriendSharedPostIDs.remove(id) }
        privateReels[index] = post
        // Notify the shared projection even when a seeded public Post becomes private.
        var overlays = publicReelOverlays.filter { $0.id != id }
        if post.visibility == .publicAll { overlays.append(post) }
        publicReelOverlays = overlays
    }
    private var demoCheckInOrigins: [UUID: CLLocationCoordinate2D] = [:]
    private(set) var demoEditedVisitIDs = Set<UUID>()
    private lazy var demoSharedSeeds = PreviewData.profileRatedPOIs(for: PreviewData.chengsiPublishedProfile.user,
        customPOIs: PreviewData.chengsiPublishedProfile.pois)

    /// Immutable Bubble snapshots reachable through a public Reel's capsule.
    @Published private(set) var publicBubbleCatalog: [JourneyPost]

    /// Everything the current person can revisit in MyMap, including items
    /// also present in the public overlays above.
    @Published private(set) var privatePOIs: [RatedPOI] {
        didSet { privateOnlyPOICache = nil; publishPrivateSnapshot() }
    }
    private var privateOnlyPOICache: Set<UUID>?
    @Published private(set) var privateReels: [RealPost] { didSet { publishPrivateSnapshot() } }
    @Published private(set) var privateBubbleCatalog: [JourneyPost] { didSet { publishPrivateSnapshot() } }
    @Published private(set) var journeyFolders: [JourneyFolder] { didSet { publishPrivateSnapshot() } }

    /// Existing published Journey capsules are legacy presentation data. They
    /// stay immutable here, while `JourneyFolder` remains the editable local
    /// organizer.
    let legacyJourneyCatalog: [JourneyPost]

    let currentUserID: UUID
    /// Personal map pins belong to this archive, never to a public feed, viewport, or profile.
    let personalPOIPins: PersonalPOIPinStore
    private var folderStorageURL: URL?

    init(
        currentUserID: UUID? = nil,
        seed: PreviewData.ChengsiMock? = nil,
        startsEmpty: Bool = false
    ) {
        publicPOIOverlays = []
        publicReelOverlays = []
        publicBubbleCatalog = []
        privatePOIs = []
        privateReels = []
        privateBubbleCatalog = []
        journeyFolders = []
        if startsEmpty {
            // Connected accounts must not construct the entire preview archive just to discard
            // it. Their explicit identity bypasses every mock-data initializer below.
            let ownerID = currentUserID ?? seed?.user.id ?? PreviewData.currentUser.id
            self.currentUserID = ownerID
            personalPOIPins = PersonalPOIPinStore(ownerID: ownerID, isDemo: false)
            legacyJourneyCatalog = []
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("BackendAccounts/\(ownerID.uuidString)", isDirectory: true)
            folderStorageURL = directory.appendingPathComponent("collections.json")
            if let url = folderStorageURL, let data = try? Data(contentsOf: url),
               let saved = try? JSONDecoder().decode([JourneyFolder].self, from: data) {
                journeyFolders = saved.filter { $0.userId == ownerID }
            }
        } else {
            let baseline = seed ?? PreviewData.chengsiPrivateArchive
            let ownerID = currentUserID ?? baseline.user.id
            self.currentUserID = ownerID
            personalPOIPins = PersonalPOIPinStore(ownerID: ownerID, isDemo: true)
            legacyJourneyCatalog = baseline.journeys
            privatePOIs = PreviewData.profileRatedPOIs(for: baseline.user, customPOIs: baseline.pois)
            // These synthetic visits take place at the seeded POI. Freeze the fixture GPS
            // once, so correcting the landmark cannot widen the next correction radius.
            for place in privatePOIs {
                for visit in place.checkIns where visit.userId == ownerID {
                    demoCheckInOrigins[visit.id] = place.poi.coordinate
                }
            }
            demoFriendSharedPostIDs = Set(baseline.reels.filter { $0.userId == ownerID && $0.visibility == .friendsOnly }.map(\.id))
            privateReels = baseline.reels
            journeyFolders = baseline.journeyFolders.filter { $0.userId == ownerID }
        }
        publishPrivateSnapshot()
    }

    /// Synchronous transactions preserve immediate local updates and the
    /// initial CurrentValueSubject snapshot without scheduling UI work later.
    func withSnapshotUpdate(_ update: () -> Void) {
        snapshotUpdateDepth += 1
        defer {
            snapshotUpdateDepth -= 1
            if snapshotUpdateDepth == 0, hasPendingSnapshot { publishPrivateSnapshot() }
        }
        update()
    }

    private func publishPrivateSnapshot() {
        guard snapshotUpdateDepth == 0 else {
            hasPendingSnapshot = true
            return
        }
        hasPendingSnapshot = false
        postLocations.update(ownPosts: privateReels, visitedPlaces: privatePOIs, currentUserID: currentUserID)
        privateSnapshots.send(Snapshot(pois: privatePOIs, reels: privateReels,
            bubbles: privateBubbleCatalog, folders: journeyFolders))
    }

    func replaceServerRecords(pois: [RatedPOI], reels: [RealPost]) {
        withSnapshotUpdate {
            privatePOIs = pois
            privateReels = reels
            publicPOIOverlays = []
            publicReelOverlays = []
        }
    }

    /// Replace server projections as media fills in or a parent is withdrawn.
    /// The server owns snapshot immutability; these are hydrated UI copies.
    func replaceServerBubbles(privateBubbles: [JourneyPost], publicBubbles: [JourneyPost]) {
        privateBubbleCatalog = privateBubbles
        publicBubbleCatalog = publicBubbles
    }

    /// A visibility acknowledgement is not an archive reload. Keep the entry's
    /// position and immutable Bubble; retire only this parent's shared copies.
    func withdrawServerPost(_ post: RealPost, bubble: JourneyPost?) {
        guard post.userId == currentUserID, post.visibility == .privateOnly else { return }
        withSnapshotUpdate {
            if let index = privateReels.firstIndex(where: { $0.id == post.id }) {
                privateReels[index] = post
            } else {
                let index = privateReels.firstIndex {
                    post.activityDate == $0.activityDate ? post.id.uuidString < $0.id.uuidString : post.activityDate > $0.activityDate
                } ?? privateReels.endIndex
                privateReels.insert(post, at: index)
            }
            if publicReelOverlays.contains(where: { $0.id == post.id }) {
                publicReelOverlays.removeAll { $0.id == post.id }
            }
            if let bubble, !privateBubbleCatalog.contains(where: { $0.id == bubble.id }) {
                privateBubbleCatalog.append(bubble)
            }
            if publicBubbleCatalog.contains(where: { $0.id == post.id }) {
                publicBubbleCatalog.removeAll { $0.id == post.id }
            }
        }
    }

    private func persistFolders() {
        do {
            try writeFolders(journeyFolders)
        } catch {
            // Keep the in-memory edit; callers observe an actionable save issue.
            persistenceIssue = "Could not save Highlights on this device. Please try again."
        }
    }

    private func writeFolders(_ folders: [JourneyFolder]) throws {
        guard let url = folderStorageURL else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(folders).write(to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// A queued new place temporarily uses its local post ID. On confirmation,
    /// retain all Collection memberships under the server's canonical place ID.
    /// Persist before acknowledging the remap so the upload queue can safely
    /// replay it after a crash or a failed disk write.
    func remapPOIReference(from sourceID: UUID, to destinationID: UUID) throws {
        guard sourceID != destinationID else { return }
        privateOnlyPOICache = nil
        // An offline check-in can already be pinned when the server confirms its real place ID.
        // A local map decoration must not prevent an already accepted check-in from completing.
        var pinIssue: String?
        if personalPOIPins.icon(for: sourceID) != nil {
            do { try personalPOIPins.remap(from: sourceID, to: destinationID) }
            catch {
                pinIssue = "Your check-in was saved, but its map pin could not be updated on this device."
                persistenceIssue = pinIssue
            }
        }
        let source = JourneyFolder.MemberReference.poi(sourceID)
        let destination = JourneyFolder.MemberReference.poi(destinationID)
        var changed = false
        let updated = journeyFolders.map { folder in
            guard folder.userId == currentUserID, folder.memberReferences.contains(source) else { return folder }
            var result = folder
            result.memberReferences = unique(folder.memberReferences.map { $0 == source ? destination : $0 })
            result.updatedAt = .now
            changed = true
            return result
        }
        guard changed else { return }
        do {
            try writeFolders(updated)
        } catch {
            persistenceIssue = "Could not save Highlights on this device. Please try again."
            throw error
        }
        journeyFolders = updated
        persistenceIssue = pinIssue
    }

    @Published var persistenceIssue: String?

    /// Metadata for the owner's map only. Unknown, pending without an audience, and
    /// mixed visits cannot establish a private place. Never infer privacy from feed age.
    func knownPrivateOnlyPOIIDs(canonicalID: (UUID) -> UUID) -> Set<UUID> {
        if let privateOnlyPOICache { return privateOnlyPOICache }
        // The demo's public overlays replace (rather than append to) its seed visits.
        var demoShared: [UUID: Set<UUID>] = [:]
        let isDemo = folderStorageURL == nil
        if isDemo {
            for place in demoSharedSeeds {
                demoShared[place.id] = Set(place.checkIns.map(\.id))
            }
            for place in publicPOIOverlays {
                demoShared[place.id] = Set(place.checkIns.map(\.id))
            }
        }
        var knownPrivate = Set<UUID>(), ambiguous = Set<UUID>()
        for place in privatePOIs {
            let id = canonicalID(place.id)
            for visit in place.checkIns where visit.userId == currentUserID {
                let sharedInDemo = isDemo && demoShared[place.id]?.contains(visit.id) == true
                let privateVisit = !sharedInDemo && (visit.ownerOnly ?? isDemo)
                if privateVisit { knownPrivate.insert(id) } else { ambiguous.insert(id) }
            }
        }
        knownPrivate.subtract(ambiguous)
        privateOnlyPOICache = knownPrivate
        return knownPrivate
    }

    /// Saves the person's complete POI history to MyMap. A public publish must
    /// also provide a separately constructed projection containing only
    /// public check-ins; this prevents an earlier private capture at the same
    /// landmark from being promoted accidentally.
    @discardableResult
    func savePOI(
        _ privateVersion: RatedPOI,
        publicVersion: RatedPOI?,
        audience: MapPublishAudience
    ) -> RatedPOI {
        if audience == .livePublic {
            guard let publicVersion,
                  publicVersion.id == privateVersion.id else {
                assertionFailure("A public POI needs a matching public-only projection")
                return privateVersion
            }
        }

        upsert(privateVersion, into: &privatePOIs)

        if audience == .livePublic {
            guard let publicVersion else { return privateVersion }
            upsert(publicVersion, into: &publicPOIOverlays)
        }

        return privateVersion
    }

    func removeDemoVisit(_ visitID: UUID, at placeID: UUID) {
        guard folderStorageURL == nil,
              let index = privatePOIs.firstIndex(where: { $0.id == placeID }),
              privatePOIs[index].checkIns.contains(where: { $0.id == visitID && $0.userId == currentUserID })
        else { return }
        func removingVisit(from place: RatedPOI) -> RatedPOI {
            var copy = place
            let removed = Set(copy.checkIns.filter { $0.id == visitID }.flatMap { $0.media.map(\.id) })
            copy.checkIns.removeAll { $0.id == visitID }
            let kept = Set(copy.checkIns.flatMap { $0.media.map(\.id) })
            copy.media.removeAll { removed.contains($0.id) && !kept.contains($0.id) }
            copy.refreshEndorsementSummary()
            return copy
        }
        withSnapshotUpdate {
            let remaining = removingVisit(from: privatePOIs[index])
            if remaining.checkIns.isEmpty && !remaining.isFavoritedByCurrentUser {
                removeFromPrivateArchive(.poi(placeID))
            } else {
                privatePOIs[index] = remaining
            }
            if let overlay = publicPOIOverlays.firstIndex(where: { $0.id == placeID }) {
                publicPOIOverlays[overlay] = removingVisit(from: publicPOIOverlays[overlay])
            }
            demoRemovedVisitIDs.send(demoRemovedVisitIDs.value.union([visitID]))
        }
    }

    func rememberDemoCheckInOrigin(_ id: UUID, coordinate: CLLocationCoordinate2D) {
        guard folderStorageURL == nil, demoCheckInOrigins[id] == nil else { return }
        demoCheckInOrigins[id] = coordinate
    }

    func demoEditableVisit(_ id: UUID) throws -> CheckInEditBaseline {
        guard folderStorageURL == nil, !demoRemovedVisitIDs.value.contains(id),
              let place = privatePOIs.first(where: { $0.checkIns.contains { $0.id == id && $0.userId == currentUserID } }),
              let visit = place.checkIns.first(where: { $0.id == id }) else {
            throw BackendClientError.message("This check-in is no longer available.")
        }
        let shared = publicPOIOverlays.first { $0.id == place.id } ?? demoSharedSeeds.first { $0.id == place.id }
        return .init(id: id, placeID: place.id, name: place.poi.name, origin: demoCheckInOrigins[id],
                     visibility: shared?.checkIns.contains { $0.id == id } == true ? "public" : "private",
                     feeling: visit.endorsement?.rawValue ?? visit.customEmoji ?? "")
    }

    func editDemoVisit(_ draft: CheckInEditBaseline, place: POI?, visibility: String, feeling: String) throws {
        let current = try demoEditableVisit(draft.id)
        guard current.placeID == draft.placeID, current.feeling == draft.feeling, current.visibility == draft.visibility,
              let source = privatePOIs.first(where: { $0.id == current.placeID }),
              var visit = source.checkIns.first(where: { $0.id == draft.id }) else {
            throw BackendClientError.message("This check-in changed. Reopen it to edit.")
        }
        let destination = place ?? source.poi
        if destination.id != source.id {
            guard let origin = current.origin, POISelectionPolicy.distance(from: origin, to: destination.coordinate) <= POISelectionPolicy.searchRadius else {
                throw BackendClientError.message("Choose a place within 500 m of the original check-in.")
            }
        }
        visit.endorsement = .init(rawValue: feeling)
        visit.customEmoji = POICustomFeeling.normalized(feeling)
        visit.ownerOnly = visibility == "private"
        // Remove/replace only this attachment. Neither other visitors' media nor
        // the original visit time belong to the edit.
        func updated(_ base: RatedPOI, adding: Bool) -> RatedPOI {
            var value = base
            let removed = Set(value.checkIns.filter { $0.id == visit.id }.flatMap { $0.media.map(\.id) })
            value.checkIns.removeAll { $0.id == visit.id }
            if adding { value.checkIns.append(visit) }
            let kept = Set(value.checkIns.flatMap { $0.media.map(\.id) })
            value.media.removeAll { removed.contains($0.id) && !kept.contains($0.id) }
            var seen = Set(value.media.map(\.id))
            if adding { value.media.append(contentsOf: visit.media.filter { seen.insert($0.id).inserted }) }
            value.refreshEndorsementSummary()
            return value
        }
        func empty(_ poi: POI) -> RatedPOI {
            var value = RatedPOI.bookmarkedLandmark(poi)
            value.isFavoritedByCurrentUser = false
            return value
        }
        let pins = source.id == destination.id ? [destination] : [source.poi, destination]
        var mine = privatePOIs, shared = publicPOIOverlays
        for pin in pins {
            let personal = updated(mine.first { $0.id == pin.id } ?? empty(pin), adding: pin.id == destination.id)
            if personal.checkIns.isEmpty && !personal.isFavoritedByCurrentUser { mine.removeAll { $0.id == pin.id } }
            else { upsert(personal, into: &mine) }
            let visible = shared.first { $0.id == pin.id } ?? demoSharedSeeds.first { $0.id == pin.id } ?? empty(pin)
            upsert(updated(visible, adding: visibility == "public" && pin.id == destination.id), into: &shared)
        }
        demoEditedVisitIDs.insert(visit.id)
        withSnapshotUpdate { privatePOIs = mine; publicPOIOverlays = shared }
    }

    /// A read-only demo repository may emit its old visit after an edit. Public
    /// overlays carry the replacement; do not re-merge the old copy or its media.
    func excludingEditedDemoSeeds(_ place: RatedPOI) -> RatedPOI {
        guard !demoEditedVisitIDs.isEmpty, place.checkIns.contains(where: { demoEditedVisitIDs.contains($0.id) }) else { return place }
        var value = place
        let removed = Set(value.checkIns.filter { demoEditedVisitIDs.contains($0.id) }.flatMap { $0.media.map(\.id) })
        value.checkIns.removeAll { demoEditedVisitIDs.contains($0.id) }
        let kept = Set(value.checkIns.flatMap { $0.media.map(\.id) })
        value.media.removeAll { removed.contains($0.id) && !kept.contains($0.id) }
        value.refreshEndorsementSummary()
        return value
    }

    func unsaveDemoPlace(_ placeID: UUID) {
        guard folderStorageURL == nil else { return }
        demoUnsavedPlaceIDs.insert(placeID)
        if let index = privatePOIs.firstIndex(where: { $0.id == placeID && $0.isFavoritedByCurrentUser }) {
            var place = privatePOIs[index]
            place.isFavoritedByCurrentUser = false
            place.favoritesCount = max(0, place.favoritesCount - 1)
            privatePOIs[index] = place
        } else {
            publishPrivateSnapshot()
        }
    }

    /// Undo an unsave in the open demo bookmark. Not a general-purpose save
    /// or a way to insert a place/check-in into the personal archive.
    func restoreDemoBookmark(_ placeID: UUID) {
        guard folderStorageURL == nil, demoUnsavedPlaceIDs.remove(placeID) != nil else { return }
        if let index = privatePOIs.firstIndex(where: { $0.id == placeID && !$0.isFavoritedByCurrentUser }) {
            var place = privatePOIs[index]
            place.isFavoritedByCurrentUser = true
            place.favoritesCount += 1
            privatePOIs[index] = place
        } else {
            publishPrivateSnapshot()
        }
    }

    /// Demo feedback updates only its authored visit. Never promote a private
    /// visit into the public projection or rewrite a published Bubble snapshot.
    @discardableResult
    func updatePOIFeedback(checkInID: UUID, endorsement: RatedPOI.Endorsement?,
                           customEmoji: String? = nil, comment: String) -> Bool {
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf16.count <= 1_000, !text.contains("\0"),
              customEmoji == nil || (endorsement == nil && POICustomFeeling.normalized(customEmoji) != nil),
              let placeIndex = privatePOIs.firstIndex(where: { place in
                  place.checkIns.contains { $0.id == checkInID && $0.userId == currentUserID }
              }),
              let visitIndex = privatePOIs[placeIndex].checkIns.firstIndex(where: { $0.id == checkInID }) else {
            return false
        }
        var personalPlace = privatePOIs[placeIndex]
        personalPlace.checkIns[visitIndex].endorsement = endorsement
        personalPlace.checkIns[visitIndex].customEmoji = customEmoji
        personalPlace.checkIns[visitIndex].comment = text.isEmpty ? nil : text
        personalPlace.refreshEndorsementSummary()
        privatePOIs[placeIndex] = personalPlace

        if let publicIndex = publicPOIOverlays.firstIndex(where: { $0.id == personalPlace.id }),
           let publicVisitIndex = publicPOIOverlays[publicIndex].checkIns.firstIndex(where: {
               $0.id == checkInID && $0.userId == currentUserID
           }) {
            var publicPlace = publicPOIOverlays[publicIndex]
            publicPlace.checkIns[publicVisitIndex].endorsement = endorsement
            publicPlace.checkIns[publicVisitIndex].customEmoji = customEmoji
            publicPlace.checkIns[publicVisitIndex].comment = text.isEmpty ? nil : text
            publicPlace.refreshEndorsementSummary()
            publicPOIOverlays[publicIndex] = publicPlace
        }
        return true
    }

    /// Saves a Reel to MyMap and, for a live post, makes it available as a
    /// public-map overlay.
    @discardableResult
    func saveReel(
        _ reel: RealPost,
        audience: MapPublishAudience
    ) -> RealPost {
        if audience == .privateMyMap { demoFriendSharedPostIDs.remove(reel.id) }
        upsert(reel, into: &privateReels)

        if audience == .livePublic {
            upsert(reel, into: &publicReelOverlays)
        }

        return reel
    }

    /// Persists the immutable Bubble snapshot attached to a Reel.
    ///
    /// A Bubble is always retained in its author's private catalog. Only a
    /// Bubble attached to a live Reel is also discoverable from the public
    /// Reel stream. Folder membership is deliberately not involved: choosing
    /// a Folder during publishing is only a shortcut for creating this
    /// independent snapshot.
    @discardableResult
    func saveBubble(
        _ bubble: JourneyPost,
        audience: MapPublishAudience
    ) -> JourneyPost {
        let snapshot: JourneyPost
        if let existing = privateBubbleCatalog.first(where: { $0.id == bubble.id }) {
            snapshot = existing
        } else {
            privateBubbleCatalog.insert(bubble, at: 0)
            snapshot = bubble
        }

        if audience == .livePublic,
           publicBubbleCatalog.contains(where: { $0.id == snapshot.id }) == false {
            publicBubbleCatalog.insert(snapshot, at: 0)
        }

        return snapshot
    }

    /// Adds an existing private Reel to an editable Folder from MyMap's
    /// organizer flows. Publishing a Bubble must use `saveBubble` instead;
    /// that operation snapshots Folder contents without changing membership.
    @discardableResult
    func addReel(
        _ reelID: UUID,
        toJourneyFolder folderID: UUID
    ) -> JourneyFolder? {
        guard privateReels.contains(where: { $0.id == reelID }),
              let index = journeyFolders.firstIndex(where: {
                  $0.id == folderID && $0.userId == currentUserID
              }) else {
            return nil
        }

        var folder = journeyFolders[index]
        let reference = JourneyFolder.MemberReference.reel(reelID)
        guard folder.memberReferences.contains(reference) == false else {
            return folder
        }

        folder.memberReferences.append(reference)
        folder.updatedAt = .now
        journeyFolders[index] = folder
        persistFolders()
        return folder
    }

    @discardableResult
    func createJourneyFolder(
        title: String,
        memberReferences: [JourneyFolder.MemberReference] = []
    ) -> JourneyFolder {
        let now = Date()
        let folder = JourneyFolder(
            userId: currentUserID,
            title: normalizedFolderTitle(title),
            memberReferences: unique(memberReferences),
            createdAt: now,
            updatedAt: now
        )
        journeyFolders.insert(folder, at: 0)
        persistFolders()
        return folder
    }

    @discardableResult
    func saveJourneyFolder(_ folder: JourneyFolder) -> JourneyFolder? {
        guard folder.userId == currentUserID,
              let index = journeyFolders.firstIndex(where: { $0.id == folder.id }) else {
            return nil
        }

        var updated = folder
        updated.title = normalizedFolderTitle(updated.title)
        updated.memberReferences = unique(updated.memberReferences)
        updated.updatedAt = .now
        journeyFolders[index] = updated
        persistFolders()
        return updated
    }

    func deleteJourneyFolder(id: UUID) {
        journeyFolders.removeAll { folder in
            folder.id == id && folder.userId == currentUserID
        }
        persistFolders()
    }

    /// Removes only the MyMap copy. A live-post overlay remains live on the
    /// public map, matching MyMap's existing "remove from MyMap" meaning.
    func removeFromPrivateArchive(_ reference: JourneyFolder.MemberReference) {
        withSnapshotUpdate {
            switch reference {
            case let .reel(id):
                privateReels.removeAll { $0.id == id }
            case let .poi(id):
                privatePOIs.removeAll { $0.id == id }
            }

            journeyFolders = journeyFolders.map { folder in
                var updated = folder
                updated.memberReferences.removeAll { $0 == reference }
                if updated.memberReferences.count != folder.memberReferences.count {
                    updated.updatedAt = .now
                }
                return updated
            }
            persistFolders()
        }
    }

    private func normalizedFolderTitle(_ title: String) -> String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled Highlight" : cleaned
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

    private func upsert<Item: Identifiable>(
        _ item: Item,
        into collection: inout [Item]
    ) where Item.ID: Equatable {
        if let index = collection.firstIndex(where: { $0.id == item.id }) {
            collection[index] = item
        } else {
            collection.insert(item, at: 0)
        }
    }
}
