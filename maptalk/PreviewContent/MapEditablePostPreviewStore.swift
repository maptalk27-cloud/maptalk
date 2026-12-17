import Combine
import CoreLocation
import Foundation
import Network
import PhotosUI
import SwiftUI

enum MapEditablePostAudience: String, Codable, CaseIterable, Identifiable {
    case privateOnly = "private"
    case friends
    case publicAll = "public"
    case anonymous

    init(_ visibility: RealPost.Visibility) {
        switch visibility {
        case .privateOnly: self = .privateOnly
        case .friendsOnly: self = .friends
        case .publicAll: self = .publicAll
        case .anonymous: self = .anonymous
        }
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .privateOnly: "Private"
        case .friends: "Friends"
        case .publicAll: "Public"
        case .anonymous: "Anonymous"
        }
    }

    var icon: String {
        switch self {
        case .privateOnly: "lock.fill"
        case .friends: "person.2.fill"
        case .publicAll: "globe.americas.fill"
        case .anonymous: "person.crop.circle"
        }
    }
}

struct MapEditablePostPhoto: Identifiable, Codable, Equatable {
    var id: UUID
    /// Photo URL or video poster. A posterless video stores its video URL here
    /// as a backwards-compatible nonoptional placeholder; use posterURL to draw.
    var url: URL
    /// Optional so the original persisted photo-only JSON still decodes.
    var videoURL: URL?

    var isVideo: Bool { videoURL != nil }

    var posterURL: URL? {
        videoURL == url ? nil : url
    }

    init(id: UUID = UUID(), url: URL, videoURL: URL? = nil) {
        self.id = id
        self.url = url
        self.videoURL = videoURL
    }
}

struct MapEditablePostRecord: Identifiable, Codable, Equatable {
    var id: UUID
    var locationID: UUID
    var latitude: Double
    var longitude: Double
    var placeName: String
    /// Optional authored title, independent from the pin and its folder name.
    var title: String? = nil
    var caption: String
    var photos: [MapEditablePostPhoto]
    var audience: MapEditablePostAudience
    var createdAt: Date
    /// Only the top-level Post moves. Its attached snapshots keep their original places.
    var hasAttachedBubble: Bool? = nil
    var inlineBubbles: [MapPostInlineBubble]? = nil
    /// nil means no editable snapshot membership was authorized. [] is an existing empty Bubble.
    var legacyBubbleMemberIDs: [UUID]? = nil
    // Legacy private writing has no completion receipt. Visibility alone never finishes it.
    var postCompleted: Bool? = nil
    var isDraft: Bool { audience == .privateOnly && postCompleted != true }
    var isPublishedMapReference: Bool { audience != .privateOnly }
    var isPlacementOnly: Bool { isPublishedMapReference || (hasAttachedBubble == true && legacyBubbleMemberIDs == nil) }

    var coordinate: CLLocationCoordinate2D {
        .init(latitude: latitude, longitude: longitude)
    }

    nonisolated static func folderOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id.uuidString < rhs.id.uuidString
    }

    /// A display copy for the real account map only. Never promote the real
    /// place name into the notebook authoring field or put it in the sync queue.
    func mapPinArtwork(usingPlaceName: Bool) -> Self {
        guard usingPlaceName, title == nil, let name = PostLocationPolicy.normalizedName(placeName) else { return self }
        var display = self
        display.title = name
        return display
    }

    /// A render-only projection for existing marker/cover components. It is
    /// never inserted into a repository, outbox, archive, or backend request.
    func mapPost(ownerID: UUID) -> RealPost {
        return .init(id: id, userId: ownerID, center: coordinate, radiusMeters: 220,
            message: RealPost.readerMessage(title: title, body: caption),
            attachments: photos.prefix(9).map { media in
                if let videoURL = media.videoURL {
                    return .init(id: media.id, kind: .video(url: videoURL, poster: media.posterURL))
                }
                return .init(id: media.id, kind: .photo(media.url))
            },
            capsuleId: hasAttachedBubble == true ? id : nil,
            likes: [], comments: [], visibility: .privateOnly, createdAt: createdAt,
            expiresAt: .distantFuture, publishedAt: createdAt,
            locationName: PostLocationPolicy.normalizedName(placeName), locationID: locationID,
            inlineBubbles: inlineBubbles, inlineBubbleBody: inlineBubbles?.isEmpty == false ? caption : nil,
            albumTitle: title, albumBody: caption)
    }
}

/// Metadata of an intentionally grouped set of local notebook entries, never a POI name.
struct NotebookCollectionMetadata: Codable, Equatable {
    var createdAt: Date
    var title: String?
}

/// Cached map-only projection. Text editing observes the store separately, so
/// changing a caption need not rebuild the homepage's entire MapContent tree.
struct MapEditablePostMapSnapshot {
    struct Place: Identifiable {
        let id: UUID
        let cover: MapEditablePostRecord
        let count: Int
        let isSelected: Bool
        let latestCreatedAt: Date
        let notebookCoverRecords: [MapEditablePostRecord]
        let notebookCollectionTitle: String?
        let notebookCollectionDate: Date

        /// Artwork follows the first visible folder tile, not the Post the editor resumes.
        /// During a split, show the next tile without mutating the folder or its order.
        func folderFront(omitting id: UUID? = nil) -> MapEditablePostRecord? {
            notebookCoverRecords.first { $0.id != id }
        }
    }

    static let empty = Self(records: [], selectedID: nil)
    static func layoutPreview(_ records: [MapEditablePostRecord]) -> Self {
        Self(records: records, selectedID: nil, includesNotebookCovers: true)
    }
    /// Committed values for every entry, not just a folder's nine cover tiles.
    let records: [MapEditablePostRecord]
    let selectedID: UUID?
    let places: [Place]
    let recordIDs: Set<UUID>
    let suppressedNotebookSourceIDs: Set<UUID>
    let locationIDs: Set<UUID>
    var hasSelection: Bool { places.contains(where: \.isSelected) }

    fileprivate init(records: [MapEditablePostRecord], selectedID: UUID?, preferredRecordIDs: [UUID: UUID] = [:],
                     selectedLocationID: UUID? = nil, suppressedNotebookSourceIDs: Set<UUID> = [],
                     notebookCollections: [UUID: NotebookCollectionMetadata] = [:], includesNotebookCovers: Bool = false,
                     usesPrivatePlaceNames: Bool = false) {
        self.records = records
        self.selectedID = selectedID
        self.suppressedNotebookSourceIDs = suppressedNotebookSourceIDs
        recordIDs = Set(records.map(\.id))
        locationIDs = Set(records.map(\.locationID))
        places = Dictionary(grouping: records, by: \.locationID).compactMap { locationID, records -> Place? in
            let sorted = records.sorted(by: MapEditablePostRecord.folderOrder)
            guard let latest = sorted.first else { return nil }
            let selected = sorted.first { $0.id == selectedID }
            let preferred = sorted.first { $0.id == preferredRecordIDs[locationID] }
            let legacyCover = sorted.first { !$0.photos.isEmpty }
                ?? sorted.first { !$0.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !$0.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                ?? latest
            let collection = notebookCollections[locationID]
            let cover = selected ?? preferred ?? legacyCover
            return Place(id: locationID, cover: cover,
                         count: sorted.count, isSelected: selected != nil || locationID == selectedLocationID,
                         latestCreatedAt: latest.createdAt,
                         // Only the front and its replacement during a lift are displayed.
                         notebookCoverRecords: includesNotebookCovers ? Array(sorted.prefix(2)) : [],
                         notebookCollectionTitle: collection?.title ?? (usesPrivatePlaceNames ? cover.title : nil),
                         notebookCollectionDate: collection?.createdAt ?? latest.createdAt)
        }.sorted {
            if $0.latestCreatedAt != $1.latestCreatedAt { return $0.latestCreatedAt > $1.latestCreatedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}

/// Only successful writes enter the durable order. Picker completions carry the
/// order of the user's original gesture, not the time a file finished copying.
struct MapNotebookWriteHistory {
    private(set) var ids: [UUID] = []
    private var clock: UInt64 = 0
    private var sessionTicks: [UUID: UInt64] = [:]

    init(ids: [UUID] = []) { self.ids = ids }

    mutating func reserveIntent() -> UInt64 {
        clock += 1
        return clock
    }

    mutating func recordWrite(_ id: UUID, intent: UInt64? = nil) {
        let tick = intent ?? reserveIntent()
        guard tick > (sessionTicks[id] ?? 0) else { return }
        sessionTicks[id] = tick
        if tick == clock, ids.first == id { return }
        ids.removeAll { $0 == id }
        let index = ids.firstIndex { (sessionTicks[$0] ?? 0) < tick } ?? ids.endIndex
        ids.insert(id, at: index)
    }

    mutating func forget(_ id: UUID) {
        ids.removeAll { $0 == id }
        sessionTicks[id] = nil
    }
}

@MainActor
final class MapEditablePostMapObservation: ObservableObject {
    @Published private(set) var snapshot = MapEditablePostMapSnapshot.empty

    private struct MarkerKey: Equatable {
        let id: UUID
        let locationID: UUID
        let latitude: Double
        let longitude: Double
        let placeName: String
        let photos: [MapEditablePostPhoto]
        let createdAt: Date
        let audience: MapEditablePostAudience
        let hasAttachedBubble: Bool

        init(_ record: MapEditablePostRecord) {
            id = record.id
            locationID = record.locationID
            latitude = record.latitude
            longitude = record.longitude
            placeName = record.placeName
            photos = record.photos
            createdAt = record.createdAt
            audience = record.audience
            hasAttachedBubble = record.hasAttachedBubble == true
        }
    }

    private var markerKeys: [MarkerKey] = []
    private var displayedNames: [UUID: String] = [:]
    private var preferredKeys: [UUID: UUID] = [:]
    private struct NotebookLabel: Equatable {
        let title: String?
        let caption: String
    }
    private var notebookLabels: [UUID: NotebookLabel] = [:]
    private var collectionKeys: [UUID: NotebookCollectionMetadata] = [:]

    fileprivate func replace(records: [MapEditablePostRecord], selectedID: UUID?,
                             preferredRecordIDs: [UUID: UUID], selectedLocationID: UUID? = nil,
                             showsNotebookLabels: Bool = false, usesPrivatePlaceNames: Bool = false,
                             notebookCollections: [UUID: NotebookCollectionMetadata] = [:],
                             suppressedNotebookSourceIDs: Set<UUID> = [],
                             commitNames: Bool = true) {
        let projected = records.map { record in
            var record = record
            if !commitNames, let previous = displayedNames[record.id] { record.placeName = previous }
            if showsNotebookLabels, !commitNames, let previous = notebookLabels[record.id] {
                record.title = previous.title
                record.caption = previous.caption
            }
            return record.mapPinArtwork(usingPlaceName: usesPrivatePlaceNames)
        }
        let labels: [UUID: NotebookLabel] = showsNotebookLabels
            ? Dictionary(uniqueKeysWithValues: projected.map { ($0.id, .init(title: $0.title, caption: $0.caption)) }) : [:]
        let keys = projected.map(MarkerKey.init)
        guard keys != markerKeys || selectedID != snapshot.selectedID || preferredRecordIDs != preferredKeys
                || labels != notebookLabels || notebookCollections != collectionKeys
                || suppressedNotebookSourceIDs != snapshot.suppressedNotebookSourceIDs else { return }
        markerKeys = keys
        preferredKeys = preferredRecordIDs
        notebookLabels = labels
        collectionKeys = notebookCollections
        displayedNames = Dictionary(uniqueKeysWithValues: projected.map { ($0.id, $0.placeName) })
        snapshot = .init(records: projected, selectedID: selectedID, preferredRecordIDs: preferredRecordIDs,
                         selectedLocationID: selectedLocationID, suppressedNotebookSourceIDs: suppressedNotebookSourceIDs,
                         notebookCollections: notebookCollections, includesNotebookCovers: showsNotebookLabels,
                         usesPrivatePlaceNames: usesPrivatePlaceNames)
    }
}

/// Shared editing mechanics with separate mock and account-scoped real stores.
/// Real edits are private and use their own durable revision-aware sync queue.
@MainActor
final class MapEditablePostPreviewStore: ObservableObject {
    @Published private(set) var records: [MapEditablePostRecord] = []
    @Published var selectedID: UUID? {
        didSet {
            if selectedID != oldValue {
                if let selectedRecord {
                    // Capture how this page was opened. The first keystroke or
                    // imported photo must not turn a compose screen into a delete screen.
                    isComposingNewEntry = startsNewComposition(selectedRecord)
                    rememberPreferred(selectedRecord)
                } else {
                    isComposingNewEntry = false
                }
                publishMapSnapshot()
            }
        }
    }
    private var isComposingNewEntry = false

    private func startsNewComposition(_ record: MapEditablePostRecord) -> Bool {
        isTransientDraft(record.id) || (newLocationIDs.contains(record.locationID)
            && record.placeName.isEmpty && !hasContent(record))
    }

    /// Page appearance is known while the finger is still dragging. Looking
    /// at a neighboring page must not select it, start editing or write a draft.
    func showsComposerLayout(for record: MapEditablePostRecord, editingRecordID: UUID?) -> Bool {
        guard !record.isPlacementOnly else { return false }
        if record.id == editingRecordID { return true }
        if supportsNotebookEditing { return !isNotebookEntry(record) }
        return record.id == selectedID ? isComposingNewEntry : startsNewComposition(record)
    }

    func opensInComposition(_ record: MapEditablePostRecord) -> Bool {
        guard selectedID == record.id, !record.isPlacementOnly else { return false }
        return isComposingNewEntry
    }

    func canFinishComposing(_ record: MapEditablePostRecord) -> Bool {
        selectedID == record.id && !record.isPlacementOnly && record.audience == .privateOnly
            && !startsNewComposition(record) && (!supportsNotebookEditing || isNotebookEntry(record))
    }

    /// Leave the composer, not the Post. A new record stays in composition across
    /// keystrokes/imports until the author explicitly asks to preview it.
    @discardableResult
    func finishComposing(_ id: UUID) -> Bool {
        guard let record = selectedRecord, record.id == id, canFinishComposing(record) else { return false }
        isComposingNewEntry = false
        commitPendingEdits()
        return true
    }

    func showsDeleteInEditor(for record: MapEditablePostRecord) -> Bool {
        selectedID == record.id && !record.isPlacementOnly && record.hasAttachedBubble != true && !isComposingNewEntry
            && !isTransientDraft(record.id) && (!supportsNotebookEditing || isNotebookEntry(record))
    }
    @Published private(set) var importingRecordIDs: Set<UUID> = []
    @Published var importIssue: String?
    private struct SyncProblem {
        let message: String
        /// nil denotes an editor-wide issue (for example, local disk full).
        let recordIDs: Set<UUID>?
    }
    @Published private var syncProblem: SyncProblem?
    private(set) var syncIssue: String? {
        get { syncProblem?.message }
        set { reportSyncIssue(newValue, for: nil) }
    }
    private func reportSyncIssue(_ message: String?, for ids: Set<UUID>?) {
        syncProblem = message.map { SyncProblem(message: $0, recordIDs: ids) }
    }
    func syncIssue(for id: UUID) -> String? {
        guard let problem = syncProblem, problem.recordIDs?.contains(id) != false else { return nil }
        return problem.message
    }
    @Published private var syncingRecordIDs: Set<UUID> = []
    func isSyncing(_ id: UUID) -> Bool { syncingRecordIDs.contains(id) }
    @Published private(set) var isSyncing = false
    @Published private(set) var deletingEntryID: UUID?
    @Published private(set) var changingPublicationID: UUID?
    let mapObservation = MapEditablePostMapObservation()

    // Publication design tryout: a separate, in-memory audience per sample entry.
    // Never change record.audience: that belongs to the archive, pin and sync queue.
    let previewsPublication: Bool
    private struct SamplePublication {
        let audience: MapEditablePostAudience
        let firstPublishedAt: Date
    }
    @Published private var samplePublications: [UUID: SamplePublication] = [:]

    func publicationSampleAudience(for record: MapEditablePostRecord) -> MapEditablePostAudience? {
        guard previewsPublication, productionNamespace == nil, accountID != nil, !record.isPlacementOnly,
              hasContent(record), !isTransientDraft(record.id) else { return nil }
        return samplePublications[record.id]?.audience ?? .privateOnly
    }

    var supportsFriendsPublication: Bool {
        (supportsNotebookEditing && !layoutOnly) || backend?.supportsPostFriendsAudience == true
    }

    /// Opening an existing, already-saved Post may be the first backend action
    /// since launch. Fetch capabilities here too, not only after an edit/upload.
    private var lastPublicationCapabilityProbe: Date?
    func preparePublicationActionsIfNeeded() async {
        guard let backend, backend.isActive else { return }
        guard backend.supportsPostPublication == nil || ((!backend.supportsInlinePostBubbles || !backend.supportsLegacyBubbleEditing) &&
            (lastPublicationCapabilityProbe.map { Date().timeIntervalSince($0) >= 60 } ?? true)) else { return }
        lastPublicationCapabilityProbe = Date()
        let generation = productionGeneration
        _ = try? await backend.preparePrivateMapEditor()
        if productionGeneration == generation, backend.isActive, !Task.isCancelled {
            mergeProductionSnapshot()
            objectWillChange.send()
        }
    }

    func publicationAudience(for record: MapEditablePostRecord) -> MapEditablePostAudience? {
        if productionNamespace == nil {
            if previewsPublication { return publicationSampleAudience(for: record) }
            return supportsNotebookEditing && !layoutOnly && isNotebookEntry(record) ? record.audience : nil
        }
        guard let backend, backend.isActive, productionNamespace == backend.privateMapEditorNamespace,
              !productionLoadFailed, !isTransientDraft(record.id),
              record.hasAttachedBubble != true || canShareOriginalBubble(record) || (record.audience != .privateOnly && backend.supportsBubblePostWithdrawal),
              record.audience != .anonymous,
              record.hasAttachedBubble == true || hasContent(record) || !record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !backend.privateMapEditorDeletedIDs.contains(record.id) else { return nil }
        return record.audience
    }

    func setPostAudience(_ next: MapEditablePostAudience, id: UUID, current: MapEditablePostAudience,
                         fromProfile: Bool, in environment: AppEnvironment) async throws {
        guard accountID == environment.currentUser.id, !isDeletedNotebookEntry(id),
              next == .privateOnly || next == .friends else { throw CancellationError() }
        if environment.backend == nil, !previewsPublication, environment.mapPostNotebook === self {
            let archive = environment.myMapArchive
            if let index = records.firstIndex(where: { $0.id == id }) {
                guard !importingRecordIDs.contains(id), !isTransientDraft(id),
                      fromProfile || (selectedID == id && records[index].isDraft) else { throw CancellationError() }
                if !fromProfile {
                    archive.saveReel(records[index].mapPost(ownerID: environment.currentUser.id), audience: .privateMyMap)
                }
                records[index].audience = next
                records[index].postCompleted = true
                hasPendingSave = true
                commitPendingEdits()
            }
            try environment.myMapArchive.updateDemoPost(id) { post in
                post.visibility = next == .friends ? .friendsOnly : .privateOnly
            }
        } else if !fromProfile, current == .privateOnly, next == .privateOnly {
            guard selectedID == id, let index = records.firstIndex(where: { $0.id == id }),
                  records[index].isDraft, !importingRecordIDs.contains(id),
                  !isTransientDraft(id), !productionLoadFailed else { throw CancellationError() }
            let row = records[index]
            guard !row.isPlacementOnly else { throw CancellationError() }
            if let issue = PrivatePostTextIssue.issue(in: row) { throw issue }
            records[index].postCompleted = true
            hasPendingSave = true
            commitPendingEdits()
            if hasPendingSave {
                records[index] = row
                publishMapSnapshot()
                throw BackendClientError.message(syncIssue ?? "Couldn't save this Post on this phone.")
            }
        } else {
            try await changePublication(to: next, for: id, fromProfile: fromProfile ? current : nil)
        }
    }

    /// No offline audience queue: reconnect/retry requires an explicit tap.
    /// Persist the exact draft first, then change visibility on its existing ID.
    func changePublication(to audience: MapEditablePostAudience, for id: UUID,
                           fromProfile expected: MapEditablePostAudience? = nil) async throws {
        if productionNamespace == nil {
            guard setSampleAudience(audience, for: id) else { throw BackendClientError.message("This Post is not available.") }
            return
        }
        // Profile and home page independently. Acting on a profile Post must
        // not change the home selection, or save whatever is open there.
        func target() -> MapEditablePostRecord? {
            if let expected { return records.first { $0.id == id && $0.audience == expected } }
            return selectedRecord?.id == id ? selectedRecord : nil
        }
        guard let backend, backend.isActive, let tapped = target(),
              let originalAudience = publicationAudience(for: tapped), audience != originalAudience,
              tapped.hasAttachedBubble != true || audience == .privateOnly || canShareOriginalBubble(tapped),
              audience == .privateOnly || audience == .publicAll || (audience == .friends && supportsFriendsPublication),
              changingPublicationID == nil, deletingEntryID == nil, !importingRecordIDs.contains(id)
        else { throw BackendClientError.message("Finish the current edit, then try again.") }
        let generation = productionGeneration
        changingPublicationID = id
        defer { if productionGeneration == generation { changingPublicationID = nil } }
        if audience != .privateOnly, let invalid = PrivatePostTextIssue.issue(in: tapped) { throw invalid }
        if !tapped.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           newLocationIDs.remove(tapped.locationID) != nil {
            hasPendingSave = true
        }
        func checkSession() throws {
            guard !Task.isCancelled, productionGeneration == generation, backend.isActive,
                  target() != nil, changingPublicationID == id else { throw CancellationError() }
        }
        guard !hasPendingSave || persistProductionState() else {
            throw BackendClientError.message(syncIssue ?? "Couldn't save this Post on this phone.")
        }
        if productionQueue.needsSync(tapped) || productionQueue.inFlight?.records.contains(where: { $0.id == id }) == true {
            if let running = syncTask { await running.value; try checkSession() }
            if let current = target(), productionQueue.needsSync(current) {
                // Don't retry another Post's failed request or send a partial folder move.
                guard productionQueue.inFlight?.records.allSatisfy({ $0.id == id }) != false,
                      !productionQueue.pendingWholeGroupRecordIDs.contains(id), productionQueue.conflict == nil else {
                    throw BackendClientError.message(syncIssue(for: id) ?? "Finish syncing the map changes, then try again.")
                }
                startSyncIfNeeded(only: id)
                await syncTask?.value
                try checkSession()
            }
        }
        try checkSession()
        guard let current = target(), let ack = productionQueue.acknowledged[id],
              productionQueue.inFlight?.records.contains(where: { $0.id == id }) != true,
              !productionQueue.needsSync(current), productionQueue.samePublicationContent(tapped, current),
              productionQueue.samePublicationContent(current, ack.record) else {
            throw BackendClientError.message(syncIssue(for: id) ?? "This Post hasn't finished saving. Check it and try again.")
        }
        _ = try await backend.changePostPublication(id: id, expectedRevision: ack.revision, visibility: audience.rawValue)
        guard productionGeneration == generation, backend.isActive else { throw CancellationError() }
        mergeProductionSnapshot()
        guard records.first(where: { $0.id == id })?.audience == audience else {
            throw BackendClientError.message("The audience changed on the server. Reopen this Post to refresh its card.")
        }
        // A withdrawal changes the reader in place without changing selectedID.
        // Start the same authenticated media handoff as opening a private Post,
        // but don't block buttons or dismissal on a photo/video transfer.
        if audience == .privateOnly, selectedID == id { hydrateProductionSelection() }
    }

    /// Only copy authored text back onto the original. The profile row can
    /// have a different pin, folder and thumbnail URLs than the stored Post.
    func saveRevision(_ edit: MapEditablePostRecord, original: MapEditablePostRecord, in environment: AppEnvironment) async throws {
        let unavailable = BackendClientError.message("This Post changed. Reopen it before editing.")
        guard edit.id == original.id, edit.audience == original.audience,
              accountID == environment.currentUser.id, environment.mapPostNotebook === self,
              !isDeletedNotebookEntry(edit.id), changingPublicationID == nil, deletingEntryID == nil,
              !importingRecordIDs.contains(edit.id) else { throw unavailable }
        if let issue = PrivatePostTextIssue.issue(in: edit) { throw issue }
        guard hasContent(edit) || edit.hasAttachedBubble == true else {
            throw BackendClientError.message("Keep a title, text or media in this Post.")
        }
        if environment.backend != nil, edit.audience == .privateOnly, var row = records.first(where: { $0.id == edit.id }),
           !row.isPlacementOnly {
            guard row.title == original.title, row.caption == original.caption,
                  row.photos.map(\.id) == original.photos.map(\.id), row.inlineBubbles == original.inlineBubbles,
                  row.legacyBubbleMemberIDs == original.legacyBubbleMemberIDs else { throw unavailable }
            let existing = Dictionary(uniqueKeysWithValues: row.photos.map { ($0.id, $0) })
            row.photos = edit.photos.map { existing[$0.id] ?? $0 }
            row.legacyBubbleMemberIDs = edit.legacyBubbleMemberIDs
            row.title = edit.title
            row.caption = edit.caption
            row.inlineBubbles = edit.inlineBubbles
            update(row)
            guard let saved = records.first(where: { $0.id == edit.id }),
                  saved.caption == row.caption, saved.inlineBubbles == row.inlineBubbles, saved.photos == row.photos,
                  saved.legacyBubbleMemberIDs == row.legacyBubbleMemberIDs,
                  saved.title == PostCaption.visibleText(row.title) || saved.title == row.title else { throw unavailable }
            commitPendingEdits()
        } else if let backend = environment.backend {
            guard backend.isActive, let current = backend.ownedMemories[edit.id],
                  current.ownerId == accountID, current.visibility == edit.audience.rawValue,
                  current.title == edit.title, edit.photos == original.photos,
                  edit.inlineBubbles == original.inlineBubbles else { throw unavailable }
            _ = try await backend.updateCaption(memoryID: edit.id, caption: edit.caption)
        } else {
            try environment.myMapArchive.updateDemoPost(edit.id) { post in
                if edit.photos != original.photos {
                    post.attachments = edit.mapPost(ownerID: post.userId).attachments
                }
                post.albumTitle = edit.title
                post.albumBody = edit.caption
                post.message = RealPost.readerMessage(title: edit.title, body: edit.caption)
                post.inlineBubbles = edit.inlineBubbles
                post.inlineBubbleBody = edit.inlineBubbles?.isEmpty == false ? edit.caption : nil
            }
        }
    }

    /// A display projection, never an outbox item. The stable ID/media and
    /// original creation date survive both publish and unpublish.
    func publicationSamplePost(for record: MapEditablePostRecord, author: User) -> RealPost? {
        guard let publication = samplePublications[record.id],
              let audience = publicationSampleAudience(for: record),
              audience == .friends || audience == .publicAll else { return nil }
        var post = record.mapPost(ownerID: author.id)
        post.visibility = audience == .friends ? .friendsOnly : .publicAll
        post.publishedAt = publication.firstPublishedAt
        return post
    }

    @discardableResult
    func setSampleAudience(_ audience: MapEditablePostAudience, for id: UUID) -> Bool {
        guard let record = selectedRecord, record.id == id, !importingRecordIDs.contains(id),
              let current = publicationSampleAudience(for: record), current != audience,
              audience == .privateOnly || audience == .friends || audience == .publicAll else { return false }
        samplePublications[id] = .init(audience: audience,
            firstPublishedAt: samplePublications[id]?.firstPublishedAt ?? .now)
        return true
    }

    var supportsNotebookEditing: Bool {
        if layoutOnly { return true }
        if previewsPublication { return accountID != nil && productionNamespace == nil }
#if DEBUG && targetEnvironment(simulator)
        return accountID != nil && productionNamespace == nil
#else
        return false
#endif
    }

    var selectedRecord: MapEditablePostRecord? {
        guard let selectedID else { return nil }
        return records.first { $0.id == selectedID }
    }

    var supportsEntryTitle: Bool { supportsNotebookEditing || productionNamespace != nil }
    func canShareOriginalBubble(_ record: MapEditablePostRecord) -> Bool {
        guard record.legacyBubbleMemberIDs != nil, let backend, backend.isActive,
              productionNamespace == backend.privateMapEditorNamespace, let source = backend.ownedMemories[record.id],
              source.visibility == record.audience.rawValue,
              backend.editableLegacyMemberIDs(in: source) != nil else { return false }
        return true
    }
    var supportsInlinePostBubbles: Bool {
        if let backend { return backend.isActive && backend.supportsInlinePostBubbles }
        return productionNamespace == nil && supportsNotebookEditing
    }

    func hasUnconfirmedChanges(_ record: MapEditablePostRecord) -> Bool {
        productionNamespace != nil && !isTransientDraft(record.id) && isReadyForProductionSync(record)
            && (productionQueue.needsSync(record) || productionQueue.inFlight?.records.contains { $0.id == record.id } == true)
    }

    var recordsAtSelectedPlace: [MapEditablePostRecord] {
        guard let selected = selectedRecord else { return [] }
        return records.filter { $0.locationID == selected.locationID && (layoutOnly || $0.isDraft == selected.isDraft) }.sorted {
            let firstIsDraft = addedDraftIDs.contains($0.id)
            let secondIsDraft = addedDraftIDs.contains($1.id)
            if firstIsDraft != secondIsDraft { return firstIsDraft }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static let samplePhotos: [MapEditablePostPhoto] = [
        "photo-1507525428034-b723cf961d3e",
        "photo-1441974231531-c6227db76b6e",
        "photo-1470770841072-f978cf4d019e",
        "photo-1477959858617-67f85cf4f1df",
        "photo-1469474968028-56623f02e42e",
        "photo-1500530855697-b586d89ba3ee"
    ].enumerated().map { index, path in
        .init(id: UUID(uuidString: String(format: "8FC40000-0000-0000-0000-%012d", index + 1))!,
              url: URL(string: "https://images.unsplash.com/\(path)?auto=format&fit=crop&w=760&q=70")!)
    }

    /// The same checked-in portrait clip used by PreviewData/POI previews.
    /// Resource lookup only: no remote-video fallback or network request.
    static let sampleVideo: MapEditablePostPhoto? = {
        guard let videoURL = bundledVideoURL else { return nil }
        return .init(id: UUID(uuidString: "8FC40000-0000-0000-0000-000000000007")!,
            url: URL(string: "https://images.unsplash.com/photo-1489515217757-5fd1be406fef?auto=format&fit=crop&w=720&h=1280&q=60")!,
            videoURL: videoURL)
    }()

    private static let bundledVideoName = "istockphoto-1467181036-640_adpp_is"
    private static let bundledVideoURL = Bundle.main.url(forResource: bundledVideoName, withExtension: "mp4")
        ?? Bundle.main.url(forResource: bundledVideoName, withExtension: "mp4", subdirectory: "Mock")

    private struct PersistedState: Codable {
        let records: [MapEditablePostRecord]
        let didSeedDemo: Bool
        let preferredRecordIDs: [UUID: UUID]?
        let notebookWriteOrder: [UUID]?
        let deletedNotebookIDs: Set<UUID>?
        let notebookCollections: [UUID: NotebookCollectionMetadata]?
        var preservesSourceAudiences: Bool? = nil
    }

    private let defaults: UserDefaults
    private let privateStorageContainer: URL?
    private let observesConnectivity: Bool
    private(set) var accountID: UUID?
    private var layoutOnly = false
    private func onThisMap(_ record: MapEditablePostRecord) -> Bool {
        layoutOnly || record.isDraft
    }

    /// A disposable workspace for organizing existing Posts. Never configure a
    /// backend or read/write the home notebook's persistence namespace.
    static func layoutSession(owner: UUID, records: [MapEditablePostRecord],
                              names: [UUID: String]) -> MapEditablePostPreviewStore {
        let store = MapEditablePostPreviewStore(observesConnectivity: false)
        store.layoutOnly = true
        store.accountID = owner
        store.records = records
        for (id, members) in Dictionary(grouping: store.records, by: \.locationID) where members.count > 1 {
            var metadata = historicalCollection(members)
            metadata.title = names[id]
            store.notebookCollections[id] = metadata
        }
        store.publishMapSnapshot()
        return store
    }

    static func layoutRecords(_ posts: [RealPost], at location: UUID, owner: UUID) -> [MapEditablePostRecord] {
        posts.filter { $0.userId == owner && isValid($0.center) }.map { post in
            var record = referenceRecord(post, in: location, fallbackName: "")
            record.title = post.albumTitle
            return record
        }
    }
    private var importedLibraryRevision: UUID?
    private var didSeedDemo = false
    private var hasPendingSave = false
    private var newLocationIDs = Set<UUID>()
    private var addedDraftIDs = Set<UUID>()
    private var lastRecordNames: [UUID: String] = [:]
    private var preferredRecordIDs: [UUID: UUID] = [:]
    /// Most recently authored first, independent of browsing/cover preference.
    /// Record identity (not location) makes the order survive splits and merges.
    private var notebookWrites = MapNotebookWriteHistory()
    private var deletedNotebookIDs = Set<UUID>()
    private var notebookCollections: [UUID: NotebookCollectionMetadata] = [:]
    private var importTasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    private let saveRequests = PassthroughSubject<UUID, Never>()
    private var saveSubscription: AnyCancellable?
    private weak var backend: BackendStore?
    private var productionNamespace: String?
    private var productionDirectory: URL?
    private var productionQueue = PrivateMapPostSyncQueue()
    private var productionSubscriptions = Set<AnyCancellable>()
    private var syncTask: Task<Void, Never>?
    private var hydrationTask: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var productionLoadFailed = false
    private var productionGeneration = UUID()

    var productionMediaDirectory: URL? {
        productionDirectory?.appendingPathComponent("Media", isDirectory: true)
    }

    init(defaults: UserDefaults = .standard, privateStorageContainer: URL? = nil,
         observesConnectivity: Bool = true, previewsPublication: Bool = false) {
        self.previewsPublication = previewsPublication
        self.defaults = defaults
        self.privateStorageContainer = privateStorageContainer
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        self.observesConnectivity = observesConnectivity
        // One debounced metadata write after editing quiets down; no polling,
        // media I/O, repeating timer, or task loop is involved.
        saveSubscription = saveRequests
            .debounce(for: .milliseconds(450), scheduler: RunLoop.main)
            .sink { [weak self] requestedAccount in
                guard let self, self.accountID == requestedAccount else { return }
                self.flush()
            }
    }

    func configure(accountID: UUID) {
        guard self.accountID != accountID || productionNamespace != nil else { return }
        stopProductionSession()
        importTasks.values.forEach { $0.task.cancel() }
        importTasks.removeAll()
        importingRecordIDs = []
        importIssue = nil
        // Save the old account under its old key before changing ownership.
        finishEditing()
        self.accountID = accountID
        importedLibraryRevision = nil
        selectedID = nil
        records = []
        didSeedDemo = false
        hasPendingSave = false
        newLocationIDs = []
        addedDraftIDs = []
        lastRecordNames = [:]
        preferredRecordIDs = [:]
        publishMapSnapshot()
        guard let key = persistenceKey, let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        var ids = Set<UUID>()
        records = saved.records.filter {
            Self.isValid($0.coordinate) && ids.insert($0.id).inserted
        }.map { record in
            var record = record
            if saved.preservesSourceAudiences != true { record.audience = .privateOnly }
            record.photos = Self.validPhotos(record.photos, recoverLocalPaths: true)
            return record
        }
        didSeedDemo = saved.didSeedDemo
        preferredRecordIDs = saved.preferredRecordIDs ?? [:]
        if supportsNotebookEditing {
            deletedNotebookIDs = saved.deletedNotebookIDs ?? []
            records.removeAll { deletedNotebookIDs.contains($0.id) }
            let ids = Set(records.map(\.id))
            notebookWrites = .init(ids: (saved.notebookWriteOrder ?? []).filter { ids.contains($0) })
        }
        rememberPlaceNames()
        // Remove only legacy unnamed preview points, never source archive data.
        records = recordsForPersistence
        if supportsNotebookEditing {
            notebookCollections = [:]
            for (id, members) in Dictionary(grouping: records.filter(onThisMap), by: \.locationID) where members.count > 1 {
                notebookCollections[id] = saved.notebookCollections?[id] ?? Self.historicalCollection(members)
            }
        }
        prunePreferredRecords()
        publishMapSnapshot()
        hasPendingSave = true
        flush()
    }

    func openNew(at coordinate: CLLocationCoordinate2D) {
        guard !productionLoadFailed, accountID != nil, Self.isValid(coordinate) else { return }
        finishEditing()
        let record = MapEditablePostRecord(id: UUID(), locationID: UUID(),
            latitude: coordinate.latitude, longitude: coordinate.longitude,
            placeName: "", caption: "", photos: [], audience: .privateOnly, createdAt: .now)
        records.append(record)
        newLocationIDs.insert(record.locationID)
        selectedID = record.id
        scheduleSave()
    }

    struct OwnerProfileSnapshot: Equatable {
        struct Placement: Equatable, Codable {
            let locationID: UUID
            let latitude: Double
            let longitude: Double
        }
        var records: [MapEditablePostRecord] = []
        // Shared originals and Bubble posts may move, but this projection
        // cannot supply their content, audience, or even create a profile row.
        var placements: [UUID: Placement] = [:]
        var suppressedNotebookSourceIDs: Set<UUID> = []
    }
    private let savedOwnerArchive = CurrentValueSubject<OwnerProfileSnapshot, Never>(.init())

    /// Autosave persists drafts, but only completed Posts belong in MyMap.
    private func publishSavedOwnerArchive(_ saved: [MapEditablePostRecord]) {
        let settled = saved.filter { record in
            !record.isDraft && !record.isPlacementOnly && !isTransientDraft(record.id) && (hasContent(record) || notebookWrites.ids.contains(record.id)
                || (!newLocationIDs.contains(record.locationID)
                    && !record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        let placements = saved.reduce(into: [UUID: OwnerProfileSnapshot.Placement]()) { result, record in
            if !record.isDraft && record.isPlacementOnly {
                result[record.id] = .init(locationID: record.locationID, latitude: record.latitude,
                                          longitude: record.longitude)
            }
        }
        let snapshot = OwnerProfileSnapshot(records: settled, placements: placements,
            suppressedNotebookSourceIDs: supportsNotebookEditing ? deletedNotebookIDs : [])
        if snapshot != savedOwnerArchive.value { savedOwnerArchive.send(snapshot) }
    }

    /// The profile reads committed pin content, not in-flight keystrokes or a
    /// previous account's cache. Loading it first also works offline when the
    /// owner hasn't opened the home map in this session.
    func ownerProfileSnapshots(in environment: AppEnvironment) -> AnyPublisher<OwnerProfileSnapshot, Never> {
        let owner = environment.myMapArchive.currentUserID
        guard environment.currentUser.id == owner else { return Just(.init()).eraseToAnyPublisher() }
        if let connected = environment.backend {
            guard connected.isActive else { return Just(.init()).eraseToAnyPublisher() }
            if backend !== connected || productionNamespace != connected.privateMapEditorNamespace {
                configure(backend: connected)
            }
        } else {
            configure(accountID: owner)
        }
        return savedOwnerArchive.map { [weak self, weak environment] snapshot -> OwnerProfileSnapshot in
            guard let self, let environment, accountID == owner, environment.currentUser.id == owner,
                  !productionLoadFailed, backend === environment.backend, backend?.isActive != false
            else { return .init() }
            return snapshot
        }.removeDuplicates().eraseToAnyPublisher()
    }

    /// A list picks an entry, not a location's newest record or remembered
    /// cover. Never turn a public Post, Bubble or a queued publication into a
    /// writable private notebook copy just because it appears in Me.
    @discardableResult
    func openProfilePost(_ post: RealPost, environment: AppEnvironment) -> Bool {
        let owner = environment.currentUser.id
        guard post.userId == owner,
              environment.myMapArchive.currentUserID == owner else { return false }
        if let connected = environment.backend {
            guard connected.isActive, connected.user.id == owner else { return false }
            configure(backend: connected)
            guard !productionLoadFailed, productionNamespace == connected.privateMapEditorNamespace,
                  !connected.organizerMapUnavailableIDs.contains(post.id) else { return false }
            if post.visibility != .privateOnly || post.capsuleId != nil {
                guard let source = connected.ownedMemories[post.id],
                      source.id == post.id, source.ownerId == owner, source.owner.id == owner,
                      source.kind == "reel", source.cluster?.id == post.capsuleId,
                      source.editRevision != nil || connected.supportsPostPublication == true,
                      source.visibility == MapEditablePostAudience(post.visibility).rawValue,
                      source.visibility == "public" || source.visibility == "friends" || source.cluster != nil,
                      let row = records.first(where: { $0.id == post.id }), row.isPlacementOnly || canShareOriginalBubble(row),
                      row.audience == MapEditablePostAudience(post.visibility)
                else { return false }
                select(row.id)
                return selectedID == row.id
            }
            guard !connected.privateMapEditorUnavailableIDs.contains(post.id) else { return false }
            // Only an actual editor row is writable: a server-authorized
            // record or an already-durable, locally authored private entry.
            // Never create one from a list projection in a live account.
        } else {
            guard post.visibility == .privateOnly, post.capsuleId == nil else { return false }
            configure(accountID: owner)
            guard !isDeletedNotebookEntry(post.id) else { return false }
            let archive = environment.myMapArchive.privateSnapshots.value.reels
            if let source = archive.first(where: { $0.id == post.id }) {
                guard source.userId == owner, source.visibility == .privateOnly, source.capsuleId == nil
                else { return false }
                // Filtering the profile to one search result must not create a
                // different legacy place ID or hide another private sibling.
                let authorized = archive.filter {
                    $0.userId == owner && $0.visibility == .privateOnly && $0.capsuleId == nil
                }
                let choices = MapTalkPostLocationLibrary(ownPosts: authorized, visitedPlaces: [],
                                                         currentUserID: owner).choices
                guard let choice = choices.first(where: { $0.previousPosts.contains { $0.id == post.id } }),
                      importHistory(choice) != nil else { return false }
            }
        }
        guard let record = records.first(where: { $0.id == post.id }), !record.isPlacementOnly,
              !isTransientDraft(post.id) else { return false }
        select(post.id)
        return selectedID == post.id
    }

    /// Read the original from this owner's archive; local organization changes only
    /// where it is shown, never its media, publication date, interactions or audience.
    func publishedOrganizerPost(_ id: UUID, in environment: AppEnvironment) -> RealPost? {
        guard let owner = accountID, owner == environment.currentUser.id,
              environment.myMapArchive.currentUserID == owner,
              let record = records.first(where: { $0.id == id }), record.isPlacementOnly else { return nil }
        let original: RealPost?
        if let connected = environment.backend {
            guard connected === backend, connected.isActive, productionNamespace == connected.privateMapEditorNamespace,
                  !connected.privateMapEditorDeletedIDs.contains(id) else { return nil }
            original = connected.cachedSnapshot(for: [id]).reels.first
        } else {
            guard productionNamespace == nil else { return nil }
            original = environment.myMapArchive.privateSnapshots.value.reels.first { $0.id == id }
        }
        guard var post = original, post.userId == owner else { return nil }
        post.center = record.coordinate
        post.locationID = record.locationID
        return post
    }

    /// Older simulator builds imported the user's demo originals as private copies.
    /// Restore their provenance from the actual owner archive without undoing a single move.
    func reconcileImportedOrganizerSources(_ posts: [RealPost]) {
        guard productionNamespace == nil, let accountID, !records.isEmpty else { return }
        let originals = Dictionary(posts.filter { $0.userId == accountID }.map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
        var updated = records, changed = false
        for i in updated.indices {
            guard let original = originals[updated[i].id] else { continue }
            let audience = MapEditablePostAudience(original.visibility)
            let bubble: Bool? = original.capsuleId == nil ? nil : true
            guard updated[i].audience != audience || updated[i].hasAttachedBubble != bubble else { continue }
            updated[i].audience = audience
            updated[i].hasAttachedBubble = bubble
            changed = true
        }
        guard changed else { return }
        records = updated
        publishMapSnapshot()
        hasPendingSave = true
        flush()
    }

    /// Import each mock archive revision once, as a batch. Previously, a private pin
    /// at the same location could mask a not-yet-imported published sibling.
    func reconcileOrganizerLibrary(_ library: MapTalkPostLocationLibrary) {
        guard productionNamespace == nil, let accountID, importedLibraryRevision != library.revision else { return }
        importedLibraryRevision = library.revision
        let originals = library.choices.flatMap(\.previousPosts)
        reconcileImportedOrganizerSources(originals)
        var known = Set(records.map(\.id))
        var additions: [MapEditablePostRecord] = []
        for choice in library.choices {
            for source in choice.previousPosts where source.userId == accountID && Self.isValid(source.center)
                && !isDeletedNotebookEntry(source.id) && known.insert(source.id).inserted {
                additions.append(Self.referenceRecord(source, in: choice.selection.locationID ?? source.locationID ?? source.id,
                                                      fallbackName: choice.selection.title))
            }
        }
        guard !additions.isEmpty else { return }
        records.append(contentsOf: additions)
        for location in Set(additions.map(\.locationID)) { refreshNotebookCollection(location, historical: true) }
        rememberPlaceNames()
        publishMapSnapshot()
        hasPendingSave = true
        flush()
    }

    private static func referenceRecord(_ post: RealPost, in locationID: UUID, fallbackName: String) -> MapEditablePostRecord {
        .init(id: post.id, locationID: locationID, latitude: post.center.latitude, longitude: post.center.longitude,
              placeName: post.locationName ?? fallbackName, caption: post.inlineBubbleBody ?? post.message ?? "", photos: importedPhotos(post),
              audience: .init(post.visibility), createdAt: post.activityDate,
              hasAttachedBubble: post.capsuleId == nil ? nil : true, inlineBubbles: post.inlineBubbles)
    }

    /// Copy owned history into this isolated preview without opening an editor.
    /// Source IDs remain stable and existing local edits/moves always win.
    @discardableResult
    func importHistory(_ history: MapTalkPostLocationChoice) -> UUID? {
        guard let accountID else { return nil }
        if productionNamespace != nil {
            // Public history and the publication outbox are never copied into
            // an editable private record. Only the authoritative bridge imports.
            mergeProductionSnapshot()
            return history.previousPosts.first(where: { source in
                source.userId == accountID && records.contains(where: { $0.id == source.id })
            })?.id
        }
        var sourceIDs = Set<UUID>()
        let originals = history.previousPosts.filter {
            $0.userId == accountID && Self.isValid($0.center) && !isDeletedNotebookEntry($0.id)
        }.sorted {
            if $0.activityDate != $1.activityDate { return $0.activityDate > $1.activityDate }
            return $0.id.uuidString < $1.id.uuidString
        }.filter { sourceIDs.insert($0.id).inserted }
        guard let newest = originals.first else { return nil }
        let existingIDs = Set(records.map(\.id))
        let locationID = history.selection.locationID
            ?? records.first(where: { $0.id == newest.id })?.locationID
            ?? newest.locationID ?? newest.id
        let additions = originals.filter { !existingIDs.contains($0.id) }.map { post in
            Self.referenceRecord(post, in: locationID, fallbackName: history.selection.title)
        }
        // Source IDs identify only these local copies. Reopening history never
        // duplicates them or overwrites edits with the original archive value.
        if !additions.isEmpty {
            records.append(contentsOf: additions)
            refreshNotebookCollection(locationID, historical: true)
            rememberPlaceNames()
            hasPendingSave = true
            publishMapSnapshot()
            flush()
        }
        return newest.id
    }

    /// Map entry always starts at the newest actual Post, independently of the
    /// marker's remembered cover or a prepared, empty editor page.
    func openLatestRecordAtPlace(containing id: UUID) {
        guard let locationID = records.first(where: { $0.id == id })?.locationID,
              let latest = records.filter({ $0.locationID == locationID && onThisMap($0) && !isTransientDraft($0.id) })
                .sorted(by: {
                    if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                    return $0.id.uuidString < $1.id.uuidString
                }).first else { return }
        select(latest.id)
    }

    /// Ordinary notebook-pin entry is a writing bookmark, not a browsing bookmark.
    /// Prefer meaningful content over a legacy name-only placeholder when no write is known.
    func openNotebookAtPlace(containing id: UUID) {
        guard supportsNotebookEditing else { openLatestRecordAtPlace(containing: id); return }
        guard let location = records.first(where: { $0.id == id })?.locationID else { return }
        let entries = records.filter { $0.locationID == location && onThisMap($0) && !isTransientDraft($0.id) }
        let ids = Set(entries.map(\.id))
        if let written = notebookWrites.ids.first(where: { ids.contains($0) }) { select(written); return }
        let latestFirst = entries.sorted {
            $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id.uuidString < $1.id.uuidString
        }
        if let chosen = latestFirst.first(where: hasContent) ?? latestFirst.first { select(chosen.id) }
    }

    func isDeletedNotebookEntry(_ id: UUID) -> Bool {
        supportsNotebookEditing && deletedNotebookIDs.contains(id)
    }

    func isNotebookEntry(_ id: UUID) -> Bool {
        records.first(where: { $0.id == id }).map(isNotebookEntry) ?? false
    }

    func isNotebookEntry(_ record: MapEditablePostRecord) -> Bool {
        guard supportsNotebookEditing, !isTransientDraft(record.id) else { return false }
        return layoutOnly || record.isPlacementOnly || hasContent(record) || notebookWrites.ids.contains(record.id)
            || !record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func availableNotebookDraft(in siblings: [MapEditablePostRecord]) -> MapEditablePostRecord? {
        siblings.first { !importingRecordIDs.contains($0.id) && !isNotebookEntry($0) }
    }

    /// Reserve the leading swipe destination, without opening it or touching the
    /// pin's cover or resume bookmark. An empty page awaiting a picker is occupied.
    @discardableResult
    func ensureLeadingNotebookDraft() -> UUID? {
        guard !layoutOnly, supportsNotebookEditing, let selected = selectedRecord else { return nil }
        return availableNotebookDraft(in: recordsAtSelectedPlace)?.id ?? appendDraft(at: selected)
    }

    func notebookPagerRecords(allowsAdding: Bool) -> [MapEditablePostRecord] {
        guard supportsNotebookEditing else { return [] }
        let siblings = recordsAtSelectedPlace
        guard allowsAdding else { return siblings.filter(isNotebookEntry) }
        // A failed import may leave its previously reserved target empty. Never
        // expose a second blank beside the + slot; it is discarded on close.
        let leading = availableNotebookDraft(in: siblings)
        let entries = siblings.filter { isNotebookEntry($0) || importingRecordIDs.contains($0.id) }
        return leading.map { [$0] + entries } ?? entries
    }

    func canRenameNotebookCollection(_ locationID: UUID) -> Bool {
        if supportsNotebookEditing { return notebookCollections[locationID] != nil }
        guard let backend, backend.isActive, !productionLoadFailed, deletingEntryID == nil,
              accountID == backend.user.id, productionNamespace == backend.privateMapEditorNamespace
        else { return false }
        return hasCollectionMembers(locationID)
    }

    private func hasCollectionMembers(_ locationID: UUID) -> Bool {
        records.lazy.filter { $0.locationID == locationID && self.onThisMap($0) && !self.isTransientDraft($0.id) }.prefix(2).count == 2
    }

    /// A blank name restores the existing display fallback; never rewrite any member.
    @discardableResult
    func renameNotebookCollection(_ locationID: UUID, to title: String) -> Bool {
        guard canRenameNotebookCollection(locationID) else { return false }
        let clean = title.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let next = clean.isEmpty ? nil : clean
        let previous = notebookCollections[locationID]
        guard previous?.title != next else { return true }
        if productionNamespace != nil {
            guard let place = mapObservation.snapshot.places.first(where: { $0.id == locationID }) else { return false }
            notebookCollections[locationID] = next.map { .init(createdAt: place.notebookCollectionDate, title: $0) }
            // Persist only an owner-local label change. Never start a network
            // mutation or consume a separately scheduled content-edit flush.
            let pendingEdits = hasPendingSave
            guard persistProductionState() else {
                notebookCollections[locationID] = previous
                return false
            }
            hasPendingSave = pendingEdits
            publishMapSnapshot()
            return true
        }
        guard var collection = previous else { return false }
        collection.title = next
        notebookCollections[locationID] = collection
        hasPendingSave = true
        publishMapSnapshot()
        flush()
        return true
    }

    /// For legacy groups the second oldest entry is the earliest known evidence of a group.
    /// Newly made groups instead get the time of the grouping action.
    private static func historicalCollection(_ members: [MapEditablePostRecord]) -> NotebookCollectionMetadata {
        let dates = members.map(\.createdAt).sorted()
        return .init(createdAt: dates.count > 1 ? dates[1] : dates.first ?? .now)
    }

    /// Membership-only update. Never traversed while typing, paging, or moving the map camera.
    private func refreshNotebookCollection(_ locationID: UUID, historical: Bool = false) {
        if productionNamespace != nil {
            if notebookCollections[locationID] != nil, !hasCollectionMembers(locationID) {
                notebookCollections[locationID] = nil
            }
            return
        }
        guard supportsNotebookEditing else { return }
        let members = records.filter { $0.locationID == locationID && onThisMap($0) && isNotebookEntry($0) }
        if members.count < 2 {
            notebookCollections[locationID] = nil
        } else if notebookCollections[locationID] == nil {
            notebookCollections[locationID] = historical ? Self.historicalCollection(members) : .init(createdAt: .now)
        }
    }

    /// A local copy only; never remove source history, shared media files or a server record.
    /// An active picker transfer must finish before its own target can be removed.
    @discardableResult
    func deleteNotebookEntry(_ id: UUID) -> Bool {
        guard let record = records.first(where: { $0.id == id }), !record.isPlacementOnly,
              isNotebookEntry(record), !importingRecordIDs.contains(id) else { return false }
        return removeNotebookRecord(record)
    }

    @discardableResult
    private func removeNotebookRecord(_ record: MapEditablePostRecord) -> Bool {
        let id = record.id
        let siblings = records.filter {
            $0.locationID == record.locationID && (layoutOnly || $0.isDraft == record.isDraft)
                && (!isTransientDraft($0.id) || importingRecordIDs.contains($0.id))
        }.sorted(by: MapEditablePostRecord.folderOrder)
        guard let index = siblings.firstIndex(where: { $0.id == id }) else { return false }
        let replacement = siblings.dropFirst(index + 1).first ?? siblings.prefix(index).last
        let removedIDs: Set<UUID> = replacement != nil ? [id] : Set(records.filter {
            $0.locationID == record.locationID && ($0.id == id || (record.isDraft && isTransientDraft($0.id)))
        }.map(\.id))
        deletedNotebookIDs.insert(id)
        notebookWrites.forget(id)
        records.removeAll { removedIDs.contains($0.id) }
        addedDraftIDs.subtract(removedIDs)
        refreshNotebookCollection(record.locationID)
        newLocationIDs.formIntersection(records.map(\.locationID))
        prunePreferredRecords()
        if let selectedID, removedIDs.contains(selectedID) { self.selectedID = replacement?.id }
        publishMapSnapshot()
        hasPendingSave = true
        flush()
        return true
    }

    /// The layout is disposable. Forget a placement only after its original was deleted.
    func forgetDeletedPlacement(_ id: UUID) {
        guard layoutOnly, let record = records.first(where: { $0.id == id }) else { return }
        removeNotebookRecord(record)
    }

    /// Both maps confirm one owned original, never a location or a Bubble member.
    func deleteMapOriginal(_ target: MapEditablePostRecord, owner: UUID) async throws {
        let id = target.id
        let unavailable = BackendClientError.message("This Post changed. Reopen it before deleting.")
        guard !layoutOnly, owner == accountID, deletingEntryID == nil,
              changingPublicationID != id, !importingRecordIDs.contains(id) else { throw unavailable }
        let record = records.first { $0.id == id }
        if supportsNotebookEditing {
            // Some demo profile originals have not been imported onto the home map.
            if let record {
                guard removeNotebookRecord(record) else { throw unavailable }
            } else {
                deletedNotebookIDs.insert(id)
                hasPendingSave = true
                flush()
            }
            return
        }
        guard let record, record.audience == target.audience,
              (record.hasAttachedBubble == true) == (target.hasAttachedBubble == true),
              let backend, backend.isActive, backend.user.id == owner, !productionLoadFailed,
              productionNamespace == backend.privateMapEditorNamespace else { throw unavailable }
        if record.audience == .privateOnly && record.hasAttachedBubble != true {
            try await deleteEntry(id)
            return
        }
        guard let original = backend.ownedMemories[id], original.kind == "reel",
              original.ownerId == owner, original.owner.id == owner,
              original.visibility == record.audience.rawValue,
              (original.cluster != nil) == (record.hasAttachedBubble == true),
              !backend.organizerMapUnavailableIDs.contains(id),
              productionQueue.acknowledged[id] != nil else { throw unavailable }
        try await deleteSyncedEntry(record, backend: backend)
    }

    func canDeleteEntry(_ id: UUID) -> Bool {
        guard deletingEntryID == nil, changingPublicationID != id, !importingRecordIDs.contains(id),
              let entry = records.first(where: { $0.id == id }), !entry.isPlacementOnly, entry.hasAttachedBubble != true else { return false }
        if supportsNotebookEditing { return isNotebookEntry(id) }
        guard let backend, backend.isActive, !productionLoadFailed,
              productionNamespace == backend.privateMapEditorNamespace,
              let record = records.first(where: { $0.id == id }), record.audience == .privateOnly,
              isMovablePost(record) else { return false }
        return !backend.privateMapEditorUnavailableIDs.contains(id) || backend.privateMapEditorDeletedIDs.contains(id)
    }

    /// The UI confirms a stable Post ID, not a folder or the currently selected page.
    func deleteEntry(_ id: UUID) async throws {
        guard canDeleteEntry(id), let record = records.first(where: { $0.id == id }) else {
            throw BackendClientError.message("This Post isn't available to delete right now.")
        }
        if supportsNotebookEditing {
            guard deleteNotebookEntry(id) else { throw BackendClientError.message("The entry couldn't be deleted.") }
            return
        }
        guard let backend else { throw CancellationError() }
        try await deleteSyncedEntry(record, backend: backend)
    }

    private func deleteSyncedEntry(_ record: MapEditablePostRecord, backend: BackendStore) async throws {
        let id = record.id
        let includesTarget: (PrivateMapPostSyncQueue.Mutation) -> Bool = { mutation in
            mutation.records.contains { $0.id == id } || mutation.expectedSourceGroups.contains { $0.postIds.contains(id) }
        }
        // A frozen request may already have committed. Never edit or out-race it,
        // or treat an uncertain create as a local-only draft. Unfrozen whole-
        // folder IDs, though, are just desired positions: after a confirmed
        // deletion the next save builds its source-group CAS from the survivors.
        guard !(productionQueue.inFlight.map(includesTarget) ?? false),
              productionQueue.acknowledged[id] != nil || !productionQueue.recoveredMutations.contains(where: includesTarget)
        else { throw BackendClientError.message("Finish syncing the pending map edits before deleting this Post.") }

        let generation = productionGeneration
        deletingEntryID = id
        defer {
            if productionGeneration == generation {
                deletingEntryID = nil
                startSyncIfNeeded()
            }
        }
        if record.isPublishedMapReference || record.hasAttachedBubble == true {
            try await backend.deletePost(memoryID: id)
        } else if let acknowledged = productionQueue.acknowledged[id], !backend.privateMapEditorDeletedIDs.contains(id) {
            // An offline sibling may reference a cached image that is not in
            // BackendStore's acknowledged archive yet.
            let otherRecords = records + (productionQueue.inFlight?.records ?? [])
                + productionQueue.recoveredMutations.flatMap(\.records)
            let sharedMedia = Set(otherRecords.filter { $0.id != id }.flatMap(\.photos).map {
                productionQueue.uploadedMedia[$0.id]?.id ?? $0.id
            })
            try await backend.deletePrivateMapPost(id: id, revision: acknowledged.revision, preservingMedia: sharedMedia)
        }
        guard productionGeneration == generation, backend.isActive else { throw CancellationError() }
        let siblings = records.filter { $0.locationID == record.locationID && $0.id != id && $0.isDraft == record.isDraft }
        let remaining = siblings.filter { !isTransientDraft($0.id) || importingRecordIDs.contains($0.id) }
        let removedIDs: Set<UUID> = remaining.isEmpty ? Set(siblings.map(\.id)).union([id]) : [id]
        // Commit the projected editor snapshot before changing selection or dismissing.
        // This is also the sole write needed to delete a genuinely never-sent draft offline.
        guard persistProductionState(removing: removedIDs) else {
            throw BackendClientError.message("Couldn't update this phone's map. Free some space and retry.")
        }
        for removed in removedIDs { productionQueue.acknowledged.removeValue(forKey: removed) }
        productionQueue.pendingWholeGroupRecordIDs.subtract(removedIDs)
        records.removeAll { removedIDs.contains($0.id) }
        addedDraftIDs.subtract(removedIDs)
        newLocationIDs.formIntersection(records.map(\.locationID))
        lastRecordNames = lastRecordNames.filter { !removedIDs.contains($0.key) }
        prunePreferredRecords()
        if let selectedID, removedIDs.contains(selectedID) {
            self.selectedID = remaining.sorted {
                $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id.uuidString < $1.id.uuidString
            }.first?.id
        }
        publishMapSnapshot()
    }

    func select(_ id: UUID) {
        guard id != selectedID, let target = records.first(where: { $0.id == id }) else { return }
        if target.locationID == selectedRecord?.locationID {
            // Native paging retains offscreen page identities until this place
            // is closed. A detent change never finishes the editing session.
            rememberPlaceNames()
            selectedID = id
            flush()
            hydrateProductionSelection()
            return
        }
        finishEditing()
        guard records.contains(where: { $0.id == id }) else { return }
        selectedID = id
        hydrateProductionSelection()
    }

    func update(_ record: MapEditablePostRecord) {
        update(record, pickerIntent: nil)
    }

    private func update(_ record: MapEditablePostRecord, pickerIntent: UInt64?) {
        guard deletingEntryID != record.id, changingPublicationID != record.id, !productionLoadFailed, accountID != nil, let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        let original = records[index]
        guard !original.isPlacementOnly else { return }
        if original.hasAttachedBubble == true {
            guard canShareOriginalBubble(original), let members = record.legacyBubbleMemberIDs,
                  members.count <= 50, Set(members).count == members.count, !members.contains(record.id),
                  record.inlineBubbles == original.inlineBubbles else { return }
        } else if record.legacyBubbleMemberIDs != nil { return }
        if !supportsInlinePostBubbles, original.inlineBubbles?.isEmpty == false,
           (record.caption != original.caption || record.inlineBubbles != original.inlineBubbles) {
            reportSyncIssue("Reconnect to a server that supports Bubbles to edit this body.", for: [record.id])
            return
        }
        var edited = record
        // Inline text/media/audience edits do not move or reidentify a place.
        // Root owns the eligibility decision when a new location is opened.
        edited.locationID = original.locationID
        edited.latitude = original.latitude
        edited.longitude = original.longitude
        edited.createdAt = original.createdAt
        edited.postCompleted = original.postCompleted
        edited.audience = .privateOnly
        edited.hasAttachedBubble = original.hasAttachedBubble
        edited.photos = Self.validPhotos(edited.photos)
        if !supportsEntryTitle || edited.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            edited.title = nil
        }
        if supportsNotebookEditing,
           edited.title != original.title || edited.caption != original.caption || edited.photos != original.photos || edited.inlineBubbles != original.inlineBubbles || edited.legacyBubbleMemberIDs != original.legacyBubbleMemberIDs,
           hasContent(edited) || isNotebookEntry(original) {
            notebookWrites.recordWrite(edited.id, intent: pickerIntent)
        }
        if productionNamespace != nil {
            // Title stays on this entry. The shared coordinate and its legacy
            // geographic label are unaffected by writing or renaming.
            records[index] = edited
        } else {
            records = records.map { sibling in
                if sibling.id == edited.id { return edited }
                guard !sibling.isPlacementOnly, sibling.isDraft == original.isDraft, edited.placeName != original.placeName,
                      sibling.locationID == original.locationID else { return sibling }
                var sibling = sibling
                sibling.placeName = edited.placeName
                return sibling
            }
        }
        let hasPrivateTitle = productionNamespace != nil
            && !edited.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let committedDraft = (hasContent(edited) || hasPrivateTitle) && addedDraftIDs.remove(edited.id) != nil
        if committedDraft { refreshNotebookCollection(edited.locationID) }
        if committedDraft, selectedID == edited.id || selectedID == nil {
            rememberPreferred(edited)
        }
        if edited.photos != original.photos {
            publishMapSnapshot(commitNames: false)
            hasPendingSave = true
            flush()
        } else {
            if committedDraft { publishMapSnapshot(commitNames: false) }
            scheduleSave()
        }
    }

    /// Move only this mock Post. A name describes the Post, not a reverse-
    /// geocoded replacement, and publication time never changes with position.
    func movePost(_ recordID: UUID, to coordinate: CLLocationCoordinate2D,
                  joining targetLocationID: UUID? = nil) {
        guard deletingEntryID == nil, changingPublicationID == nil, !productionLoadFailed, accountID != nil, Self.isValid(coordinate),
              let source = records.first(where: { $0.id == recordID }), onThisMap(source), isMovablePost(source) else { return }
        let sourceCount = records.filter { $0.locationID == source.locationID && isMovablePost($0) }.count
        let destination: CLLocationCoordinate2D
        let destinationID: UUID
        if let targetLocationID {
            let targets = records.filter { $0.locationID == targetLocationID && onThisMap($0) && isMovablePost($0) }
            let coverID = mapObservation.snapshot.places.first(where: { $0.id == targetLocationID })?.cover.id
            guard let target = targets.first(where: { $0.id == coverID }) ?? targets.first,
                  Self.isValid(target.coordinate) else { return }
            destination = target.coordinate
            destinationID = targetLocationID
        } else {
            guard source.latitude != coordinate.latitude || source.longitude != coordinate.longitude else { return }
            destination = coordinate
            destinationID = sourceCount > 1 ? UUID() : source.locationID
        }
        guard source.locationID != destinationID || source.latitude != destination.latitude
            || source.longitude != destination.longitude else { return }

        var moved = source
        moved.locationID = destinationID
        moved.latitude = destination.latitude
        moved.longitude = destination.longitude
        let removedDraftIDs = Set(records.filter {
            sourceCount == 1 && destinationID != source.locationID
                && $0.locationID == source.locationID && isTransientDraft($0.id)
                && !importingRecordIDs.contains($0.id)
        }.map(\.id))
        records = records.compactMap { record in
            if record.id == recordID { return moved }
            if removedDraftIDs.contains(record.id) { return nil }
            // A singleton keeps its place identity on empty-map moves, so its
            // prepared page follows. Split groups keep their old draft/pin.
            if sourceCount == 1, destinationID == source.locationID,
               record.locationID == source.locationID, isTransientDraft(record.id) {
                var draft = record
                draft.latitude = destination.latitude
                draft.longitude = destination.longitude
                return draft
            }
            return record
        }
        addedDraftIDs.subtract(removedDraftIDs)
        if destinationID != source.locationID {
            refreshNotebookCollection(source.locationID)
            refreshNotebookCollection(destinationID)
        }
        if let selectedID, removedDraftIDs.contains(selectedID) { self.selectedID = nil }
        newLocationIDs.formIntersection(records.map(\.locationID))
        rememberPlaceNames()
        prunePreferredRecords()
        preferredRecordIDs[destinationID] = recordID
        publishMapSnapshot()
        hasPendingSave = true
        flush()
    }

    /// The map pin represents this entire place. Move its records together;
    /// imports keep their stable record IDs and finish at the new location.
    func movePlace(_ locationID: UUID, to coordinate: CLLocationCoordinate2D,
                   joining targetLocationID: UUID? = nil) {
        guard deletingEntryID == nil, changingPublicationID == nil, !productionLoadFailed, accountID != nil, Self.isValid(coordinate), targetLocationID != locationID else { return }
        let siblings = records.filter { $0.locationID == locationID }
        let sourceRecords = siblings.filter(onThisMap)
        guard sourceRecords.contains(where: isMovablePost) else { return }
        // Moving only the drafts out of a mixed place is a split, not a move
        // of the original place. Its completed Posts keep their identity.
        let split = sourceRecords.count != siblings.count
        let destinationID = targetLocationID ?? (split ? UUID() : locationID)
        let destination: CLLocationCoordinate2D
        let targetCoverID: UUID?
        if let targetLocationID {
            let targets = records.filter { $0.locationID == targetLocationID && onThisMap($0) && isMovablePost($0) }
            let coverID = mapObservation.snapshot.places.first(where: { $0.id == targetLocationID })?.cover.id
            guard let target = targets.first(where: { $0.id == coverID }) ?? targets.first,
                  Self.isValid(target.coordinate) else { return }
            destination = target.coordinate
            targetCoverID = target.id
        } else {
            destination = coordinate
            targetCoverID = preferredRecordIDs[locationID]
        }
        guard destinationID != locationID || sourceRecords.contains(where: {
            $0.latitude != destination.latitude || $0.longitude != destination.longitude
        }) else { return }
        if productionNamespace != nil, !split {
            productionQueue.pendingWholeGroupRecordIDs.formUnion(sourceRecords.filter { !isTransientDraft($0.id) }.map(\.id))
        }

        var movedRecords = records.map { record in
            guard record.locationID == locationID, onThisMap(record) else { return record }
            var moved = record
            moved.locationID = destinationID
            moved.latitude = destination.latitude
            moved.longitude = destination.longitude
            return moved
        }
        let disposableDrafts = movedRecords.filter {
            $0.locationID == destinationID && isTransientDraft($0.id)
                && !hasContent($0) && !importingRecordIDs.contains($0.id)
        }
        let retainedDraftID = disposableDrafts.first(where: { $0.id == selectedID })?.id
            ?? disposableDrafts.first(where: { draft in
                records.contains { $0.id == draft.id && $0.locationID == destinationID }
            })?.id
            ?? disposableDrafts.first?.id
        let removedDraftIDs = Set(disposableDrafts.filter { $0.id != retainedDraftID }.map(\.id))
        movedRecords.removeAll { removedDraftIDs.contains($0.id) }
        // Pending import pages are not disposable, even when both groups have
        // one. Never discard accepted media transfers to simplify the pager.
        addedDraftIDs.subtract(removedDraftIDs)
        records = movedRecords
        if (supportsNotebookEditing || productionNamespace != nil), destinationID != locationID {
            // Whole group onto a singleton preserves its name/date. Onto another
            // group, even one using a fallback, keep the destination identity.
            if notebookCollections[destinationID] == nil,
               (mapObservation.snapshot.places.first { $0.id == destinationID }?.count ?? 0) < 2 {
                notebookCollections[destinationID] = notebookCollections[locationID]
            }
            refreshNotebookCollection(locationID)
            refreshNotebookCollection(destinationID)
        }
        newLocationIDs.formIntersection(records.map(\.locationID))
        rememberPlaceNames()
        prunePreferredRecords()
        if let selected = selectedRecord, selected.locationID == destinationID, isMovablePost(selected) {
            preferredRecordIDs[destinationID] = selected.id
        } else if let targetCoverID {
            preferredRecordIDs[destinationID] = targetCoverID
        }
        publishMapSnapshot()
        hasPendingSave = true
        flush()
    }

    /// Import belongs to the stable local record, not a particular sheet or
    /// detent view. Closing/rebuilding the card never cancels this operation.
    func cancelRevisionImport(_ id: UUID) {
        guard layoutOnly else { return }
        importTasks.removeValue(forKey: id)?.task.cancel()
        importingRecordIDs.remove(id)
    }

    func importMedia(_ items: [PhotosPickerItem], recordID: UUID, replacingID: UUID? = nil,
                     revision: Binding<MapEditablePostRecord?>? = nil, retainingIn directory: URL? = nil,
                     load: @escaping @MainActor (PhotosPickerItem, URL?) async throws -> MapEditablePostPhoto = MapEditablePostMediaImport.load) {
        func target(in store: MapEditablePostPreviewStore) -> MapEditablePostRecord? {
            if let revision {
                guard store.layoutOnly, revision.wrappedValue?.id == recordID else { return nil }
                return revision.wrappedValue
            }
            return store.records.first { $0.id == recordID && !$0.isPlacementOnly }
        }
        guard deletingEntryID != recordID, changingPublicationID != recordID, let accountID, !items.isEmpty, importTasks[recordID] == nil,
              let source = target(in: self) else { return }
        let token = UUID()
        importingRecordIDs.insert(recordID)
        importIssue = nil
        if revision == nil {
            rememberPreferred(source)
            publishMapSnapshot(commitNames: false)
        }
        let requestedItems = replacingID == nil ? items : Array(items.prefix(1))
        let mediaDirectory = revision == nil ? productionMediaDirectory : directory
        let generation = productionGeneration
        let pickerIntent = supportsNotebookEditing ? notebookWrites.reserveIntent() : nil
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            var failures = 0
            var firstIssue: String?
            defer {
                if self.importTasks[recordID]?.token == token {
                    self.importTasks.removeValue(forKey: recordID)
                    self.importingRecordIDs.remove(recordID)
                    self.removeEmptyClosedImportTarget(recordID)
                    if let firstIssue, !Task.isCancelled, self.accountID == accountID,
                       self.productionGeneration == generation {
                        self.importIssue = requestedItems.count == 1 ? firstIssue
                            : "\(failures) of \(requestedItems.count) selected items couldn’t be added. \(firstIssue)"
                    }
                }
            }
            for item in requestedItems {
                guard !Task.isCancelled, self.accountID == accountID,
                      let current = target(in: self),
                      replacingID.map({ id in current.photos.contains { $0.id == id } }) ?? (current.photos.count < 9) else { return }
                do {
                    let media = try await load(item, mediaDirectory)
                    guard !Task.isCancelled, self.accountID == accountID,
                          self.productionGeneration == generation,
                          self.importTasks[recordID]?.token == token,
                          var current = target(in: self) else {
                        await MapEditablePostMediaImport.discardUnaccepted(media, retainingIn: mediaDirectory)
                        return
                    }
                    if let replacingID, let index = current.photos.firstIndex(where: { $0.id == replacingID }) {
                        current.photos[index] = media
                    } else if replacingID == nil, current.photos.count < 9 {
                        current.photos.append(media)
                    } else {
                        await MapEditablePostMediaImport.discardUnaccepted(media, retainingIn: mediaDirectory)
                        continue
                    }
                    if let revision { revision.wrappedValue = current }
                    else { self.update(current, pickerIntent: pickerIntent) }
                } catch {
                    guard !Task.isCancelled, self.accountID == accountID, self.productionGeneration == generation,
                          self.importTasks[recordID]?.token == token else { return }
                    failures += 1
                    if firstIssue == nil { firstIssue = error.localizedDescription }
                    // A cloud-only item may be unavailable offline; still add
                    // subsequent local selections, in their original order.
                }
            }
        }
        importTasks[recordID] = (token, task)
    }

    /// Prepare the native pager's leading page without changing its selection or
    /// the map's remembered cover. Repeated preparation returns the same ID.
    @discardableResult
    func ensureLeadingDraftAtSelectedPlace() -> UUID? {
        guard accountID != nil, let selected = selectedRecord,
              let first = recordsAtSelectedPlace.first else { return nil }
        let isEmptyNewPin = newLocationIDs.contains(first.locationID)
            && first.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !first.isPlacementOnly, !hasContent(first), !notebookWrites.ids.contains(first.id),
           addedDraftIDs.contains(first.id) || isEmptyNewPin { return first.id }
        return appendDraft(at: selected)
    }

    private func appendDraft(at selected: MapEditablePostRecord) -> UUID {
        let record = MapEditablePostRecord(id: UUID(), locationID: selected.locationID,
            latitude: selected.latitude, longitude: selected.longitude,
            placeName: productionNamespace != nil ? "" : selected.placeName,
            caption: "", photos: [], audience: .privateOnly,
            createdAt: .now)
        addedDraftIDs.insert(record.id)
        records.append(record)
        return record.id
    }

    func isTransientDraft(_ id: UUID) -> Bool {
        addedDraftIDs.contains(id)
    }

    /// Accessibility follows the card's visible pages, including any prepared + slot.
    @discardableResult
    func selectNeighbor(in pages: [MapEditablePostRecord], offset: Int) -> Bool {
        guard let index = pages.firstIndex(where: { $0.id == selectedID }),
              pages.indices.contains(index + offset) else { return false }
        select(pages[index + offset].id)
        return true
    }

    /// Optional first-run illustration, inserted/selected at most once per
    /// isolated account. Existing user-created mock records are never replaced.
    func seedDemoIfNeeded(at coordinate: CLLocationCoordinate2D, name: String) {
        guard productionNamespace == nil, accountID != nil, !didSeedDemo, Self.isValid(coordinate) else { return }
        didSeedDemo = true
        if records.isEmpty {
            let record = MapEditablePostRecord(id: UUID(), locationID: UUID(),
                latitude: coordinate.latitude, longitude: coordinate.longitude,
                placeName: name, caption: "A little moment worth keeping.",
                photos: Self.samplePhotos.prefix(2).map { .init(url: $0.url) },
                audience: .privateOnly, createdAt: .now)
            records.append(record)
            newLocationIDs.insert(record.locationID)
            selectedID = record.id
        }
        scheduleSave()
    }

    func close() {
        finishEditing()
        selectedID = nil
    }

    /// Done exits editing without closing the native pager or removing pages.
    func commitPendingEdits() {
        rememberPlaceNames()
        let settledIDs = Set(records.filter { !$0.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.locationID))
        if !newLocationIDs.isDisjoint(with: settledIDs) {
            newLocationIDs.subtract(settledIDs)
            hasPendingSave = true
        }
        publishMapSnapshot()
        flush()
    }

    private var recordsForPersistence: [MapEditablePostRecord] {
        settledRecords(keepingPendingImports: false)
    }

    private func settledRecords(keepingPendingImports: Bool) -> [MapEditablePostRecord] {
        records.compactMap { record in
            if record.isPlacementOnly { return record }
            if addedDraftIDs.contains(record.id), !hasContent(record),
               !(keepingPendingImports && importingRecordIDs.contains(record.id)) { return nil }
            guard record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return record }
            var restored = record
            if productionNamespace != nil, !hasContent(record),
               let saved = productionQueue.inFlight?.records.first(where: { $0.id == record.id && !$0.isPlacementOnly })
                    ?? productionQueue.acknowledged[record.id]?.record,
               !saved.isPlacementOnly, hasContent(saved) || !saved.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // Erasing the last field is not Delete. Keep a valid version
                // for persistence/close without interrupting an empty text field mid-edit.
                restored.placeName = saved.placeName
                restored.title = saved.title
                restored.caption = saved.caption
                restored.inlineBubbles = saved.inlineBubbles
                restored.legacyBubbleMemberIDs = saved.legacyBubbleMemberIDs
                restored.photos = saved.photos
                return restored
            }
            if !newLocationIDs.contains(record.locationID), let previousName = lastRecordNames[record.id],
               productionNamespace == nil || !hasContent(record) {
                restored.placeName = previousName
                return restored
            }
            guard hasContent(record) || notebookWrites.ids.contains(record.id)
                || (importingRecordIDs.contains(record.id) && (keepingPendingImports || !supportsNotebookEditing))
                else { return nil }
            restored.placeName = ""
            return restored
        }
    }

    private func rememberPlaceNames() {
        for record in records where !record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lastRecordNames[record.id] = record.placeName
        }
    }

    private func finishEditing() {
        guard !layoutOnly else { return }
        let settled = settledRecords(keepingPendingImports: true)
        if settled != records {
            records = settled
            hasPendingSave = true
        }
        addedDraftIDs.formIntersection(records.map(\.id))
        if !newLocationIDs.isEmpty { hasPendingSave = true }
        newLocationIDs.removeAll()
        rememberPlaceNames()
        prunePreferredRecords()
        if let selectedID, !records.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        publishMapSnapshot()
        flush()
    }

    private func rememberPreferred(_ record: MapEditablePostRecord) {
        guard !addedDraftIDs.contains(record.id) else { return }
        guard preferredRecordIDs[record.locationID] != record.id else { return }
        preferredRecordIDs[record.locationID] = record.id
        scheduleSave()
    }

    private func prunePreferredRecords() {
        let locations = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.locationID) })
        lastRecordNames = lastRecordNames.filter { locations[$0.key] != nil }
        preferredRecordIDs = preferredRecordIDs.filter { locationID, recordID in
            locations[recordID] == locationID
        }
    }

    private func publishMapSnapshot(commitNames: Bool = true) {
        // Prepared pager pages are not Posts yet. Selecting one highlights its
        // existing place while retaining the original cover, count and order.
        let visibleRecords = records.filter { onThisMap($0) && !isTransientDraft($0.id) }
        mapObservation.replace(records: visibleRecords, selectedID: selectedID,
            preferredRecordIDs: preferredRecordIDs, selectedLocationID: selectedRecord?.locationID,
            showsNotebookLabels: supportsNotebookEditing || productionNamespace != nil,
            usesPrivatePlaceNames: productionNamespace != nil,
            notebookCollections: notebookCollections,
            suppressedNotebookSourceIDs: supportsNotebookEditing ? deletedNotebookIDs : [],
            commitNames: commitNames)
    }

    private func removeEmptyClosedImportTarget(_ id: UUID) {
        guard let record = records.first(where: { $0.id == id }),
              selectedRecord?.locationID != record.locationID,
              addedDraftIDs.contains(id) || record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !hasContent(record), !notebookWrites.ids.contains(id) else { return }
        records.removeAll { $0.id == id }
        addedDraftIDs.remove(id)
        prunePreferredRecords()
        publishMapSnapshot()
        hasPendingSave = true
        flush()
    }

    private func scheduleSave() {
        guard let accountID else { return }
        hasPendingSave = true
        saveRequests.send(accountID)
    }

    private func flush() {
        if layoutOnly { hasPendingSave = false; return }
        if productionNamespace != nil {
            guard hasPendingSave else { return }
            if persistProductionState() { startSyncIfNeeded() }
            return
        }
        guard hasPendingSave, let key = persistenceKey else { return }
        let saved = recordsForPersistence
        guard let data = try? JSONEncoder().encode(PersistedState(records: saved,
                didSeedDemo: didSeedDemo, preferredRecordIDs: preferredRecordIDs,
                notebookWriteOrder: supportsNotebookEditing ? notebookWrites.ids : nil,
                deletedNotebookIDs: supportsNotebookEditing ? deletedNotebookIDs : nil,
                notebookCollections: supportsNotebookEditing ? notebookCollections : nil,
                preservesSourceAudiences: true)) else { return }
        defaults.set(data, forKey: key)
        hasPendingSave = false
        publishSavedOwnerArchive(saved)
    }

    private var persistenceKey: String? {
        accountID.map { "maptalk.mock.inline-post-editor.v1.\($0.uuidString)" }
    }

    private static func isValid(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude.isFinite && coordinate.longitude.isFinite
            && CLLocationCoordinate2DIsValid(coordinate)
    }

    private func isMovablePost(_ record: MapEditablePostRecord) -> Bool {
        !isTransientDraft(record.id) && (!newLocationIDs.contains(record.locationID)
            || hasContent(record) || notebookWrites.ids.contains(record.id)
            || !record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func hasContent(_ record: MapEditablePostRecord) -> Bool {
        record.legacyBubbleMemberIDs != nil || !record.photos.isEmpty || record.inlineBubbles?.isEmpty == false || !record.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (supportsEntryTitle
                && record.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    }

    private static func validPhotos(_ photos: [MapEditablePostPhoto], recoverLocalPaths: Bool = false) -> [MapEditablePostPhoto] {
        var ids = Set<UUID>()
        return photos.filter { ids.insert($0.id).inserted }.prefix(9).map { media in
            var media = media
            // Resolve persisted paths once at account load, not on text edits.
            // Images, video originals and video posters share this namespace.
            if recoverLocalPaths, let directory = MapEditablePostMediaPaths.currentDirectory {
                media.url = MapEditablePostMediaPaths.recoveredURL(media.url, in: directory)
                media.videoURL = media.videoURL.map { MapEditablePostMediaPaths.recoveredURL($0, in: directory) }
            }
            // An in-place simulator install can change the app bundle's path.
            // Rebind only this known bundled fixture, never unrelated local URLs.
            guard let oldURL = media.videoURL, oldURL.isFileURL,
                  oldURL.lastPathComponent == "\(bundledVideoName).mp4",
                  let currentURL = bundledVideoURL else { return media }
            if media.url == oldURL { media.url = currentURL }
            media.videoURL = currentURL
            return media
        }
    }

    private static func importedPhotos(_ post: RealPost) -> [MapEditablePostPhoto] {
        validPhotos(post.attachments.compactMap { attachment in
            switch attachment.kind {
            case let .photo(url): return .init(id: attachment.id, url: url)
            // Retain URL and optional poster without reading any source bytes.
            case let .video(url, poster):
                return .init(id: attachment.id, url: poster ?? url, videoURL: url)
            case .emoji: return nil
            }
        })
    }

}

// MARK: - Real-account private editor

extension MapEditablePostPreviewStore {
    func configure(backend: BackendStore) {
        guard !previewsPublication else { return }
        let namespace = backend.privateMapEditorNamespace
        if self.backend === backend, productionNamespace == namespace {
            resumeSync()
            return
        }
        stopProductionSession()
        accountID = backend.user.id
        self.backend = backend
        productionNamespace = namespace
        productionDirectory = privateStorageContainer?
            .appendingPathComponent("PrivateMapPostEditors", isDirectory: true)
            .appendingPathComponent(namespace, isDirectory: true)
        didSeedDemo = false
        productionLoadFailed = false
        productionQueue = .init()
        syncIssue = nil
        if let file = productionStateURL, FileManager.default.fileExists(atPath: file.path) {
            do {
                let saved = try JSONDecoder().decode(PrivateMapPostEditorDiskState.self, from: Data(contentsOf: file))
                guard saved.formatVersion == 1, saved.namespace == namespace else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                var ids = Set<UUID>()
                guard saved.records.allSatisfy({ Self.isValid($0.coordinate) && ids.insert($0.id).inserted }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                records = saved.records.map(recoverProductionRecord)
                notebookCollections = saved.notebookCollections ?? [:]
                preferredRecordIDs = saved.preferredRecordIDs
                newLocationIDs = saved.unsettledLocationIDs
                productionQueue = saved.queue
                productionQueue.acknowledged = productionQueue.acknowledged.mapValues { value in
                    .init(record: recoverProductionRecord(value.record), revision: value.revision,
                        hasServerLocationIdentity: value.hasServerLocationIdentity)
                }
                if let mutation = productionQueue.inFlight {
                    productionQueue.inFlight = .init(id: mutation.id,
                        records: mutation.records.map(recoverProductionRecord),
                        expectedRevisions: mutation.expectedRevisions,
                        expectedSourceGroups: mutation.expectedSourceGroups, posts: mutation.posts, spatialPosts: mutation.spatialPosts)
                }
                reportSyncIssue(productionQueue.conflict, for: productionQueue.inFlight.map { Set($0.records.map(\.id)) })
                // Picker transfers cannot survive a process restart; empty
                // unnamed placeholders are not records, while accepted media is.
                records = recordsForPersistence
            } catch {
                // Never replace a corrupt/unreadable outbox with an empty one.
                productionLoadFailed = true
                syncIssue = "Your local edits couldn't be opened safely. Restart the app before editing; the saved file has been kept."
            }
        }
        rememberPlaceNames()
        prunePreferredRecords()
        publishMapSnapshot()
        guard !productionLoadFailed else { return }
        publishSavedOwnerArchive(recordsForPersistence)
        // One confirmed publication also notifies the owner archive and public
        // feed. Reconcile that burst once, after willSet, not once per publisher.
        backend.$ownedMemories
            .dropFirst().map { _ in () }
            .merge(with: backend.mediaContentChanges.map { _ in () },
                   backend.$organizerArchiveGeneration.dropFirst().map { _ in () },
                   backend.organizerArchiveChanges,
                   backend.publicContentChanges.map { _ in () })
            .debounce(for: .milliseconds(80), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.mergeProductionSnapshot() }
            .store(in: &productionSubscriptions)
        if observesConnectivity {
            let generation = productionGeneration
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard path.status == .satisfied else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.productionGeneration == generation else { return }
                    self.resumeSync()
                }
            }
            monitor.start(queue: DispatchQueue(label: "mapflick.private-map-editor.network"))
            pathMonitor = monitor
        }
        resumeSync()
    }

    func resumeSync() {
        guard productionNamespace != nil, backend?.isActive == true, !productionLoadFailed else { return }
        mergeProductionSnapshot()
        if hasPendingSave, !persistProductionState() { return }
        startSyncIfNeeded()
        hydrateProductionSelection()
    }

    func retrySync() {
        // A CAS refusal needs a conscious conflict resolution, not an overwrite
        // hidden behind Retry. The desired text and all media stay on disk.
        if productionQueue.conflict != nil { return }
        syncIssue = nil
        resumeSync()
    }

    var hasSyncConflict: Bool { productionQueue.conflict != nil }

    /// Explicit user recovery only. This creates private copies rather than
    /// overwriting either version or pretending a timed-out request rolled back.
    func resolveSyncConflictKeepingCopies() {
        guard hasSyncConflict, productionNamespace != nil, !productionLoadFailed,
              deletingEntryID == nil, syncTask == nil else { return }
        let frozenIDs = Set(productionQueue.inFlight?.records.map(\.id) ?? [])
        let originals = records.filter { frozenIDs.contains($0.id) || productionQueue.needsSync($0) }
        guard !originals.isEmpty else { return }
        // Never turn an unsent edit of an original snapshot into a new Post,
        // or discard it by restoring only the server's position.
        if originals.contains(where: { row in
            guard row.legacyBubbleMemberIDs != nil, var base = productionQueue.acknowledged[row.id]?.record else { return false }
            base.latitude = row.latitude; base.longitude = row.longitude; base.locationID = row.locationID
            return !PrivateMapPostSyncQueue.sameContent(base, row)
        }) {
            reportSyncIssue("This Bubble changed on another device. Both your local edit and the server original have been kept.", for: Set(originals.map(\.id)))
            return
        }
        let oldRecords = records
        let oldQueue = productionQueue
        let oldPreferred = preferredRecordIDs
        let oldSelection = selectedID
        var locationIDs: [UUID: UUID] = [:]
        var recordIDs: [UUID: UUID] = [:]
        // Published and Bubble originals are never cloned, privatized or
        // republished to recover a stale drag; restore their server positions.
        let currentPlacementOnlyIDs = Set(backend?.organizerMapEditorRecords.filter {
            $0.memory.visibility != "private" || $0.memory.cluster != nil
        }.map(\.id) ?? [])
        let copies = originals.filter { record in
            guard !record.isPlacementOnly, !currentPlacementOnlyIDs.contains(record.id),
                  productionQueue.acknowledged[record.id]?.record.isPlacementOnly != true else { return false }
            guard var origin = productionQueue.acknowledged[record.id]?.record else { return true }
            origin.latitude = record.latitude
            origin.longitude = record.longitude
            origin.locationID = record.locationID
            return !PrivateMapPostSyncQueue.sameContent(record, origin)
        }.map { original -> MapEditablePostRecord in
            var copy = original
            let locationID = locationIDs[original.locationID] ?? UUID()
            locationIDs[original.locationID] = locationID
            copy.id = UUID()
            recordIDs[original.id] = copy.id
            copy.locationID = locationID
            copy.audience = .privateOnly
            return copy
        }
        if let frozen = productionQueue.inFlight { productionQueue.recoveredMutations.append(frozen) }
        productionQueue.inFlight = nil
        productionQueue.conflict = nil
        productionQueue.pendingWholeGroupRecordIDs.subtract(originals.map(\.id))
        let discard = Set(originals.map(\.id))
        // For a spatial conflict, keep any *independent* pending private
        // authoring changes as private copies. Do not clone a position alone.
        records.removeAll { discard.contains($0.id) }
        records.append(contentsOf: copies)
        for copy in copies { preferredRecordIDs[copy.locationID] = copy.id }
        if let oldSelection, discard.contains(oldSelection) { selectedID = recordIDs[oldSelection] }
        hasPendingSave = true
        guard persistProductionState() else {
            records = oldRecords
            productionQueue = oldQueue
            preferredRecordIDs = oldPreferred
            selectedID = oldSelection
            return
        }
        syncIssue = nil
        rememberPlaceNames()
        prunePreferredRecords()
        publishMapSnapshot()
        // Server originals and the copies have different identities. A late
        // acknowledgement of the original mutation cannot overwrite the copies.
        mergeProductionSnapshot()
        resumeSync()
    }

    private var productionStateURL: URL? {
        productionDirectory?.appendingPathComponent("editor.json")
    }

    private func stopProductionSession() {
        lastPublicationCapabilityProbe = nil
        finishEditing()
        syncTask?.cancel()
        hydrationTask?.cancel()
        syncTask = nil
        hydrationTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        productionSubscriptions.removeAll()
        importTasks.values.forEach { $0.task.cancel() }
        importTasks.removeAll()
        importingRecordIDs = []
        importIssue = nil
        isSyncing = false
        syncingRecordIDs.removeAll()
        syncIssue = nil
        productionGeneration = UUID()
        deletingEntryID = nil
        changingPublicationID = nil
        backend = nil
        productionNamespace = nil
        productionDirectory = nil
        productionLoadFailed = false
        productionQueue = .init()
        accountID = nil
        selectedID = nil
        records = []
        preferredRecordIDs = [:]
        notebookWrites = .init()
        samplePublications.removeAll()
        deletedNotebookIDs = []
        notebookCollections = [:]
        lastRecordNames = [:]
        newLocationIDs = []
        addedDraftIDs = []
        hasPendingSave = false
        if savedOwnerArchive.value != .init() { savedOwnerArchive.send(.init()) }
    }

    @discardableResult
    private func persistProductionState(removing removedIDs: Set<UUID> = []) -> Bool {
        guard !productionLoadFailed, let namespace = productionNamespace,
              let directory = productionDirectory, let file = productionStateURL else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700,
                    .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var stateRecords = recordsForPersistence, statePreferred = preferredRecordIDs, stateQueue = productionQueue
            var collections = notebookCollections
            var unsettled = newLocationIDs
            if !removedIDs.isEmpty {
                stateRecords.removeAll { removedIDs.contains($0.id) }
                statePreferred = statePreferred.filter { !removedIDs.contains($0.value) }
                for id in removedIDs { stateQueue.acknowledged.removeValue(forKey: id) }
                stateQueue.pendingWholeGroupRecordIDs.subtract(removedIDs)
                unsettled.formIntersection(stateRecords.map(\.locationID))
                // A folder dissolved by this deletion must not leave a name
                // on its remaining singleton or on a later unrelated group.
                for group in Set(records.filter { removedIDs.contains($0.id) }.map(\.locationID)) {
                    if stateRecords.lazy.filter({ $0.locationID == group }).prefix(2).count < 2 {
                        collections[group] = nil
                    }
                }
            }
            let state = PrivateMapPostEditorDiskState(formatVersion: 1, namespace: namespace,
                records: stateRecords, preferredRecordIDs: statePreferred, queue: stateQueue,
                unsettledLocationIDs: unsettled, notebookCollections: collections.isEmpty ? nil : collections)
            let data = try JSONEncoder().encode(state)
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            notebookCollections = collections
            hasPendingSave = false
            publishSavedOwnerArchive(stateRecords)
            return true
        } catch {
            hasPendingSave = true
            syncIssue = "Your latest edits couldn't be saved on this phone. Free up storage and try again."
            return false
        }
    }

    private func recoverProductionRecord(_ original: MapEditablePostRecord) -> MapEditablePostRecord {
        var record = original
        guard let directory = productionMediaDirectory else { return record }
        record.photos = record.photos.map { photo in
            var photo = photo
            photo.url = MapEditablePostMediaPaths.recoveredPrivateURL(photo.url, in: directory)
            photo.videoURL = photo.videoURL.map { MapEditablePostMediaPaths.recoveredPrivateURL($0, in: directory) }
            return photo
        }
        return record
    }

    private func mergeProductionSnapshot() {
        guard let backend, backend.isActive, productionNamespace != nil, !productionLoadFailed else { return }
        let incoming = backend.organizerMapEditorRecords
        let pending = Set(productionQueue.inFlight?.records.map(\.id) ?? [])
        var updated = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for entry in incoming where entry.id != deletingEntryID {
            let server = productionRecord(entry, previous: updated[entry.id])
            // There is no operation that converts a snapshot Post to an
            // ordinary draft. Missing cluster metadata in a partial read
            // must never arm the ordinary content writer on that same ID.
            if updated[entry.id]?.hasAttachedBubble == true || productionQueue.acknowledged[entry.id]?.record.hasAttachedBubble == true,
               server.hasAttachedBubble != true { continue }
            // A pre-feature server or restored old cache cannot authoritatively
            // clear anchors from a newer, durably saved version of the owner's note.
            if !backend.supportsInlinePostBubbles, entry.memory.inlineBubbles == nil,
               updated[entry.id]?.inlineBubbles?.isEmpty == false { continue }
            for media in entry.media { productionQueue.uploadedMedia[media.id] = media.metadata }
            if let desired = updated[entry.id], pending.contains(entry.id) || productionQueue.needsSync(desired) {
                if desired.audience != server.audience || desired.hasAttachedBubble != server.hasAttachedBubble {
                    productionQueue.conflict = "This Post's editing permissions changed. Your local layout was not sent."
                    reportSyncIssue(productionQueue.conflict, for: [entry.id])
                    changed = true
                    continue
                }
                // Hydrate bytes without modifying IDs/order or authored content.
                var desired = desired
                desired.photos = desired.photos.map { photo in
                    let serverID = productionQueue.uploadedMedia[photo.id]?.id ?? photo.id
                    guard let loaded = server.photos.first(where: { $0.id == serverID }),
                          loaded.url.isFileURL, !photo.url.isFileURL || !FileManager.default.fileExists(atPath: photo.url.path)
                    else { return photo }
                    return .init(id: photo.id, url: loaded.url, videoURL: loaded.videoURL)
                }
                if desired.photos != updated[entry.id]?.photos { updated[entry.id] = desired; changed = true }
                continue
            }
            // A cached restore/read can predate our durable acknowledgement.
            // Don't rebase the next offline drag on that older revision.
            if let ack = productionQueue.acknowledged[entry.id], updated[entry.id] != nil,
               ack.revision > entry.revision,
               ack.record.hasAttachedBubble == server.hasAttachedBubble { continue }
            if let old = updated[entry.id], old.photos == server.photos,
               PrivateMapPostSyncQueue.sameContent(old, server),
               productionQueue.acknowledged[entry.id]?.revision == entry.revision { continue }
            updated[entry.id] = server
            productionQueue.acknowledged[entry.id] = .init(record: server, revision: entry.revision,
                hasServerLocationIdentity: entry.memory.locationId != nil)
            changed = true
        }
        // Absence from an incomplete history read isn't deletion. Explicitly
        // changed visibility is, but never discard that record's local edits.
        var unavailable = backend.organizerMapUnavailableIDs
        if backend.organizerArchiveGeneration > 0 {
            // This includes an explicit hide/deletion on a different device.
            // Partial feed/profile reads and an uninitialized cache never count.
            unavailable.formUnion(Set(productionQueue.acknowledged.keys).subtracting(incoming.map(\.id)))
        }
        for (id, existing) in updated where id != deletingEntryID {
            if unavailable.contains(id),
               productionQueue.acknowledged[id] != nil {
                if productionQueue.needsSync(existing) || pending.contains(id) {
                    productionQueue.conflict = "This Post changed outside the map editor. Your local changes are kept; no public Post was changed."
                    reportSyncIssue(productionQueue.conflict, for: [id])
                } else {
                    updated.removeValue(forKey: id)
                    productionQueue.acknowledged.removeValue(forKey: id)
                }
                changed = true
            }
        }
        guard changed else { return }
        records = updated.values.sorted {
            $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id.uuidString < $1.id.uuidString
        }
        if !notebookCollections.isEmpty {
            // A refresh may replace many groups at once; count the named groups in one pass.
            var counts: [UUID: Int] = [:]
            for record in records where notebookCollections[record.locationID] != nil && onThisMap(record) && !isTransientDraft(record.id) {
                counts[record.locationID, default: 0] += 1
            }
            notebookCollections = notebookCollections.filter { counts[$0.key, default: 0] >= 2 }
        }
        rememberPlaceNames()
        prunePreferredRecords()
        publishMapSnapshot()
        hasPendingSave = true
        persistProductionState()
    }

    private func productionRecord(_ entry: BackendPrivateMapEditorRecord, previous: MapEditablePostRecord?) -> MapEditablePostRecord {
        let memory = entry.memory
        let photos: [MapEditablePostPhoto] = entry.media.map { item in
            if let retained = previous?.photos.first(where: {
                (productionQueue.uploadedMedia[$0.id]?.id ?? $0.id) == item.id
                    && ($0.videoURL ?? $0.url).isFileURL
                    && ($0.videoURL ?? $0.url).deletingLastPathComponent() == productionMediaDirectory
                    && FileManager.default.fileExists(atPath: ($0.videoURL ?? $0.url).path)
            }) {
                return .init(id: item.id, url: retained.url, videoURL: retained.videoURL)
            }
            let fallback = URL(string: "mapflick-media://\(item.id.uuidString)")!
            if item.metadata.mimeType.hasPrefix("video/") {
                let video = item.localURL ?? fallback
                return .init(id: item.id, url: item.posterURL ?? video, videoURL: video)
            }
            return .init(id: item.id, url: item.localURL ?? fallback)
        }
        return .init(id: memory.id, locationID: memory.locationId ?? memory.id,
            latitude: memory.location.latitude, longitude: memory.location.longitude,
            placeName: memory.locationName ?? "", title: memory.title, caption: memory.caption, photos: photos,
            audience: memory.visibility == "public" ? .publicAll : memory.visibility == "friends" ? .friends : .privateOnly,
            createdAt: memory.createdAt,
            hasAttachedBubble: memory.cluster == nil ? nil : true, inlineBubbles: memory.inlineBubbles,
            legacyBubbleMemberIDs: backend?.editableLegacyMemberIDs(in: memory),
            postCompleted: memory.postCompleted)
    }

    /// Play only the selected owner's cached movie. A placeholder is an identity,
    /// never an AVPlayer URL. Reuse a fetch already in progress for that entry.
    func privatePlaybackURL(recordID: UUID, mediaID: UUID) async -> URL? {
        let generation = productionGeneration
        func playableFile() -> URL? {
            guard productionGeneration == generation, backend?.isActive != false,
                  let row = selectedRecord, row.id == recordID, !row.isPlacementOnly,
                  let url = row.photos.first(where: { $0.id == mediaID })?.videoURL,
                  url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
            return url
        }
        if let file = playableFile() { return file }
        guard selectedID == recordID, productionNamespace != nil else { return nil }
        hydrateProductionSelection()
        await hydrationTask?.value
        // If a different previous selection owned that task, its defer has just
        // started the selected record's fetch. Don't dispatch another download.
        if let file = playableFile() { return file }
        if productionGeneration == generation, selectedID == recordID {
            await hydrationTask?.value
        }
        return playableFile()
    }

    private func hydrateProductionSelection() {
        guard let backend, backend.isActive, hydrationTask == nil,
              let selectedID, let directory = productionMediaDirectory,
              let selected = records.first(where: { $0.id == selectedID }),
              !selected.isPlacementOnly, !selected.photos.isEmpty else { return }
        let ids = selected.photos.compactMap { productionQueue.uploadedMedia[$0.id]?.id }
        guard !ids.isEmpty else { return }
        let needsCopy = selected.photos.contains { photo in
            let url = photo.videoURL ?? photo.url
            return !url.isFileURL || url.deletingLastPathComponent() != directory
                || !FileManager.default.fileExists(atPath: url.path)
        }
        guard needsCopy else { return }
        let generation = productionGeneration
        hydrationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.productionGeneration == generation {
                    self.hydrationTask = nil
                    if self.selectedID != selectedID { self.hydrateProductionSelection() }
                }
            }
            do {
                let entries = try await backend.hydrateOrganizerMapEditorRecords(ids: [selectedID])
                guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled,
                      let entry = entries.first(where: { $0.id == selectedID }) else { return }
                for media in entry.media {
                    guard let url = media.localURL else { continue }
                    let photo = MapEditablePostPhoto(id: media.id,
                        url: media.posterURL ?? url,
                        videoURL: media.metadata.mimeType.hasPrefix("video/") ? url : nil)
                    let retained = try await MapEditablePostMediaImport.retain(photo, in: directory)
                    guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                    self.replaceProductionMediaPaths(serverID: media.id, retained: retained)
                }
                self.publishMapSnapshot()
                self.hasPendingSave = true
                self.persistProductionState()
            } catch {
                // Authenticated cache misses are retryable on the next opening;
                // they must never remove the server media IDs from a local edit.
            }
        }
    }

    private func replaceProductionMediaPaths(serverID: UUID, retained: MapEditablePostPhoto) {
        func replace(_ record: MapEditablePostRecord) -> MapEditablePostRecord {
            var record = record
            record.photos = record.photos.map { photo in
                guard (productionQueue.uploadedMedia[photo.id]?.id ?? photo.id) == serverID else { return photo }
                return .init(id: photo.id, url: retained.url, videoURL: retained.videoURL)
            }
            return record
        }
        records = records.map(replace)
        productionQueue.acknowledged = productionQueue.acknowledged.mapValues {
            .init(record: replace($0.record), revision: $0.revision,
                hasServerLocationIdentity: $0.hasServerLocationIdentity)
        }
        // Frozen request body uses IDs, never these file paths. Retaining paths
        // is safe even after a request was prepared and doesn't change its bytes.
        if let mutation = productionQueue.inFlight {
            productionQueue.inFlight = .init(id: mutation.id, records: mutation.records.map(replace),
                expectedRevisions: mutation.expectedRevisions,
                expectedSourceGroups: mutation.expectedSourceGroups, posts: mutation.posts, spatialPosts: mutation.spatialPosts)
        }
    }

    private func startSyncIfNeeded(only targetID: UUID? = nil) {
        guard deletingEntryID == nil, syncTask == nil, let backend, backend.isActive,
              productionNamespace != nil, !productionLoadFailed, productionQueue.conflict == nil else { return }
        guard productionQueue.inFlight != nil || recordsForPersistence.contains(where: {
            (targetID == nil || $0.id == targetID) && isReadyForProductionSync($0)
                && productionQueue.needsSync($0)
        }) else { return }
        let generation = productionGeneration
        syncTask = Task { @MainActor [weak self] in
            guard let self, self.productionGeneration == generation, !Task.isCancelled else { return }
            self.isSyncing = true
            defer {
                if self.productionGeneration == generation {
                    self.syncingRecordIDs.removeAll()
                    self.isSyncing = false
                    self.syncTask = nil
                }
            }
            do {
                let supported = backend.supportsPrivateMapEditing == true && backend.supportsPostLocationOrganizing == true
                    ? true : try await backend.preparePrivateMapEditor()
                guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                guard supported else {
                    self.syncIssue = "Saved on this phone. Private map syncing will be available after the server update."
                    return
                }
                while self.productionGeneration == generation, self.deletingEntryID == nil, backend.isActive, !Task.isCancelled {
                    self.syncingRecordIDs.removeAll()
                    if self.productionQueue.inFlight == nil {
                        // An older server cannot acknowledge completion. Keep the
                        // pending edit on disk without blocking unrelated drafts.
                        let available = self.recordsForPersistence.filter { backend.supportsPostCompletion || $0.postCompleted != true }
                        let changes = available.filter {
                            (targetID == nil || $0.id == targetID) && self.isReadyForProductionSync($0)
                                && self.productionQueue.needsSync($0)
                        }
                        guard !changes.isEmpty else { self.syncIssue = nil; return }
                        try self.productionQueue.freezeNext(available: available, changed: changes,
                            supportsSpatial: backend.supportsPostLocationOrganizing == true)
                        guard self.persistProductionState() else { return }
                    }
                    guard var mutation = self.productionQueue.inFlight else { return }
                    self.syncingRecordIDs = Set(mutation.records.map(\.id))
                    if let spatial = mutation.spatialPosts {
                        guard backend.supportsPostLocationOrganizing == true else {
                            self.reportSyncIssue("Layout saved on this phone. Your Posts will move on the server after it supports map organizing.", for: self.syncingRecordIDs)
                            return
                        }
                        let result = try await backend.applyMapSpatialEdits(mutationID: mutation.id, posts: spatial,
                            expectedSourceGroups: mutation.expectedSourceGroups)
                        guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                        try self.productionQueue.acknowledge(mutation, memories: result)
                        guard self.persistProductionState() else { return }
                        self.syncIssue = nil
                        self.mergeProductionSnapshot()
                        continue
                    }
                    guard mutation.records.allSatisfy({ !$0.isPlacementOnly }) else {
                        throw BackendClientError.http(status: 409, message: "Cannot change published content here.", code: "edit_conflict")
                    }
                    if mutation.records.contains(where: { $0.legacyBubbleMemberIDs != nil }), !backend.supportsLegacyBubbleEditing {
                        _ = try await backend.preparePrivateMapEditor()
                        guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                        guard backend.supportsLegacyBubbleEditing else {
                            self.reportSyncIssue("Saved on this phone. This server cannot edit the original Bubble yet.", for: self.syncingRecordIDs)
                            return
                        }
                    }
                    // Also guard a persisted request after a server rollback. Never discard its
                    // reference metadata or change the already-frozen request on a retry.
                    if (mutation.records.contains { $0.inlineBubbles != nil } || mutation.posts?.contains { $0.inlineBubbles != nil } == true),
                       !backend.supportsInlinePostBubbles {
                        _ = try await backend.preparePrivateMapEditor()
                        guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                        guard backend.supportsInlinePostBubbles else {
                            self.reportSyncIssue("Saved on this phone. Inline Bubbles need a server update to sync.", for: self.syncingRecordIDs)
                            return
                        }
                    }
                    if mutation.posts == nil {
                        let hasTitleChanges = mutation.records.contains { record in
                            record.title != nil || self.productionQueue.acknowledged[record.id]?.record.title != nil
                        }
                        if hasTitleChanges, !backend.supportsPostTitles {
                            _ = try await backend.preparePrivateMapEditor()
                            guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                            guard backend.supportsPostTitles else {
                                self.reportSyncIssue("Saved on this phone. This server doesn't support Post titles yet.", for: self.syncingRecordIDs)
                                return
                            }
                        }
                        for record in mutation.records {
                            for photo in record.photos where self.productionQueue.uploadedMedia[photo.id] == nil {
                                let media = try await backend.uploadPrivateMapMedia(localID: photo.id,
                                    url: photo.url, videoURL: photo.videoURL)
                                guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                                self.productionQueue.uploadedMedia[photo.id] = media
                                guard self.persistProductionState() else { return }
                            }
                        }
                        let formatter = ISO8601DateFormatter()
                        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                        mutation.posts = try mutation.records.map { record in
                            let mediaIDs = try record.photos.map { photo -> UUID in
                                guard let media = self.productionQueue.uploadedMedia[photo.id] else {
                                    throw BackendClientError.message("This media is still being prepared. Your edit is saved on this phone.")
                                }
                                return media.id
                            }
                            return .init(id: record.id, expectedRevision: mutation.expectedRevisions[record.id],
                                location: .init(latitude: record.latitude, longitude: record.longitude),
                                locationId: record.locationID, locationName: record.placeName,
                                caption: record.caption, mediaIds: mediaIDs,
                                capturedAt: formatter.string(from: record.createdAt),
                                title: backend.supportsPostTitles ? record.title ?? "" : nil,
                                inlineBubbles: record.inlineBubbles,
                                legacyBubbleMemberIds: record.legacyBubbleMemberIDs,
                                postCompleted: backend.supportsPostCompletion ? record.postCompleted : nil)
                        }
                        self.productionQueue.inFlight = mutation
                        guard self.persistProductionState() else { return }
                    }
                    guard let posts = mutation.posts else { return }
                    let result = try await backend.applyPrivateMapEdits(mutationID: mutation.id, posts: posts,
                        expectedSourceGroups: mutation.expectedSourceGroups)
                    guard self.productionGeneration == generation, backend.isActive, !Task.isCancelled else { return }
                    try self.productionQueue.acknowledge(mutation, memories: result)
                    guard self.persistProductionState() else { return }
                    self.syncIssue = nil
                    self.mergeProductionSnapshot()
                }
            } catch {
                guard self.productionGeneration == generation, !(error is CancellationError) else { return }
                let affected = self.productionQueue.inFlight.map { Set($0.records.map(\.id)) }
                    ?? targetID.map { Set([$0]) }
                if let issue = error as? PrivatePostTextIssue {
                    let invalidIDs = Set(self.recordsForPersistence.filter {
                        PrivatePostTextIssue.issue(in: $0)?.errorDescription == issue.errorDescription
                    }.map(\.id))
                    self.reportSyncIssue("Saved on this phone. " + issue.localizedDescription, for: invalidIDs)
                } else if case let BackendClientError.http(status, _, _) = error, [409, 410].contains(status) {
                    self.productionQueue.conflict = "This Post changed elsewhere. Your local edits are kept safely; nothing was overwritten."
                    self.reportSyncIssue(self.productionQueue.conflict, for: affected)
                    self.persistProductionState()
                } else {
                    self.reportSyncIssue("Saved on this phone. Sync will retry when connected. \(error.localizedDescription)", for: affected)
                }
            }
        }
    }

    private func isReadyForProductionSync(_ record: MapEditablePostRecord) -> Bool {
        record.isPlacementOnly || hasContent(record) || (!newLocationIDs.contains(record.locationID)
            && !record.placeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
