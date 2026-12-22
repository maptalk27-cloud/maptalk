import Combine
import CoreLocation
import CryptoKit
import Foundation
import MapKit
import Network
import UIKit

enum BackendPublishResult {
    case poi(RatedPOI)
    case reel(RealPost)
}

/// Adapts real server records to the existing cards. Private and public
/// projections are built independently; sharing a place never shares history.
@MainActor
final class BackendStore: ObservableObject {
    typealias Snapshot = (pois: [RatedPOI], reels: [RealPost])
    @Published private(set) var user: User
    let api: BackendAPI
    let archive: MyMapArchiveStore
    @Published private(set) var ownPublicPOIs: [RatedPOI] = []
    @Published private(set) var ownPublicReels: [RealPost] = []
    let ownPublicSnapshots = CurrentValueSubject<Snapshot, Never>((pois: [], reels: []))
    @Published var issue: String?
    let feedPOIs = CurrentValueSubject<[RatedPOI], Never>([])
    let feedReels = CurrentValueSubject<[RealPost], Never>([])
    /// Authoritative Feed metadata, independent of viewport queries and local
    /// media readiness. A story's pages must not appear/disappear as assets load.
    let feedRecords = CurrentValueSubject<[BackendMemory], Never>([])
    /// Separate geometry layer. Ownership grants archive access, never public-feed membership.
    let roadRecords = CurrentValueSubject<[BackendMemory], Never>([])
    @Published private(set) var supportsRoadVideos = false
    private var roadExpiryTask: Task<Void, Never>?
    private var roadCapabilityTask: Task<Void, Never>?
    private var lastRoadCapabilityRead: Date?
    let postFeedRecords = CurrentValueSubject<[BackendMemory], Never>([])
    let postFeedReels = CurrentValueSubject<[RealPost], Never>([])
    @Published private(set) var hasMorePosts = true
    @Published private(set) var isLoadingPosts = false
    @Published private(set) var postFeedIssue: String?
    private var postsGeneration = 0
    private var postsTask: (id: UUID, task: Task<Void, Error>)?
    private var postMediaTasks: [UUID: Task<Void, Never>] = [:]
    private var postsSeenCursors: Set<String> = []
    private var withdrawnPostIDs: Set<UUID> = []
    let restoredSharedPosts = PassthroughSubject<Set<UUID>, Never>()
    /// Exact check-in/Reel IDs, never a shared landmark ID.
    let publicContentChanges = PassthroughSubject<Set<UUID>, Never>()
    let updatedPublicCheckIns = PassthroughSubject<Set<UUID>, Never>()
    var placeHistoryChanges: AnyPublisher<Set<UUID>, Never> {
        publicContentChanges.merge(with: updatedPublicCheckIns).eraseToAnyPublisher()
    }
    /// Media readiness is not a content/privacy change. Detail views can
    /// refresh their existing scope without refetching metadata or moving it
    /// into another feed. Bubble updates identify the authorized parent only.
    let mediaContentChanges = PassthroughSubject<Set<UUID>, Never>()
    private(set) var publicContentRevision = 0
    private let placeHistoryScopeID = UUID()
    @Published private(set) var ownedMemories: [UUID: BackendMemory] = [:]
    @Published private(set) var pendingMemoryMutations: Set<UUID> = []
    @Published private(set) var supportsPrivateMapEditing: Bool?
    private(set) var supportsPostLocationOrganizing: Bool?
    private(set) var supportsPostPublication: Bool?
    private(set) var supportsPostFriendsAudience = false
    private(set) var supportsPostCompletion = false
    private(set) var supportsPostLikes: Bool?
    lazy var postReactions = PostReactionStore(backend: self)
    private(set) var supportsPostTitles = false
    private(set) var supportsSharedPostEditing = false
    private(set) var supportsBubblePostWithdrawal = false
    private(set) var supportsLegacyBubbleEditing = false
    private(set) var supportsInlinePostBubbles = false
    let inlineBubbleAccessChanges = PassthroughSubject<Void, Never>()
    /// Only a complete authenticated owner archive can establish absence.
    /// Unlike a durable tombstone this proof starts fresh after every login.
    @Published private(set) var organizerArchiveGeneration = 0
    let organizerArchiveChanges = PassthroughSubject<Void, Never>()
    @Published private(set) var pendingPublications: [UUID: PendingPublicationStatus] = [:]
    @Published private(set) var publicationProgress: [UUID: Double] = [:]
    @Published private(set) var pendingPOIFeedbackIDs: Set<UUID> = []
    @Published private var commentThreads: [BackendCommentTarget: [BackendComment]] = [:]
    @Published private(set) var poiVisitDayCounts: [BackendPOIVisitCountKey: Int] = [:]
    @Published private(set) var poiVisitCountRevision = 0
    @Published private(set) var mediaLikes: [BackendMediaLikeKey: BackendMediaLike] = [:]
    @Published private(set) var savedPlaceStates: [UUID: Bool] = [:]
    @Published private(set) var savedPlaces: [BackendSavedPlace] = []
    @Published private(set) var conversations: [BackendConversation] = []
    private var visitCountReadDates: [BackendPOIVisitCountKey: Date] = [:]
    private var visitCountReads: [BackendPOIVisitCountKey: Int] = [:]
    private var socialReadRevision = 0
    private var socialWrites: Set<String> = []
    private var socialItemRevisions: [String: Int] = [:]
    private var savedPlacesCursor: String?
    private var conversationsCursor: String?
    private var inboxGeneration = 0
    private var contactsGeneration = 0
    private var contactsCapability: (available: Bool, at: Date)?
    private var commentThreadRevisions: [BackendCommentTarget: Int] = [:]
    /// Includes cancellations still waiting for server acknowledgement.
    var hasPendingSyncWork: Bool { !localState.queued.isEmpty || !(localState.poiFeedbackQueue ?? []).isEmpty }
    /// Publication/cancellation safety still blocks logout. Independent optional
    /// feedback may remain scoped on disk for the next sign-in instead.
    var hasPendingPublicationSyncWork: Bool { !localState.queued.isEmpty }
    private var privateOverrides: [UUID: BackendMemory] = [:]
    private var deletedMemoryIDs: Set<UUID> = []
    private var mediaRevision = 0
    private var knownMemories: [UUID: BackendMemory] = [:]
    private var mapExcludedMemoryIDs: Set<UUID> = []
    /// Viewport absence is a map-only eligibility rule, never archive deletion.
    var excludedMapMemoryIDs: Set<UUID> { mapExcludedMemoryIDs }
    private var mapCacheRevision = 0
    private var blockedUserIDs: Set<UUID> = []
    var onSignOut: (() -> Void)?
    var onConnectionAvailable: (() -> Void)?
    private var users: [UUID: User]
    private var profileMetadata: [UUID: BackendUser] = [:]
    private var profileRevision = 0
    private var isUpdatingProfile = false
    private var knownPlaceIDs: Set<UUID> = []
    private var placeAliases: [UUID: UUID] = [:]
    /// Fresh directory categories improve this session's picker presentation,
    /// without rewriting shared places or changing check-in distance policy.
    private var selectionDirectoryCategories: [UUID: POICategory] = [:]
    private var localMedia: [UUID: URL] = [:]
    private var localPosters: [UUID: URL] = [:]
    private var uploadedMedia: [String: BackendMedia] = [:]
    private var pendingInputs: [UUID: (fingerprint: String, input: BackendMemoryInput)] = [:]
    private var refreshGeneration = 0
    private var lastRefreshAt: Date?
    private var refreshTask: (id: UUID, task: Task<Void, Error>)?
    private(set) var isActive = true
    private let mediaDirectory: URL
    private let mediaDisk: BackendMediaDisk
    private var mediaDownloads: [UUID: Task<URL, Error>] = [:]
    private let stateDisk: BackendLocalStateDisk
    private var localState: BackendLocalState
    private var stateRevision = 0
    private var syncTask: Task<Void, Never>?
    private var syncRetryTask: Task<Void, Never>?
    private var syncRetryCounts: [UUID: Int] = [:]
    private var syncRetryDates: [UUID: Date] = [:]
    private var feedbackRetryCounts: [UUID: Int] = [:]
    private var feedbackRetryDates: [UUID: Date] = [:]
    private var confirmedPOIFeedbackRevisions: [UUID: Int] = [:]
    private var currentSyncID: UUID?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundExecutionExpired = false
    private var connectionAvailable: Bool?
    private var syncAuthorized = false
    private let automaticallySync: Bool
    private let observesConnectivity: Bool
    private let retryDelay: @Sendable (Int) -> TimeInterval
    private var isEnqueuing = false
    private var isSyncing = false
    private var pathMonitor: NWPathMonitor?
    private var activationSubscription: AnyCancellable?

    init(user: User, api: BackendAPI, storageDirectory: URL? = nil, automaticallySync: Bool = true,
         observesConnectivity: Bool = true,
         retryDelay: @escaping @Sendable (Int) -> TimeInterval = { min(60, pow(2, Double($0))) }) {
        self.user = user
        self.api = api
        self.automaticallySync = automaticallySync
        self.observesConnectivity = observesConnectivity
        self.retryDelay = retryDelay
        users = [user.id: user]
        archive = MyMapArchiveStore(currentUserID: user.id, startsEmpty: true)
        let server = api.baseURL.absoluteString
        let namespace = SHA256.hash(data: Data(server.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        mediaDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BackendMedia/\(user.id.uuidString)/\(namespace)", isDirectory: true)
        mediaDisk = BackendMediaDisk(directory: mediaDirectory)
        let directory = storageDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BackendAccounts/\(user.id.uuidString)/\(namespace)", isDirectory: true)
        stateDisk = BackendLocalStateDisk(directory: directory)
        localState = BackendLocalState(ownerID: user.id, server: server,
                                      user: BackendUser(id: user.id, handle: user.handle))
    }

    func user(for id: UUID) -> User? { users[id] }

    func canMessage(_ peer: UUID) -> Bool {
        isActive && peer != user.id && !blockedUserIDs.contains(peer)
    }

    func messageRecipient(for id: UUID) -> User? {
        canMessage(id) ? users[id] : nil
    }

    /// A shared link supplies only an opaque ID, never identity or permission.
    /// Resolve it with this account's authenticated profile read, even if cached.
    func resolveChatContact(_ id: UUID) async throws -> User {
        try requireActive()
        guard canMessage(id) else { throw BackendClientError.message("This chat link isn’t available to you.") }
        let identity = try await api.profile(userID: id)
        try Task.checkCancellation()
        try requireActive()
        guard identity.id == id, canMessage(id) else {
            throw BackendClientError.message("This chat link couldn’t be verified.")
        }
        applyProfile(identity)
        return users[id] ?? identity.user
    }

    /// Only an authoritative total is labelled as visits. Loaded feed/history
    /// pages are never a substitute for a lifetime day-distinct count.
    func visiblePOIVisitDayCount(placeID: UUID, authorID: UUID) -> Int? {
        guard isActive, !blockedUserIDs.contains(authorID) else { return nil }
        return poiVisitDayCounts[.init(placeId: placeAliases[placeID] ?? placeID, ownerId: authorID)]
    }

    func ensurePOIVisitDayCounts(placeID: UUID, ownerIDs: [UUID]) async {
        await ensurePOIVisitDayCounts(ownerIDs.map { .init(placeId: placeID, ownerId: $0) })
    }

    /// Shared by a place's people strip and a profile's many places. The API
    /// accepts any combination of up to 100 distinct place/owner pairs.
    func ensurePOIVisitDayCounts(_ requested: [BackendPOIVisitCountKey]) async {
        guard isActive, !Task.isCancelled else { return }
        let now = Date()
        var seen = Set<BackendPOIVisitCountKey>()
        let keys = requested.compactMap { pair -> BackendPOIVisitCountKey? in
            let key = BackendPOIVisitCountKey(placeId: placeAliases[pair.placeId] ?? pair.placeId, ownerId: pair.ownerId)
            guard !blockedUserIDs.contains(key.ownerId), seen.insert(key).inserted,
                  visitCountReads[key] != socialReadRevision,
                  visitCountReadDates[key].map({ now.timeIntervalSince($0) < 30 }) != true else { return nil }
            return key
        }
        guard !keys.isEmpty else { return }
        let revision = socialReadRevision
        for key in keys { visitCountReads[key] = revision }
        defer {
            for key in keys where visitCountReads[key] == revision { visitCountReads.removeValue(forKey: key) }
        }
        for start in stride(from: 0, to: keys.count, by: 100) {
            guard !Task.isCancelled, isActive, revision == socialReadRevision else { return }
            let batch = Array(keys[start..<min(start + 100, keys.count)])
            do {
                let counts = try await api.poiVisitCounts(batch)
                try requireActive()
                guard revision == socialReadRevision, !Task.isCancelled else { return }
                var updated = poiVisitDayCounts
                var missing = Set(batch)
                for count in counts where count.count >= 0 && missing.remove(count.key) != nil {
                    updated[count.key] = count.count
                    visitCountReadDates[count.key] = .now
                }
                for key in missing { updated.removeValue(forKey: key) }
                if updated != poiVisitDayCounts { poiVisitDayCounts = updated }
            } catch {
                guard !Task.isCancelled, isActive, revision == socialReadRevision else { return }
                // Do not show a partial count; preserve independently verified batches.
                var updated = poiVisitDayCounts
                for key in batch { updated.removeValue(forKey: key) }
                if updated != poiVisitDayCounts { poiVisitDayCounts = updated }
                return
            }
        }
    }

    func loadMediaLike(_ key: BackendMediaLikeKey) async throws {
        try requireActive()
        let revision = socialReadRevision
        let writeKey = "like:\(key.memoryID):\(key.mediaID)"
        let itemRevision = socialItemRevisions[writeKey, default: 0]
        guard !socialWrites.contains(writeKey) else { return }
        let value = try await api.mediaLike(key)
        try requireActive()
        guard revision == socialReadRevision, !socialWrites.contains(writeKey),
              itemRevision == socialItemRevisions[writeKey, default: 0] else { return }
        mediaLikes[key] = value
    }

    func setMediaLiked(_ key: BackendMediaLikeKey, liked: Bool) async throws {
        try requireActive()
        let revision = socialReadRevision
        let writeKey = "like:\(key.memoryID):\(key.mediaID)"
        guard socialWrites.insert(writeKey).inserted else { return }
        socialItemRevisions[writeKey, default: 0] += 1
        defer { socialWrites.remove(writeKey) }
        let value = try await api.setMediaLike(key, liked: liked)
        try requireActive()
        guard revision == socialReadRevision else { throw CancellationError() }
        guard value.liked == liked, value.count >= 0 else {
            throw BackendClientError.message("Your like wasn't confirmed. Please retry.")
        }
        mediaLikes[key] = value
    }

    func loadPlaceSaved(_ id: UUID) async throws {
        try requireActive()
        let id = placeAliases[id] ?? id
        let revision = socialReadRevision
        let itemRevision = socialItemRevisions["save:\(id)", default: 0]
        guard !socialWrites.contains("save:\(id)") else { return }
        let value = try await api.placeSaved(id)
        try requireActive()
        guard revision == socialReadRevision, !socialWrites.contains("save:\(id)"),
              itemRevision == socialItemRevisions["save:\(id)", default: 0] else { return }
        savedPlaceStates[id] = value.saved
    }

    func setPlaceSaved(_ id: UUID, saved: Bool) async throws {
        try requireActive()
        let revision = socialReadRevision
        let id = placeAliases[id] ?? id
        let writeKey = "save:\(id)"
        guard socialWrites.insert(writeKey).inserted else { return }
        socialItemRevisions[writeKey, default: 0] += 1
        defer { socialWrites.remove(writeKey) }
        let value = try await api.setPlaceSaved(id, saved: saved)
        try requireActive()
        guard revision == socialReadRevision else { throw CancellationError() }
        guard value.saved == saved else {
            throw BackendClientError.message("Your bookmark wasn't confirmed. Please retry.")
        }
        savedPlaceStates[id] = saved
        if !saved { savedPlaces.removeAll { $0.id == id } }
    }

    var hasMoreSavedPlaces: Bool { savedPlacesCursor != nil }

    func loadSavedPlaces(more: Bool = false) async throws {
        try requireActive()
        if more && savedPlacesCursor == nil { return }
        let revision = socialReadRevision
        let itemRevisions = socialItemRevisions
        let page = try await api.savedPlaces(cursor: more ? savedPlacesCursor : nil)
        try requireActive()
        guard revision == socialReadRevision else { return }
        var unique = Dictionary((more ? savedPlaces : []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for saved in page.items {
            let key = "save:\(saved.id)"
            guard itemRevisions[key, default: 0] == socialItemRevisions[key, default: 0],
                  !socialWrites.contains(key) else { continue }
            unique[saved.id] = saved
            savedPlaceStates[saved.id] = true
        }
        savedPlaces = unique.values.sorted { $0.savedAt > $1.savedAt }
        guard page.nextCursor == nil || page.nextCursor != savedPlacesCursor || !more else {
            throw BackendClientError.message("Couldn't load more saved places. Please retry.")
        }
        savedPlacesCursor = page.nextCursor
    }

    // A person seen in a public map/feed response is not a contact. Never
    // project the general user cache into any real-account people picker.
    func mutualFriendsAvailable() async throws -> Bool {
        try requireActive()
        if let cached = contactsCapability, Date().timeIntervalSince(cached.at) < 60 { return cached.available }
        let capabilities = try await api.postLocationCapabilities()
        try requireActive()
        let available = capabilities.features?.mutualFriends == true
        contactsCapability = (available, Date())
        return available
    }

    func friends() async throws -> [User] {
        try requireActive()
        let generation = contactsGeneration
        let people = try await api.friends()
        return try contactList(people, generation: generation)
    }

    func incomingFriendRequests() async throws -> [User] {
        try requireActive()
        let generation = contactsGeneration
        let people = try await api.incomingFriendRequests()
        return try contactList(people, generation: generation)
    }

    private func contactList(_ rows: [BackendUser], generation: Int) throws -> [User] {
        try requireActive()
        guard contactsGeneration == generation else { throw CancellationError() }
        var seen = Set<UUID>()
        return rows.compactMap { row in
            guard canMessage(row.id), seen.insert(row.id).inserted else { return nil }
            // Use only this response. Never fetch posts or seed suggestions.
            return User(id: row.id, handle: row.handle, avatarURL: row.avatar.flatMap { localMedia[$0.id] })
        }
    }

    func friendship(_ peerID: UUID) async throws -> BackendFriendshipState {
        try requireActive()
        guard canMessage(peerID) else { return .none }
        let generation = contactsGeneration
        let relationship = try await api.friendship(peerID)
        try requireActive()
        guard contactsGeneration == generation, canMessage(peerID) else { throw CancellationError() }
        return relationship
    }

    func requestFriend(handle: String) async throws {
        try requireActive()
        var exact = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if exact.hasPrefix("@") { exact.removeFirst() }
        let validBytes = exact.utf8.allSatisfy { b in
            (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) || b == 95
        }
        guard validBytes, (3...32).contains(exact.utf8.count) else {
            throw BackendClientError.message("Enter the full username (3–32 letters, numbers or underscores).")
        }
        try await api.requestFriend(handle: exact.lowercased())
        try requireActive()
        // The same acknowledgement is returned for unknown, blocked and
        // valid handles. Never turn it into a lookup result or a cached peer.
    }

    func requestFriend(peerID: UUID) async throws {
        try requireActive()
        guard canMessage(peerID) else { throw BackendClientError.message("This request isn't available.") }
        try await api.requestFriend(peerID: peerID)
        try requireActive()
        contactsGeneration &+= 1
    }

    func acceptFriend(_ peerID: UUID) async throws {
        try requireActive()
        guard canMessage(peerID) else { throw BackendClientError.message("This request isn't available.") }
        try await api.acceptFriend(peerID)
        try requireActive()
        publicContentRevision &+= 1
        updatedPublicCheckIns.send([])
        contactsGeneration &+= 1
        inlineBubbleAccessChanges.send(())
    }

    func removeFriend(_ peerID: UUID) async throws {
        try requireActive()
        guard canMessage(peerID) else { throw BackendClientError.message("This request isn't available.") }
        try await api.removeFriend(peerID)
        try requireActive()
        contactsGeneration &+= 1
        inlineBubbleAccessChanges.send(())
        // Local removal is authoritative now. Do not keep their Friends-only
        // cards/markers around while waiting for the next feed refresh.
        discussionPlaceIDs.removeAll()
        commentThreads = commentThreads.filter { !($0.value.contains { $0.userId == peerID }) }
        let lost = Set(knownMemories.values.filter {
            $0.ownerId == peerID && ($0.kind == "poi" || $0.visibility == "friends")
        }.map(\.id))
        // Even an empty cache can have an outstanding read from before removal.
        await discardSharedPosts(lost)
    }

    var hasMoreConversations: Bool { conversationsCursor != nil }

    func loadConversations(more: Bool = false) async throws {
        try requireActive()
        if more && conversationsCursor == nil { return }
        if !more { inboxGeneration &+= 1 }
        let generation = inboxGeneration
        let cursor = more ? conversationsCursor : nil
        let page: BackendConversationPage
        do {
            page = try await api.conversations(cursor: cursor)
        } catch {
            if generation == inboxGeneration, Self.deniesChatAccess(error) {
                conversations.removeAll()
                conversationsCursor = nil
            }
            throw error
        }
        try requireActive()
        try Task.checkCancellation()
        guard generation == inboxGeneration, !more || conversationsCursor == cursor else { return }
        guard !more || page.nextCursor == nil || page.nextCursor != cursor,
              page.items.allSatisfy({ item in
                  let last = item.lastMessage
                  return item.peer.id != user.id &&
                      ((last.senderId == user.id && last.recipientId == item.peer.id)
                       || (last.recipientId == user.id && last.senderId == item.peer.id))
              }) else {
            throw BackendClientError.message("Couldn't verify the inbox. Please refresh.")
        }
        var unique = Dictionary((more ? conversations : []).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        for item in page.items where canMessage(item.peer.id) {
            if unique[item.id].map({ Self.newerMessage($0.lastMessage, than: item.lastMessage) }) != true {
                unique[item.id] = item
            }
            if profileMetadata[item.id]?.handle != item.peer.handle ||
                profileMetadata[item.id]?.avatar?.id != item.peer.avatar?.id {
                applyProfile(item.peer)
            }
        }
        conversationsCursor = page.nextCursor
        let next = unique.values.sorted(by: Self.inboxOrder)
        if conversations != next { conversations = next }
    }

    private static func deniesChatAccess(_ error: Error) -> Bool {
        if case BackendClientError.unauthorized = error { return true }
        if case let BackendClientError.http(status, _, _) = error { return status == 401 || status == 403 }
        return false
    }

    private nonisolated static func newerMessage(_ a: BackendDirectMessage, than b: BackendDirectMessage) -> Bool {
        a.createdAt == b.createdAt ? a.id.uuidString > b.id.uuidString : a.createdAt > b.createdAt
    }

    private nonisolated static func inboxOrder(_ a: BackendConversation, _ b: BackendConversation) -> Bool {
        a.updatedAt == b.updatedAt ? a.peer.id.uuidString > b.peer.id.uuidString : a.updatedAt > b.updatedAt
    }

    func loadDirectMessages(with peer: UUID, cursor: String? = nil) async throws -> BackendMessagePage {
        try requireActive()
        guard peer != user.id, !blockedUserIDs.contains(peer) else {
            throw BackendClientError.message("This conversation isn't available.")
        }
        let revision = socialReadRevision
        let page = try await api.directMessages(with: peer, cursor: cursor)
        try requireActive()
        guard revision == socialReadRevision, !blockedUserIDs.contains(peer) else { throw CancellationError() }
        guard page.items.allSatisfy({ Set([$0.senderId, $0.recipientId]) == Set([user.id, peer]) }) else {
            throw BackendClientError.message("This conversation couldn't be verified.")
        }
        return page
    }

    func sendDirectMessage(to peer: UUID, id: UUID, text: String,
                           context: BackendMessageContext?) async throws -> BackendDirectMessage {
        try requireActive()
        guard canMessage(peer) else {
            throw BackendClientError.message("This conversation isn't available.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf16.count <= 1_000, !trimmed.isEmpty || context != nil else {
            throw BackendClientError.message("Write a message of up to 1,000 characters.")
        }
        let saved = try await api.sendDirectMessage(to: peer, id: id, text: trimmed, context: context)
        try requireActive()
        guard canMessage(peer) else { throw CancellationError() }
        // A retry after the original media was withdrawn can return a redacted
        // context. A successful ack must never introduce a different reference.
        guard saved.id == id, saved.senderId == user.id, saved.recipientId == peer, saved.text == trimmed,
              saved.context == nil || saved.context == context else {
            throw BackendClientError.message("Your message wasn't confirmed. Retry the same message.")
        }
        inboxGeneration &+= 1 // an inbox read started before this ack must not erase it
        if let recipient = profileMetadata[peer] ?? conversations.first(where: { $0.id == peer })?.peer,
           !conversations.contains(where: { $0.id == peer && Self.newerMessage($0.lastMessage, than: saved) }) {
            let row = BackendConversation(peer: recipient, lastMessage: saved, updatedAt: saved.createdAt)
            conversations = (conversations.filter { $0.id != peer } + [row]).sorted(by: Self.inboxOrder)
        }
        return saved
    }

    private func invalidatePOISocialReads() {
        socialReadRevision += 1
        poiVisitDayCounts.removeAll()
        visitCountReadDates.removeAll()
        mediaLikes.removeAll()
        poiVisitCountRevision &+= 1
    }

    /// A cluster is reachable only through its authorized parent Reel. Never
    /// register its private source snapshots as independent map/feed records.
    func journey(for id: UUID, publicOnly: Bool = false) -> JourneyPost? {
        guard isActive, let known = knownMemories[id],
              let parent = currentRecords([known], publicOnly: publicOnly).first,
              parent.ownerId == user.id || Self.isPubliclyVisible(parent),
              let cluster = validatedCluster(in: parent) else { return nil }
        let members = cluster.members.map { member in
            var snapshot = member
            snapshot.cluster = nil
            return snapshot
        }
        let projection = project(members, applyPendingFeedback: false)
        var references: [JourneyFolder.MemberReference] = []
        for member in members {
            let reference: JourneyFolder.MemberReference?
            if member.kind == "reel" { reference = .reel(member.id) }
            else { reference = member.place.map { .poi($0.id) } }
            if let reference, !references.contains(reference) { references.append(reference) }
        }
        return JourneyPost(id: cluster.id, userId: parent.ownerId, title: cluster.title, content: "",
            coordinate: .init(latitude: parent.location.latitude, longitude: parent.location.longitude),
            createdAt: parent.activityDate, orderedMemberReferences: references,
            reels: projection.reels, pois: projection.pois, likes: [], comments: [], isPublishedSnapshot: true)
    }

    private func validatedCluster(in parent: BackendMemory) -> BackendCluster? {
        guard parent.kind == "reel", let cluster = parent.cluster, cluster.id == parent.id,
              cluster.members.count <= 50,
              Set(cluster.members.map(\.id)).count == cluster.members.count,
              cluster.members.allSatisfy({
                  $0.id != parent.id && $0.ownerId == parent.ownerId && $0.owner.id == parent.ownerId
                      && ($0.kind == "reel" || ($0.kind == "poi" && $0.place != nil))
              }) else { return nil }
        return cluster
    }

    private func publishedFrozenCluster(_ id: UUID, owner: UUID) -> (BackendMemory, BackendCluster)? {
        guard isActive, !blockedUserIDs.contains(owner), let known = knownMemories[id],
              let parent = currentRecords([known], publicOnly: true).first,
              parent.ownerId == owner, parent.owner.id == owner,
              let cluster = validatedCluster(in: parent) else { return nil }
        return (parent, cluster)
    }

    /// Never look up a snapshot by its live member ID. Even if the source visit
    /// is private, deleted, or shares a place with a second visit, the parent's
    /// frozen bytes and exact member order are the reader's whole scope.
    func publishedFrozenReplayScope(_ id: UUID, owner: UUID) -> MapJourneyScope? {
        guard let (parent, cluster) = publishedFrozenCluster(id, owner: owner) else { return nil }
        return PublishedInlineReplayProjection.scope(id: id, owner: owner, title: PostCaption.displayTitle(parent.title, createdAt: parent.createdAt),
            coordinate: .init(latitude: parent.location.latitude, longitude: parent.location.longitude),
            date: parent.activityDate, rows: cluster.members, project: { member in
                var leaf = member
                leaf.cluster = nil
                leaf.inlineBubbles = nil
                let value = self.project([leaf], applyPendingFeedback: false)
                return (member.id, value.pois.first, value.reels.first)
            }, isFrozenSnapshot: true, user: user(for:))
    }

    func hydratePublishedFrozenPage(_ id: UUID, owner: UUID, memberID: UUID) async throws {
        try requireActive()
        guard let (_, cluster) = publishedFrozenCluster(id, owner: owner),
              let member = cluster.members.first(where: { $0.id == memberID }) else {
            throw BackendClientError.message("Memory unavailable.")
        }
        let revision = publicContentRevision
        for item in member.media where localMedia[item.id] == nil {
            try Task.checkCancellation()
            try await prepareMedium(item, contentRevision: revision)
        }
    }

    private func rebuildClusterCatalogs() {
        let privateIDs = Set(archive.privateReels.map(\.id))
        let records = currentRecords(Array(knownMemories.values)).sorted { $0.activityDate > $1.activityDate }
        archive.replaceServerBubbles(
            privateBubbles: records.filter { $0.ownerId == user.id && privateIDs.contains($0.id) }
                .compactMap { journey(for: $0.id) },
            publicBubbles: records.compactMap { journey(for: $0.id, publicOnly: true) })
    }

    /// Freeze selection before touching the network. A POI selection means
    /// this person's exact visits, not the shared place or somebody else's
    /// visits. Pending visit IDs are stable even if their place is remapped.
    private func makeClusterSelection(_ source: MapTalkReelBubbleSource, parentID: UUID)
        throws -> (input: BackendClusterInput, snapshot: BackendCluster) {
        let references: [JourneyFolder.MemberReference]
        let title: String
        switch source {
        case let .memories(selected):
            references = selected
            title = "Bubble"
        case let .folder(id):
            guard let folder = archive.journeyFolders.first(where: { $0.id == id && $0.userId == user.id }) else {
                throw BackendClientError.message("This collection is no longer available. Choose its memories again.")
            }
            references = folder.memberReferences
            let trimmed = folder.title.trimmingCharacters(in: .whitespacesAndNewlines)
            title = trimmed.isEmpty ? "Bubble" : trimmed
        }
        guard title.utf16.count <= 160 else {
            throw BackendClientError.message("Keep the collection title under 160 characters.")
        }
        var members: [BackendMemory] = []
        var seen = Set<UUID>()
        for reference in references {
            let available: Bool
            switch reference {
            case let .reel(id): available = archive.privateReels.contains { $0.id == id && $0.userId == user.id }
            case let .poi(id): available = archive.privatePOIs.contains { $0.id == id }
            }
            let selected = manageableMemories(for: reference).sorted {
                $0.activityDate == $1.activityDate ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate
            }
            guard available, !selected.isEmpty else {
                throw BackendClientError.message("A selected memory is no longer available. Choose the cluster again.")
            }
            for var member in selected where seen.insert(member.id).inserted {
                guard member.id != parentID, member.ownerId == user.id,
                      member.moderationStatus != "rejected",
                      !localState.queued.contains(where: { $0.id == member.id && $0.cancelled }) else {
                    throw BackendClientError.message("A selected memory can no longer be shared.")
                }
                // V1 snapshots never recursively include another cluster.
                member.cluster = nil
                // A Bubble freezes server-confirmed content. An optional local
                // feeling must not become a dependency of publishing a Bubble.
                if localState.poiFeedbackQueue?.contains(where: { $0.id == member.id }) == true {
                    member.feedback = knownMemories[member.id]?.feedback
                }
                members.append(member)
            }
        }
        guard !members.isEmpty, members.count <= 50 else {
            throw BackendClientError.message("Choose between 1 and 50 memories for this cluster. Each place visit counts as one memory.")
        }
        return (.init(title: title, memoryIds: members.map(\.id)),
                .init(id: parentID, title: title, members: members))
    }

    /// Comments belong to an existing public post/place, never to a new visit.
    /// Expiry only removes active-map emphasis; it does not close discussion.
    private var discussionPlaceIDs: Set<UUID> = []

    func placeOverview(_ id: UUID) async throws -> BackendPlaceOverview {
        let revision = publicContentRevision
        let overview = try await api.placeOverview(id)
        try requireActive()
        guard revision == publicContentRevision else { throw CancellationError() }
        try Task.checkCancellation()
        if overview.canDiscuss { discussionPlaceIDs.insert(id) } else { discussionPlaceIDs.remove(id) }
        remember(overview.active)
        return overview
    }

    func placeVisitors(_ overview: BackendPlaceOverview) -> [User] {
        overview.friends.map { visitor in
            let row = visitor.user
            return User(id: row.id, handle: row.handle, avatarURL: row.avatar.flatMap { localMedia[$0.id] })
        }
    }

    func deletePlaceComment(_ id: UUID, at placeID: UUID) async throws {
        try requireActive()
        try await api.deletePlaceComment(id, at: placeID)
        try requireActive()
        let target = BackendCommentTarget.place(placeID)
        commentThreads[target] = nil
        commentThreadRevisions[target, default: 0] += 1
        try await loadComments(for: target)
    }

    func canComment(on target: BackendCommentTarget) -> Bool {
        guard isActive, api.token != nil else { return false }
        switch target {
        case let .memory(id): return !cachedRecords(for: [id], publicOnly: true).isEmpty
        case let .place(id): return discussionPlaceIDs.contains(id) ||
            knownMemories.values.contains { $0.kind == "poi" && $0.place?.id == id && Self.isPubliclyVisible($0) }
        }
    }

    func comments(for target: BackendCommentTarget) -> [BackendComment] {
        guard canComment(on: target) else { return [] }
        return (commentThreads[target] ?? []).filter { !blockedUserIDs.contains($0.userId) }
    }

    func cachedCommentCount(for target: BackendCommentTarget) -> Int? {
        guard canComment(on: target), commentThreads[target] != nil else { return nil }
        return comments(for: target).count
    }

    func loadComments(for target: BackendCommentTarget) async throws {
        try requireActive()
        guard canComment(on: target) else { return }
        let revision = publicContentRevision
        let threadRevision = commentThreadRevisions[target, default: 0]
        let originalIDs = Set((commentThreads[target] ?? []).map(\.id))
        let loaded: [BackendComment]
        do { loaded = try await api.comments(for: target) }
        catch {
            if isActive, revision == publicContentRevision,
               threadRevision == commentThreadRevisions[target, default: 0],
               case let BackendClientError.http(status, _, _) = error,
               status == 403 || status == 404 || status == 410 {
                commentThreads.removeValue(forKey: target)
            }
            throw error
        }
        try requireActive()
        guard revision == publicContentRevision, canComment(on: target) else { throw CancellationError() }
        // A read that started before Send must not erase its confirmed reply.
        let justSent = (commentThreads[target] ?? []).filter { !originalIDs.contains($0.id) }
        cacheComments(loaded + justSent, for: target)
        await prepareCommentAvatars(loaded, for: target, revision: revision)
    }

    @discardableResult
    func addComment(to target: BackendCommentTarget, text: String, requestID: UUID, replyTo: UUID? = nil) async throws -> BackendComment {
        try requireActive()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= 1_000 else {
            throw BackendClientError.message("Write a comment of up to 1,000 characters.")
        }
        guard canComment(on: target) else {
            throw BackendClientError.message("This post is no longer available for comments.")
        }
        let revision = publicContentRevision
        let saved = try await api.addComment(to: target, text: trimmed, requestID: requestID, replyTo: replyTo)
        try requireActive()
        guard revision == publicContentRevision, canComment(on: target) else { throw CancellationError() }
        guard saved.id == requestID, saved.userId == user.id, saved.author.id == user.id, saved.text == trimmed else {
            throw BackendClientError.message("Your comment wasn't confirmed. Please try again.")
        }
        cacheComments((commentThreads[target] ?? []) + [saved], for: target)
        return saved
    }

    private func cacheComments(_ comments: [BackendComment], for target: BackendCommentTarget) {
        var unique: [UUID: BackendComment] = [:]
        for comment in comments where comment.userId == comment.author.id && !blockedUserIDs.contains(comment.userId) {
            unique[comment.id] = comment
            if comment.userId != user.id { applyProfile(comment.author) }
        }
        commentThreads[target] = unique.values.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
        }
        commentThreadRevisions[target, default: 0] += 1
    }

    private func prepareCommentAvatars(_ comments: [BackendComment], for target: BackendCommentTarget,
                                       revision: Int) async {
        var authors: [UUID: BackendUser] = [:]
        for comment in comments where comment.userId != user.id && !blockedUserIDs.contains(comment.userId) {
            if let avatar = comment.author.avatar, localMedia[avatar.id] == nil {
                authors[comment.author.id] = comment.author
            }
        }
        let profiles = Array(authors.values)
        for start in stride(from: 0, to: profiles.count, by: 4) {
            guard isActive, !Task.isCancelled, revision == publicContentRevision, canComment(on: target) else { return }
            let batch = Array(profiles[start..<min(start + 4, profiles.count)])
            await withTaskGroup(of: Void.self) { group in
                for author in batch {
                    group.addTask { try? await self.prepareProfileAvatar(author) }
                }
            }
            guard isActive, !Task.isCancelled, revision == publicContentRevision, canComment(on: target) else { return }
            for author in batch { applyProfile(author) }
            // Text is already visible. A missing photo must never turn a
            // successful comment read into a failed discussion load.
            if let comments = commentThreads[target] { commentThreads[target] = comments }
        }
    }

    func canonicalPlaceID(for sourceID: UUID) -> UUID? { placeAliases[sourceID] }

    /// Directory identities survive the server assigning a canonical POI ID.
    /// This is a Post subject key only; it never turns a Post into a check-in.
    func postLocationIdentity(for placeID: UUID) -> UUID {
        placeAliases.filter { $0.value == placeID }.map(\.key)
            .min { $0.uuidString < $1.uuidString } ?? placeID
    }

    /// The server's stored classification defines the allowed publish radius
    /// for an existing place. Apple may have richer metadata now, but that does
    /// not silently upgrade a legacy canonical place or its publication rules.
    func canonicalPlaceForSelection(_ poi: POI, fromDirectory: Bool = false) -> POI {
        let canonicalID = placeAliases[poi.id] ?? poi.id
        guard knownPlaceIDs.contains(canonicalID) else { return poi }
        let stored = knownMemories.values
            .filter { $0.place?.id == canonicalID && $0.moderationStatus != "local_pending" }
            .max { $0.createdAt < $1.createdAt }?.place
        if fromDirectory, poi.category != .other,
           stored?.sourceId == poi.id, placeAliases[poi.id] == canonicalID {
            selectionDirectoryCategories[canonicalID] = poi.category
        }
        return POI(id: canonicalID, name: stored?.name ?? poi.name,
            coordinate: stored.map { .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
                ?? poi.coordinate,
            category: selectionDirectoryCategories[canonicalID]
                ?? stored.flatMap { POICategory(rawValue: $0.category) } ?? poi.category,
            directoryKind: (stored?.directoryKind).flatMap(POIDirectoryKind.init(rawValue:)))
    }

    /// The upload is unreferenced until the atomic profile PATCH succeeds. A
    /// lost PATCH reply may still have committed: never delete that upload.
    func updateProfile(handle: String, avatarData: Data?) async throws {
        try requireActive()
        guard !isUpdatingProfile else { throw BackendClientError.message("Your profile is already being saved.") }
        guard handle.range(of: "\\A[A-Za-z0-9_]{3,32}\\z", options: .regularExpression) != nil else {
            throw BackendClientError.message("Use 3–32 letters, numbers, or underscores for your username.")
        }
        if let avatarData, avatarData.isEmpty || avatarData.count > 10 * 1024 * 1024 {
            throw BackendClientError.message("Choose a photo smaller than 10 MB.")
        }
        isUpdatingProfile = true
        defer { isUpdatingProfile = false }
        var avatar: BackendMedia?
        if let avatarData {
            let mime = avatarData.starts(with: [137, 80, 78, 71]) ? "image/png" : "image/jpeg"
            avatar = try await api.uploadPhoto(avatarData, mimeType: mime)
            try requireActive()
        }
        let saved = try await api.updateProfile(handle: handle, avatarMediaID: avatar?.id)
        try requireActive()
        guard saved.id == user.id else { throw BackendClientError.message("The server returned a different account. Sign in again.") }
        profileRevision += 1
        invalidateRefresh()
        applyProfile(saved)
        republishUserProjections()
        localState.user = saved
        try? await persistLocalState()
        // Download the normalized server image, never the unprocessed upload.
        // A media refresh failure cannot turn a confirmed profile save into a
        // false failure (or cause a second avatar upload on an automatic retry).
        do {
            try await prepareProfileAvatar(saved)
            try requireActive()
            applyProfile(saved)
            republishUserProjections()
            issue = nil
        } catch {
            if isActive, !(error is CancellationError) {
                issue = "Your profile was saved. Couldn't load the photo; pull to refresh."
            }
        }
    }

    private func invalidateRefresh() {
        refreshGeneration += 1
        refreshTask?.task.cancel()
        refreshTask = nil
        lastRefreshAt = nil
    }

    private func applyProfile(_ profile: BackendUser) {
        profileMetadata[profile.id] = profile
        let identity = User(id: profile.id, handle: profile.handle,
            avatarURL: profile.avatar.flatMap { localMedia[$0.id] })
        users[profile.id] = identity
        if profile.id == user.id { user = identity }
        for id in knownMemories.keys where knownMemories[id]?.ownerId == profile.id {
            knownMemories[id]?.owner = profile
        }
        var updatedOwned = ownedMemories
        var changedOwned = false
        for id in updatedOwned.keys where updatedOwned[id]?.ownerId == profile.id {
            updatedOwned[id]?.owner = profile
            changedOwned = true
        }
        if changedOwned { ownedMemories = updatedOwned }
    }

    private func republishUserProjections() {
        replaceOwnPublicProjection((ownPublicPOIs, ownPublicReels))
        feedPOIs.send(feedPOIs.value)
        feedReels.send(feedReels.value)
        publishFeedRecords()
        publishPostFeed()
    }

    private func replaceOwnPublicProjection(_ snapshot: Snapshot) {
        ownPublicPOIs = snapshot.pois
        ownPublicReels = snapshot.reels
        ownPublicSnapshots.send(snapshot)
    }

    func prepareProfileAvatar(_ profile: BackendUser) async throws {
        if let avatar = profile.avatar { try await prepareMedium(avatar, contentRevision: publicContentRevision) }
    }

    func refresh() async throws {
        if let active = refreshTask {
            try await active.task.value
            return
        }
        let id = UUID()
        let task = Task { try await performRefresh() }
        refreshTask = (id, task)
        defer { if refreshTask?.id == id { refreshTask = nil } }
        try await task.value
    }

    func refreshIfNeeded() async throws {
        guard lastRefreshAt.map({ Date().timeIntervalSince($0) < 20 }) != true else { return }
        try await refresh()
    }

    /// Refresh the head without discarding the older pages somebody is reading.
    func refreshPosts() async throws { try await loadPosts(refresh: true) }

    func loadMorePosts() async throws { try await loadPosts(refresh: false) }

    private func loadPosts(refresh: Bool) async throws {
        try requireActive()
        if let active = postsTask {
            try await active.task.value
            return
        }
        guard refresh || hasMorePosts else { return }
        let id = UUID()
        let generation = postsGeneration
        let revision = publicContentRevision
        let task = Task { try await performPostPages(refresh: refresh, generation: generation, revision: revision) }
        postsTask = (id, task)
        isLoadingPosts = true
        postFeedIssue = nil
        defer {
            if postsTask?.id == id {
                postsTask = nil
                isLoadingPosts = false
            }
        }
        do { try await task.value }
        catch {
            if isActive, generation == postsGeneration, !(error is CancellationError) {
                postFeedIssue = "Couldn't load posts. Tap to retry."
            }
            throw error
        }
    }

    private func performPostPages(refresh: Bool, generation: Int, revision: Int) async throws {
        var expectedRevision = revision
        // A refreshed head can overlap pages already held in memory. Skip at
        // most three duplicate-only pages per request, never crawl all history.
        for _ in 0..<3 {
            let cursor = refresh ? nil : localState.postsNextCursor
            let page = try await api.posts(cursor: cursor)
            try requireActive()
            guard generation == postsGeneration, expectedRevision == publicContentRevision else { throw CancellationError() }
            if !refresh, let next = page.nextCursor,
               next == cursor || postsSeenCursors.contains(next) {
                throw BackendClientError.message("The server returned a repeated page. Please retry.")
            }
            let previousIDs = Set((localState.posts ?? []).map(\.id))
            let incomingIDs = Set(page.items.map(\.id))
            var byID = Dictionary((localState.posts ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            if refresh {
                // A fresh first page is authoritative over the range it covers,
                // not over the unrequested historical tail. Keep ties at an
                // unfinished boundary; the detail gate rechecks them on open.
                let floor = page.items.map(\.activityDate).min()
                let missing = Set(byID.values.filter { row in
                    !incomingIDs.contains(row.id) &&
                    (page.nextCursor == nil || floor.map { row.activityDate > $0 } == true)
                }.map(\.id))
                for id in missing { byID.removeValue(forKey: id) }
                if !missing.isEmpty {
                    publicContentRevision &+= 1
                    expectedRevision = publicContentRevision
                    mapCacheRevision &+= 1
                }
                forgetSharedPostCopies(missing)
            }
            restoreAuthoritativePosts(page.items)
            for record in page.items { byID[record.id] = record }
            localState.posts = publicPostRecords(Array(byID.values))
            // Normal refreshes preserve the old pagination boundary. If a full
            // new head no longer overlaps, traverse from it to avoid a gap.
            if !refresh || localState.postsHasLoadedPage != true || previousIDs.isDisjoint(with: incomingIDs) {
                localState.postsNextCursor = page.nextCursor
                if refresh { postsSeenCursors.removeAll() }
            }
            if !refresh, let cursor { postsSeenCursors.insert(cursor) }
            localState.postsHasLoadedPage = true
            hasMorePosts = localState.postsNextCursor != nil
            let pageRecords = publicPostRecords(page.items)
            remember(pageRecords)
            publishPostFeed()
            let withdrawn = previousIDs.subtracting(Set((localState.posts ?? []).map(\.id)))
            if !withdrawn.isEmpty {
                rebuildLocalProjections()
                publicContentChanges.send(withdrawn)
            }
            // Metadata is shown before even a disk lookup, let alone a download.
            await loadCachedMedia(pageRecords, identity: localState.user)
            try requireActive()
            guard generation == postsGeneration, expectedRevision == publicContentRevision else { throw CancellationError() }
            publishPostFeed()
            try await persistLocalState()
            try requireActive()
            guard generation == postsGeneration, expectedRevision == publicContentRevision else { throw CancellationError() }
            preparePostMedia(pageRecords, generation: generation, revision: expectedRevision)
            if refresh || !hasMorePosts || pageRecords.contains(where: { !previousIDs.contains($0.id) }) { return }
        }
    }

    private func preparePostMedia(_ records: [BackendMemory], generation: Int, revision: Int,
                                  includeVideos: Bool = false) {
        guard !records.isEmpty else { return }
        let id = UUID()
        postMediaTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { postMediaTasks.removeValue(forKey: id) }
            guard isActive, generation == postsGeneration, revision == publicContentRevision else { return }
            do {
                try await prepareMedia(records, includeVideos: includeVideos,
                                       onProgress: { [weak self] in
                    guard let self, isActive, !Task.isCancelled,
                          generation == postsGeneration, revision == publicContentRevision else { return }
                    publishPostFeed()
                })
                guard isActive, !Task.isCancelled,
                      generation == postsGeneration, revision == publicContentRevision else { return }
                publishPostFeed()
            } catch {
                if isActive, generation == postsGeneration, revision == publicContentRevision,
                   !(error is CancellationError), issue == nil {
                    // A missing asset must not gate pagination or make a
                    // next-page retry pretend to retry media. Selecting the
                    // card again retries only its missing cached assets.
                    issue = "Some photos or videos couldn't load. Open the post again to retry."
                }
            }
        }
    }

    /// A fresh viewer-scoped read is required on each new opening. A network
    /// error is not a revocation, but is also not permission to show cached media.
    @discardableResult
    func authorizeSharedPost(_ id: UUID, ownerID: UUID) async throws -> Bool {
        try requireActive()
        guard ownerID != user.id else { return !deletedMemoryIDs.contains(id) }
        return try await readSharedPostForOpening(id, ownerID: ownerID) != nil
    }

    /// Give the mounted card the same audience-scoped row that authorized this
    /// opening, even if its earlier feed/list projection omitted the Bubble.
    func readSharedPostForOpening(_ id: UUID, ownerID: UUID) async throws -> BackendMemory? {
        try requireActive()
        guard ownerID != user.id, !blockedUserIDs.contains(ownerID) else { return nil }
        let revision = publicContentRevision, contacts = contactsGeneration
        func checkSession() throws {
            try requireActive()
            guard revision == publicContentRevision, contacts == contactsGeneration, !Task.isCancelled
            else { throw CancellationError() }
        }
        do {
            let row = try await api.memory(id: id)
            try checkSession()
            guard row.id == id, row.ownerId == ownerID, row.owner.id == ownerID,
                  row.kind == "reel", Self.isPubliclyVisible(row) else {
                await discardSharedPosts([id])
                return nil
            }
            restoreAuthoritativePosts([row])
            remember([row])
            return row
        } catch let BackendClientError.http(status, _, _) where [403, 404, 410].contains(status) {
            try checkSession()
            await discardSharedPosts([id])
            return nil
        }
    }

    func verifyPost(memoryID: UUID) async throws {
        try requireActive()
        guard postFeedRecords.value.contains(where: { $0.id == memoryID }) else { return }
        let generation = postsGeneration
        let revision = publicContentRevision
        do {
            let record = try await api.memory(id: memoryID)
            try requireActive()
            guard generation == postsGeneration, revision == publicContentRevision else { throw CancellationError() }
            guard record.id == memoryID else { throw BackendClientError.message("Couldn't check this post. Please try again.") }
            guard !publicPostRecords([record]).isEmpty else {
                await discardSharedPosts([memoryID])
                return
            }
            guard localState.posts?.contains(where: { $0.id == memoryID }) == true else { return }
            localState.posts = localState.posts?.map { $0.id == memoryID ? record : $0 }
            remember([record])
            publishPostFeed()
            try await persistLocalState()
            guard generation == postsGeneration, revision == publicContentRevision else { return }
            preparePostMedia([record], generation: generation, revision: revision, includeVideos: true)
        } catch let BackendClientError.http(status, _, _) where [403, 404, 410].contains(status) {
            guard isActive, generation == postsGeneration, revision == publicContentRevision else { throw CancellationError() }
            await discardSharedPosts([memoryID])
        } catch {
            // A transient failure is not evidence that a cached post is private.
            throw error
        }
    }

    private func restoreAuthoritativePosts(_ rows: [BackendMemory]) {
        let restored = Set(rows.lazy.filter { $0.kind == "reel" && Self.isPubliclyVisible($0) }.map(\.id))
            .intersection(withdrawnPostIDs)
        guard !restored.isEmpty else { return }
        withdrawnPostIDs.subtract(restored)
        restoredSharedPosts.send(restored)
    }

    private func forgetSharedPostCopies(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        withdrawnPostIDs.formUnion(ids)
        localState.posts?.removeAll { ids.contains($0.id) }
        localState.feed.removeAll { ids.contains($0.id) }
        localState.profile.removeAll { ids.contains($0.id) }
        for id in ids {
            if knownMemories[id]?.ownerId != user.id { knownMemories.removeValue(forKey: id) }
            commentThreads.removeValue(forKey: .memory(id))
        }
    }

    private func discardSharedPosts(_ ids: Set<UUID>) async {
        publicContentRevision &+= 1
        mapCacheRevision &+= 1
        invalidateRefresh()
        invalidatePostReads()
        forgetSharedPostCopies(ids)
        rebuildLocalProjections()
        publicContentChanges.send(ids)
        try? await persistLocalState()
    }

    private func invalidatePostReads() {
        postsGeneration += 1
        postsTask?.task.cancel()
        postsTask = nil
        isLoadingPosts = false
        for task in postMediaTasks.values { task.cancel() }
        postMediaTasks.removeAll()
    }

    private func performRefresh() async throws {
        try requireActive()
        Task { [weak self] in await self?.prepareRoadVideoCapability() }
        // This independent read must never turn an unavailable Post endpoint
        // into a failed login or prevent POI stories/archive from refreshing.
        Task { [weak self] in try? await self?.refreshPosts() }
        let mapRevision = mapCacheRevision
        refreshGeneration += 1
        let generation = refreshGeneration
        let identityRevision = profileRevision
        let contentRevision = publicContentRevision
        // Commit projections only after all required reads succeeded. A failed
        // refresh must not replace a good archive with an empty screen.
        async let archiveRead = api.allMemories(path: "/v1/me/memories")
        async let profileRead = api.allMemories(path: "/v1/users/\(user.id.uuidString)/memories")
        async let feedRead = api.allMemories(path: "/v1/feed")
        async let identityRead = api.me()
        let (mine, ownPublic, feed, identity) = try await (archiveRead, profileRead, feedRead, identityRead)
        guard identity.id == user.id else { throw BackendClientError.message("The server returned a different account. Sign in again.") }
        try requireActive()
        guard generation == refreshGeneration else { return }
        if identityRevision == profileRevision, !isUpdatingProfile { applyProfile(identity) }
        localState.user = profileMetadata[user.id] ?? identity
        localState.mine = currentRecords(mine)
        localState.organizerHiddenPostIDs?.subtract(mine.map(\.id))
        organizerArchiveGeneration += 1
        if contentRevision == publicContentRevision { restoreAuthoritativePosts(feed + ownPublic) }
        localState.profile = currentRecords(ownPublic, publicOnly: true)
        localState.feed = currentRecords(feed, publicOnly: true)
        restoreMapEligibility(from: localState.feed + localState.profile, ifRevision: mapRevision)
        let records = localState.mine + localState.profile + localState.feed
        remember(records)
        publishFeedRecords()
        await loadCachedMedia(records, identity: localState.user)
        try requireActive()
        guard generation == refreshGeneration else { return }
        rebuildLocalProjections()
        try await persistLocalState()
        lastRefreshAt = .now
        issue = nil
        if !(localState.poiFeedbackQueue ?? []).isEmpty {
            await refreshPOIFeedbackCapability(retryRejected: true)
            startPendingSync()
        }
        // Metadata is already visible and durable. A missing image is not a
        // failed login or an empty archive; media fills in without blocking UI.
        var unpublishedMediaIDs = Set(records.flatMap(\.attachedMedia).map(\.id)
            + records.filter { $0.ownerId != user.id }.compactMap { $0.owner.avatar?.id })
            .filter { localMedia[$0] == nil }
        do {
            try await prepareProfileAvatar(identity)
            try requireActive()
            guard generation == refreshGeneration else { return }
            if identityRevision == profileRevision, !isUpdatingProfile { applyProfile(localState.user) }
            try await prepareMedia(records, includeVideos: false, onMediaProgress: { [weak self] mediaIDs in
                guard let self, isActive, !Task.isCancelled, generation == refreshGeneration else { return }
                rebuildLocalProjections(hydratedMediaIDs: mediaIDs)
                unpublishedMediaIDs.subtract(mediaIDs)
            })
        } catch {
            if isActive, !(error is CancellationError) { issue = "Some photos or videos couldn't load. They will retry when you refresh." }
        }
        try requireActive()
        guard generation == refreshGeneration else { return }
        if identityRevision == profileRevision, !isUpdatingProfile { applyProfile(localState.user) }
        // Each successful media batch already committed its affected scopes.
        // Identity is independently published above, so no duplicate full
        // archive/profile rebuild is needed at the end of hydration.
        // A fatal download can interrupt a batch after a sibling succeeded;
        // publish only those otherwise uncommitted assets on that error path.
        rebuildLocalProjections(hydratedMediaIDs: unpublishedMediaIDs.filter { localMedia[$0] != nil })
    }

    func loadProfile(userID: UUID, onUpdate: ((Snapshot) -> Void)? = nil) async throws -> Snapshot {
        try requireActive()
        let mapRevision = mapCacheRevision
        if blockedUserIDs.contains(userID) { return ([], []) }
        let identityRevision = profileRevision
        let contentRevision = publicContentRevision
        async let recordsRead = api.allMemories(path: "/v1/users/\(userID.uuidString)/memories")
        async let identityRead = api.profile(userID: userID)
        let (records, identity) = try await (recordsRead, identityRead)
        guard identity.id == userID else { throw BackendClientError.message("The server returned a different profile.") }
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        if userID != user.id { profileMetadata[userID] = identity }
        restoreAuthoritativePosts(records)
        let visible = currentRecords(records, publicOnly: true)
        if restoreMapEligibility(from: visible, ifRevision: mapRevision) {
            try? await persistLocalState()
            try requireActive()
            guard contentRevision == publicContentRevision else { throw CancellationError() }
        }
        remember(visible)
        await loadCachedMedia(visible, identity: identity)
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        if userID != user.id || (identityRevision == profileRevision && !isUpdatingProfile) { applyProfile(identity) }
        onUpdate?(project(visible))
        try await prepareProfileAvatar(identity)
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        if userID != user.id || (identityRevision == profileRevision && !isUpdatingProfile) { applyProfile(identity) }
        try await prepareMedia(visible, onProgress: { [weak self] in
            guard let self, isActive, !Task.isCancelled, contentRevision == publicContentRevision else { return }
            onUpdate?(project(currentRecords(visible, publicOnly: true)))
        })
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        if userID != user.id || (identityRevision == profileRevision && !isUpdatingProfile) { applyProfile(identity) }
        return project(currentRecords(records, publicOnly: true))
    }

    /// Read only the caller's already-authorized scope. In particular this
    /// never fills a map or public profile with private archive records.
    func cachedSnapshot(for memoryIDs: [UUID], publicOnly: Bool = false) -> Snapshot {
        project(cachedRecords(for: memoryIDs, publicOnly: publicOnly))
    }

    /// Metadata for an already-visible scope, including media slots whose bytes
    /// are still downloading. Never discovers additional records or history.
    func cachedRecords(for memoryIDs: [UUID], publicOnly: Bool = false) -> [BackendMemory] {
        guard isActive else { return [] }
        return currentRecords(memoryIDs.compactMap { knownMemories[$0] }, publicOnly: publicOnly)
            .filter { $0.ownerId == user.id || Self.isPubliclyVisible($0) }
            .filter { record in record.kind != "road" || roadRecords.value.contains { $0.id == record.id } }
    }

    /// Immediate, bounded preview of the visits already supplied by a public
    /// map pin. No networking, disk reads or discovery of other cached history.
    /// This is not a history page: the first authoritative page still loads
    /// from its original cursor and replaces the preview.
    func publicMapPlacePreview(_ place: RatedPOI) -> RatedPOI? {
        guard isActive else { return nil }
        let ids = Array(Set(place.checkIns.map(\.id)))
        let records = cachedRecords(for: ids, publicOnly: true)
            .filter { $0.kind == "poi" && $0.place?.id == place.id && !mapExcludedMemoryIDs.contains($0.id) }
            .sorted { $0.activityDate == $1.activityDate
                ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate }
            .prefix(12)
        return project(Array(records)).pois.first { $0.id == place.id }
    }

    /// Read-only readiness for one authorized memory, including attached Bubble
    /// media. Empty media is ready only for a known, still-visible record.
    func hasPreparedMedia(for memoryID: UUID) -> Bool {
        guard isActive, let known = knownMemories[memoryID],
              let record = currentRecords([known]).first,
              record.ownerId == user.id || Self.isPubliclyVisible(record) else { return false }
        return record.attachedMedia.allSatisfy { localMedia[$0.id] != nil }
    }

    /// Full videos belong to a visible card, not to opening the app. Call with
    /// the current memory and, at most, its next neighbor. IDs are exact visits
    /// or Posts, never a shared place ID. Bubble media remains attached to its
    /// authorized parent and is never registered as independent records.
    @discardableResult
    func ensureMedia(for memoryIDs: [UUID]) async throws -> Snapshot {
        try requireActive()
        let revision = publicContentRevision
        let records = currentRecords(memoryIDs.compactMap { knownMemories[$0] })
            .filter { $0.kind != "road" && ($0.ownerId == user.id || Self.isPubliclyVisible($0)) }
        guard !records.isEmpty else { return ([], []) }
        // Explicitly opening a Post also prepares its published Bubble, just
        // as before; this never happens from the passive startup refresh.
        let mediaIDs = Set(records.flatMap(\.attachedMedia).map(\.id))
        let missingIDs = mediaIDs.filter { localMedia[$0] == nil }
        guard !missingIDs.isEmpty else { return project(records) }
        let changedRecordIDs = Set(records.map(\.id))
        try await prepareMedia(records, includeVideos: true,
                               onMediaProgress: { [weak self] hydratedIDs in
            guard let self, isActive, !Task.isCancelled, revision == publicContentRevision else { return }
            let changed = hydratedIDs.intersection(missingIDs)
            guard !changed.isEmpty else { return }
            rebuildLocalProjections(hydratedMediaIDs: changed)
            mediaContentChanges.send(changedRecordIDs)
        })
        try requireActive()
        guard revision == publicContentRevision else { throw CancellationError() }
        return project(records)
    }

    struct PlaceHistoryPage {
        let placeID: UUID
        let place: RatedPOI?
        let nextCursor: String?
        let revision: Int
        fileprivate let scopeID: UUID
        fileprivate let records: [BackendMemory]
        fileprivate let requestedCursors: Set<String>
    }

    /// Each deliberate request appends at most 12 public visits by place ID.
    /// Only that page's media is prepared; older pages require another action.
    /// History never enters the Feed or adopts a partial viewport fallback.
    func loadPlaceHistory(placeID: UUID, after previous: PlaceHistoryPage? = nil,
                          includeVideos: Bool = true,
                          onUpdate: ((PlaceHistoryPage) -> Void)? = nil) async throws -> PlaceHistoryPage {
        try requireActive()
        let revision = publicContentRevision
        if let previous {
            guard previous.placeID == placeID, previous.revision == revision,
                  previous.scopeID == placeHistoryScopeID else { throw CancellationError() }
            guard previous.nextCursor != nil else { return previous }
        }
        let cursor = previous?.nextCursor
        let page = try await api.placeMemories(placeID: placeID, cursor: cursor)
        try requireActive()
        guard revision == publicContentRevision else { throw CancellationError() }
        var requestedCursors = previous?.requestedCursors ?? []
        if let cursor { requestedCursors.insert(cursor) }
        guard page.nextCursor.map({ !$0.isEmpty && !requestedCursors.contains($0) }) ?? true else {
            throw BackendClientError.message("The server returned a repeated page. Please retry.")
        }
        // Reject malformed cross-place responses rather than showing another
        // place's visits under the requested place name.
        guard page.items.allSatisfy({ $0.kind == "poi" && $0.place?.id == placeID }) else {
            throw BackendClientError.message("Couldn't load this place. Please try again.")
        }
        let newRecords = currentRecords(page.items, publicOnly: true)
        let incomingIDs = Set(page.items.map(\.id))
        let priorRecords = (previous?.records ?? []).filter { !incomingIDs.contains($0.id) }
        let visible = currentRecords(priorRecords + newRecords, publicOnly: true)
        remember(newRecords)
        await loadCachedMedia(newRecords, identity: localState.user)
        try requireActive()
        guard revision == publicContentRevision else { throw CancellationError() }
        func snapshot() -> PlaceHistoryPage {
            let records = currentRecords(visible, publicOnly: true)
            return PlaceHistoryPage(placeID: placeID,
                place: project(records).pois.first { $0.id == placeID }, nextCursor: page.nextCursor,
                revision: revision, scopeID: placeHistoryScopeID,
                records: records, requestedCursors: requestedCursors)
        }
        onUpdate?(snapshot())
        try await prepareMedia(newRecords, includeVideos: includeVideos, onProgress: { [weak self] in
            guard let self, isActive, !Task.isCancelled, revision == publicContentRevision else { return }
            onUpdate?(snapshot())
        })
        try requireActive()
        guard revision == publicContentRevision else { throw CancellationError() }
        return snapshot()
    }

    /// An authorized metadata page remains useful when a later photo
    /// or video cannot download. Permission failures and invalidated reads are
    /// different: neither may retain an older place under a verified label.
    static func canRetainVerifiedPlaceHistory(after error: Error, hasVerifiedMetadata: Bool,
                                               requestRevision: Int, currentRevision: Int,
                                               isActive: Bool) -> Bool {
        guard hasVerifiedMetadata, isActive, requestRevision == currentRevision,
              !(error is CancellationError) else { return false }
        if let clientError = error as? BackendClientError {
            switch clientError {
            case .unauthorized, .publishPending:
                return false
            case let .http(status, _, _):
                return status == 408 || status == 429 || status >= 500
            case .message:
                // URLSession transport errors are intentionally wrapped in a
                // user-safe message. Only allow this after metadata succeeded.
                return true
            }
        }
        // This stage can also fail while decoding a local video poster or
        // writing media to the cache. That does not revoke the public records.
        return true
    }

    func loadMap(_ region: MKCoordinateRegion, includeVideos: Bool = true,
                 onUpdate: ((Snapshot) -> Void)? = nil) async throws -> Snapshot {
        try requireActive()
        let mapRevision = mapCacheRevision
        let previouslyKnownIDs = Set(knownMemories.keys)
        func wrapped(_ longitude: Double) -> Double {
            var value = longitude
            while value > 180 { value -= 360 }
            while value < -180 { value += 360 }
            return value
        }
        let halfWidth = min(180, region.span.longitudeDelta / 2)
        let south = max(-90, region.center.latitude - region.span.latitudeDelta / 2)
        let north = min(90, region.center.latitude + region.span.latitudeDelta / 2)
        let west = halfWidth == 180 ? -180 : wrapped(region.center.longitude - halfWidth)
        let east = halfWidth == 180 ? 180 : wrapped(region.center.longitude + halfWidth)
        func isInViewport(_ record: BackendMemory) -> Bool {
            let coordinate = record.place?.coordinate ?? record.location
            let inLongitude = west <= east ? (west...east).contains(coordinate.longitude)
                : coordinate.longitude >= west || coordinate.longitude <= east
            return (south...north).contains(coordinate.latitude) && inLongitude
        }
        let records: [BackendMemory]
        let footprints: [BackendPlace]
        do { (records, footprints) = try await api.memoryCollection(path: "/v1/map/memories?west=\(west)&east=\(east)&south=\(south)&north=\(north)") }
        catch {
            try requireActive()
            let mayUseCache: Bool
            switch error {
            case BackendClientError.message: mayUseCache = true
            case let BackendClientError.http(status, _, _): mayUseCache = status >= 500
            default: mayUseCache = false
            }
            guard mayUseCache else { throw error }
            return project(currentMapRecords(Array(knownMemories.values)).filter(isInViewport))
        }
        try requireActive()
        // A GET may have started before a withdrawal. Reconcile that response
        // against today's private/deleted/blocked overrides before starting a
        // media operation, preserving the filtered-return contract. From this
        // point on, a newer withdrawal cancels every progressive update.
        let contentRevision = publicContentRevision
        if mapRevision == mapCacheRevision { restoreAuthoritativePosts(records) }
        let visible = currentRecords(records, publicOnly: true)
        // allMemories exhausts nextCursor before returning. A failed/partial
        // page never reaches this replacement, and absence only affects this
        // viewport's map eligibility, never the person's archive or profile.
        if mapRevision == mapCacheRevision {
            let returnedIDs = Set(visible.map(\.id))
            let absentIDs = Set(knownMemories.values.filter {
                previouslyKnownIDs.contains($0.id) && Self.isPubliclyVisible($0)
                    && isInViewport($0) && !returnedIDs.contains($0.id)
            }.map(\.id))
            mapExcludedMemoryIDs.formUnion(absentIDs)
            mapExcludedMemoryIDs.subtract(returnedIDs)
            mapCacheRevision += 1
            try? await persistLocalState()
            try requireActive()
            guard contentRevision == publicContentRevision else { throw CancellationError() }
        }
        remember(visible)
        await loadCachedMedia(visible, identity: localState.user)
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        let known = Set(visible.compactMap { $0.place?.id })
        let pins: [RatedPOI] = footprints.filter { !known.contains($0.id) }.map {
            .bookmarkedLandmark(.init(id: $0.id, name: $0.name,
                coordinate: .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude),
                category: POICategory(rawValue: $0.category) ?? .other))
        }
        func snapshot(_ store: BackendStore) -> Snapshot {
            let content = store.project(store.currentMapRecords(visible))
            return (content.pois + pins, content.reels)
        }
        onUpdate?(snapshot(self))
        try await prepareMedia(visible, includeVideos: includeVideos, onProgress: { [weak self] in
            guard let self, isActive, !Task.isCancelled, contentRevision == publicContentRevision else { return }
            onUpdate?(snapshot(self))
        })
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        return snapshot(self)
    }

    /// A POI row groups visits. The menu offers each of this person's visits
    /// separately so a place-level action can never withdraw someone else's post.
    func manageableMemories(for reference: JourneyFolder.MemberReference) -> [BackendMemory] {
        manageableMemories(for: reference, records: ownedMemories, ownerID: user.id)
    }

    /// Menus need content/ownership changes, not the store's byte-level upload
    /// progress. Use the emitted records: @Published sends before storage changes.
    func manageableMemoriesPublisher(for reference: JourneyFolder.MemberReference, memoryID: UUID? = nil) -> AnyPublisher<[BackendMemory], Never> {
        $ownedMemories.combineLatest($user.map(\.id).removeDuplicates())
            .map { [weak self] records, ownerID -> [BackendMemory] in
                guard let self else { return [] }
                // A profile row is one memory, including when several visits share a pin.
                // Look it up directly rather than scanning all visits at that place.
                if let memoryID {
                    guard let record = records[memoryID], record.ownerId == ownerID,
                          !self.deletedMemoryIDs.contains(memoryID) else { return [] }
                    switch reference {
                    case .reel(let id) where record.kind == "reel" && record.id == id: return [record]
                    case .poi(let id) where record.kind == "poi" && record.place?.id == id: return [record]
                    default: return []
                    }
                }
                return self.manageableMemories(for: reference, records: records, ownerID: ownerID)
            }
            .eraseToAnyPublisher()
    }

    private func manageableMemories(for reference: JourneyFolder.MemberReference,
                                    records: [UUID: BackendMemory], ownerID: UUID) -> [BackendMemory] {
        let matches: [BackendMemory]
        switch reference {
        case let .reel(id):
            matches = records[id].map { $0.kind == "reel" ? [$0] : [] } ?? []
        case let .poi(id):
            matches = records.values.filter { $0.kind == "poi" && $0.place?.id == id }
        }
        return matches.filter { $0.ownerId == ownerID && !deletedMemoryIDs.contains($0.id) }
            .sorted { $0.activityDate > $1.activityDate }
    }

    func makePrivate(memoryID: UUID) async throws {
        let original = try beginMemoryMutation(memoryID)
        let feedbackRevision = confirmedPOIFeedbackRevisions[memoryID, default: 0]
        defer { pendingMemoryMutations.remove(memoryID) }
        var saved = try await api.makeMemoryPrivate(id: memoryID)
        try requireActive()
        guard saved.id == memoryID, saved.ownerId == user.id, saved.visibility == "private" else {
            throw BackendClientError.message("The server didn't confirm this post is private. Please refresh and retry.")
        }
        if confirmedPOIFeedbackRevisions[memoryID, default: 0] != feedbackRevision {
            // A feedback PUT can finish while an older privacy PATCH response
            // is still travelling. Preserve its newer confirmed field only.
            saved.feedback = knownMemories[memoryID]?.feedback
        }
        privateOverrides[memoryID] = saved
        ownedMemories[memoryID] = applyingPendingPOIFeedback(to: saved)
        knownMemories[memoryID] = saved
        finishMemoryMutation(original, deleted: false)
        try? await persistLocalState()
        // Keep the existing private archive record, with its new visibility.
        let privateProjection = project([saved])
        if let reel = privateProjection.reels.first,
           archive.privateReels.contains(where: { $0.id == memoryID }) {
            archive.saveReel(reel, audience: .privateMyMap)
        }
        await refreshAfterMemoryMutation()
    }

    func editableCheckIn(id: UUID) async throws -> BackendMemory {
        try requireActive()
        guard !localState.queued.contains(where: { $0.id == id }),
              !pendingPOIFeedbackIDs.contains(id) else {
            throw BackendClientError.message("Let this check-in finish syncing, then try again.")
        }
        let memory = try await api.memory(id: id)
        try requireActive()
        guard memory.kind == "poi", memory.ownerId == user.id, !deletedMemoryIDs.contains(id) else {
            throw BackendClientError.message("Only your own check-ins can be edited.")
        }
        guard memory.editRevision != nil else {
            throw BackendClientError.message("Check-in editing isn't available on this server yet.")
        }
        return memory
    }

    func editCheckIn(_ baseline: BackendMemory, newPlace: POI?, visibility: String, feeling: String) async throws {
        let id = baseline.id
        let original = try beginMemoryMutation(id)
        defer { pendingMemoryMutations.remove(id) }
        guard let revision = baseline.editRevision, baseline.ownerId == user.id, original.kind == "poi",
              !localState.queued.contains(where: { $0.id == id }), !pendingPOIFeedbackIDs.contains(id) else {
            throw BackendClientError.message("Let this check-in finish syncing, then reopen it.")
        }
        var changes = BackendCheckInEdit(expectedRevision: revision)
        if visibility != baseline.visibility { changes.visibility = visibility }
        let previousFeeling = baseline.feedback?.endorsement ?? baseline.feedback?.customEmoji ?? ""
        if feeling != previousFeeling { changes.feeling = feeling; changes.expectedFeeling = previousFeeling }
        if let newPlace {
            let selected = canonicalPlaceForSelection(newPlace)
            let origin = CLLocationCoordinate2D(latitude: baseline.location.latitude, longitude: baseline.location.longitude)
            guard POISelectionPolicy.distance(from: origin, to: selected.coordinate) <= POISelectionPolicy.searchRadius else {
                throw BackendClientError.message("Choose a place within 500 m of the original check-in.")
            }
            if selected.id != baseline.place?.id {
                if knownPlaceIDs.contains(selected.id) { changes.placeId = selected.id }
                else { changes.place = .init(name: selected.name, category: selected.category.rawValue,
                    coordinate: .init(latitude: selected.coordinate.latitude, longitude: selected.coordinate.longitude),
                    sourceId: newPlace.id, directoryKind: selected.directoryKind?.rawValue) }
            }
        }
        guard changes.place != nil || changes.placeId != nil || changes.visibility != nil || changes.feeling != nil else { return }
        let saved = try await api.editCheckIn(id: id, changes: changes)
        try requireActive()
        guard saved.id == id, saved.ownerId == user.id, saved.kind == "poi", saved.visibility == visibility,
              saved.editRevision == revision + 1, saved.createdAt == baseline.createdAt else {
            throw BackendClientError.message("Couldn't confirm the update. Reopen this check-in.")
        }
        privateOverrides[id] = saved.visibility == "private" ? saved : nil
        mapCacheRevision += 1
        if Self.isPubliclyVisible(saved) { mapExcludedMemoryIDs.remove(id) }
        remember([saved])
        localState.mine.removeAll { $0.id == id }
        localState.mine.append(saved)
        localState.profile.removeAll { $0.id == id }
        localState.feed.removeAll { $0.id == id }
        if Self.isPubliclyVisible(saved) {
            localState.profile.append(saved)
            if Self.publicExpiry(for: saved) > Date() { localState.feed.append(saved) }
        }
        finishMemoryMutation(original, deleted: false, stillPublicCheckIn: Self.isPubliclyVisible(saved))
        rebuildLocalProjections()
        try? await persistLocalState()
    }

    // MARK: - Private map editor network bridge

    var privateMapEditorNamespace: String {
        let server = SHA256.hash(data: Data(api.baseURL.absoluteString.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(user.id.uuidString).\(server)"
    }

    /// Explicit evidence only. Missing rows in a partial/history read are not tombstones.
    var privateMapEditorDeletedIDs: Set<UUID> { deletedMemoryIDs }

    var privateMapEditorUnavailableIDs: Set<UUID> {
        let unavailable = currentRecords(Array(knownMemories.values)).filter {
            !isWritablePrivatePost($0)
        }.map(\.id)
        return Set(unavailable).union(deletedMemoryIDs).union(localState.queued.map(\.id)).union(pendingInputs.keys)
            .union(localState.organizerHiddenPostIDs ?? [])
    }

    private func isWritablePrivatePost(_ row: BackendMemory) -> Bool {
        isOrganizerPost(row) && row.visibility == "private" &&
            (row.cluster == nil || editableLegacyMemberIDs(in: row) != nil)
    }

    func editableLegacyMemberIDs(in row: BackendMemory) -> [UUID]? {
        guard supportsLegacyBubbleEditing, isOrganizerPost(row), let revision = row.editRevision, revision >= 0 else { return nil }
        return validatedCluster(in: row)?.members.map(\.id)
    }

    /// Reading a cached, verified owner snapshot doesn't require network
    /// availability or the separate capability to change its membership.
    func readableOwnerLegacyMemberIDs(in row: BackendMemory) -> [UUID]? {
        guard isActive, isOrganizerPost(row), row.visibility == "private" || supportsSharedPostEditing,
              !deletedMemoryIDs.contains(row.id), !blockedUserIDs.contains(row.ownerId),
              localState.organizerHiddenPostIDs?.contains(row.id) != true else { return nil }
        return validatedCluster(in: row)?.members.map(\.id)
    }

    /// Take original member identity, metadata and media from the owner's parent,
    /// not a search of current standalone memories. A deleted source can still
    /// have a perfectly valid owner snapshot.
    func ownerLegacyBubbleItems(parentID: UUID, memberIDs: Set<UUID>? = nil) -> [MapPostInlineMember] {
        guard let parent = ownedMemories[parentID], readableOwnerLegacyMemberIDs(in: parent) != nil,
              let cluster = parent.cluster else { return [] }
        let members = memberIDs.map { ids in cluster.members.filter { ids.contains($0.id) } } ?? cluster.members
        let records = project(members.map { member in
            var frozen = member
            frozen.cluster = nil
            return frozen
        }, applyPendingFeedback: false)
        return MapPostInlineMember.ownItems(snapshot: .init(pois: records.pois, reels: records.reels, bubbles: [], folders: []),
            owner: user.id, excluding: parentID, confirmed: Set(members.map(\.id)))
    }

    /// Reading or editing the parent must not fetch up to fifty unrelated videos.
    /// The server authorizes a frozen page's media via the parent, not its live source.
    func hydrateOwnerLegacyPage(parentID: UUID, memberID: UUID?) async throws {
        try requireActive()
        guard let parent = ownedMemories[parentID], readableOwnerLegacyMemberIDs(in: parent) != nil,
              let cluster = parent.cluster else { throw CancellationError() }
        let media: [BackendMedia]
        if let memberID {
            guard let member = cluster.members.first(where: { $0.id == memberID }) else { throw CancellationError() }
            media = member.media
        } else { media = parent.media }
        let revision = publicContentRevision
        for item in media where localMedia[item.id] == nil {
            try Task.checkCancellation()
            try await prepareMedium(item, contentRevision: revision)
        }
    }

    /// The parent of a local draft need not exist online yet. The selected
    /// member must still be ours. Never hydrate a child Post's attached Bubble.
    func hydrateOwnerInlinePage(parentID: UUID, memberID: UUID) async throws -> Bool {
        try requireActive()
        guard memberID != parentID, confirmedInlineMemberIDs(matching: [memberID]).contains(memberID), let row = ownedMemories[memberID] else { return false }
        let revision = publicContentRevision
        for medium in row.media where localMedia[medium.id] == nil {
            try Task.checkCancellation()
            try await prepareMedium(medium, contentRevision: revision)
        }
        try requireActive()
        try Task.checkCancellation()
        return confirmedInlineMemberIDs(matching: [memberID]).contains(memberID)
    }

    func ownerInlineBubbleItems(parentID: UUID, memberIDs: Set<UUID>) -> [MapPostInlineMember] {
        guard !memberIDs.isEmpty else { return [] }
        let allowed = confirmedInlineMemberIDs(matching: memberIDs).subtracting([parentID])
        let rows = allowed.compactMap { id -> BackendMemory? in
            guard var row = ownedMemories[id], row.ownerId == user.id, row.owner.id == user.id else { return nil }
            row.cluster = nil; row.inlineBubbles = nil; row.inlinePlaceCategories = nil
            return row
        }
        let value = project(rows, applyPendingFeedback: false)
        return MapPostInlineMember.ownItems(snapshot: .init(pois: value.pois, reels: value.reels, bubbles: [], folders: []),
            owner: user.id, excluding: parentID, confirmed: allowed)
    }

    /// Explicit Retry only. The owner archive, rather than individual public
    /// GETs, is authoritative about which memories are still in their library.
    /// Read metadata, enrich only the requested rows; no media, feed, or write request.
    func retryOwnerBubbleMetadata(ids: Set<UUID>) async throws -> Set<UUID> {
        try requireActive()
        let revision = publicContentRevision, archiveGeneration = organizerArchiveGeneration
        let archive = try await api.allMemories(path: "/v1/me/memories")
        try requireActive()
        try Task.checkCancellation()
        guard revision == publicContentRevision, archiveGeneration == organizerArchiveGeneration else { throw CancellationError() }
        let rows = currentRecords(archive.filter {
            ids.contains($0.id) && $0.ownerId == user.id && $0.owner.id == user.id
        })
        let returned = Set(rows.map(\.id))
        localState.mine.removeAll { returned.contains($0.id) }
        localState.mine.append(contentsOf: rows)
        remember(rows)
        return returned
    }

    /// The durable editor checks this before uploading new assets to an older
    /// server. Offline/unsupported intents remain local; publishing is unchanged.
    @discardableResult
    func preparePrivateMapEditor() async throws -> Bool {
        try requireActive()
        let capabilities = try await api.postLocationCapabilities()
        try requireActive()
        let supported = capabilities.features?.privatePostEditing == true
        supportsPrivateMapEditing = supported
        supportsPostLocationOrganizing = capabilities.features?.postLocationOrganizing == true
        applyPublicationCapabilities(capabilities)
        return supported
    }

    private func applyPublicationCapabilities(_ capabilities: BackendAPI.PostLocationCapabilities) {
        supportsPostPublication = capabilities.features?.postPublication == true
        supportsPostFriendsAudience = capabilities.features?.postFriendsAudience == true
        supportsPostCompletion = capabilities.features?.postCompletion == true
        supportsPostLikes = capabilities.features?.postLikes == true
        supportsPostTitles = capabilities.features?.postTitles == true
        supportsSharedPostEditing = capabilities.features?.sharedPostEditing == true
        supportsBubblePostWithdrawal = capabilities.features?.bubblePostWithdrawal == true
        let inlineAvailable = capabilities.features?.inlinePostBubbles == true
        let legacyAvailable = capabilities.features?.legacyBubbleEditing == true
        if inlineAvailable != supportsInlinePostBubbles || legacyAvailable != supportsLegacyBubbleEditing {
            supportsInlinePostBubbles = inlineAvailable
            supportsLegacyBubbleEditing = legacyAvailable
            organizerArchiveChanges.send(())
        }
    }

    /// The private archive also contains the owner's public Posts. Never infer
    /// editing permission from archive membership or a missing media download.
    var privateMapEditorRecords: [BackendPrivateMapEditorRecord] {
        organizerMapEditorRecords.filter { isWritablePrivatePost($0.memory) }
    }

    /// IDs come from confirmed private archive rows, never a map landmark or a local upload.
    var ownInlineBubbleMemberIDs: Set<UUID> {
        confirmedInlineMemberIDs(matching: nil)
    }

    private func confirmedInlineMemberIDs(matching wanted: Set<UUID>?) -> Set<UUID> {
        guard isActive else { return [] }
        let excluded = deletedMemoryIDs.union(localState.queued.map(\.id)).union(pendingInputs.keys)
            .union(localState.organizerHiddenPostIDs ?? [])
        let rows = wanted.map { ids in localState.mine.filter { ids.contains($0.id) } } ?? localState.mine
        return Set(currentRecords(rows).lazy.filter { row in
            row.ownerId == self.user.id && row.owner.id == self.user.id && !excluded.contains(row.id)
                && (row.kind == "reel" || row.kind == "poi" && row.place != nil)
                && row.roadTrace == nil && (row.moderationStatus == nil || row.moderationStatus == "approved")
        }.map(\.id))
    }

    /// This is a link, not an embedded snapshot: reauthorize both ends of the
    /// link rather than using knownMemories or expanding the owner's archive.
    func readInlineBubbleMembers(parentID: UUID, offset: Int, requestedIDs: [UUID],
                                 selecting selectedID: UUID? = nil) async throws -> [BackendMemory] {
        try requireActive()
        guard !requestedIDs.isEmpty, requestedIDs.count <= MapPostInlineBubble.maxMembers else { return [] }
        let revision = publicContentRevision, contacts = contactsGeneration
        let parent = try await api.memory(id: parentID)
        func checkSession() throws {
            try requireActive()
            guard revision == publicContentRevision, contacts == contactsGeneration else { throw CancellationError() }
        }
        try checkSession()
        guard parent.id == parentID, parent.kind == "reel", parent.ownerId == parent.owner.id,
              !deletedMemoryIDs.contains(parentID), !blockedUserIDs.contains(parent.ownerId),
              Self.isPubliclyVisible(parent) else { return [] }
        let groupIDs = Self.inlineMemberIDs(in: parent.inlineBubbles ?? [], at: offset, matching: requestedIDs)
        // Recheck the entire tapped group's identity even when fetching bytes
        // for just one page. A neighboring group can contain the same visit.
        let memberIDs = selectedID.map { id in groupIDs.filter { $0 == id } } ?? groupIDs
        var rows: [UUID: BackendMemory] = [:]
        for start in stride(from: 0, to: memberIDs.count, by: 4) {
            let batch = memberIDs[start..<min(start + 4, memberIDs.count)]
            try await withThrowingTaskGroup(of: BackendMemory?.self) { group in
                for id in batch where id != parentID {
                    group.addTask { try await self.fetchInlineBubbleMember(id, ownerID: parent.ownerId) }
                }
                for try await row in group { if let row { rows[row.id] = row } }
            }
            try checkSession()
        }
        return memberIDs.compactMap { rows[$0] }
    }

    /// Adjacent bubbles can have the same text offset. Never join their
    /// members together, even when a viewing user's permissions have changed.
    static func inlineMemberIDs(in groups: [MapPostInlineBubble], at offset: Int, matching ids: [UUID]) -> [UUID] {
        let wanted = Set(ids), candidates = groups.filter { $0.offset == offset }
        let match = candidates.first { $0.memberIds == ids }
            ?? candidates.first { wanted.isSubset(of: Set($0.memberIds)) }
            ?? candidates.first { !$0.memberIds.isEmpty && Set($0.memberIds).isSubset(of: wanted) }
        return (match?.memberIds ?? []).filter { wanted.contains($0) }
    }

    private func fetchInlineBubbleMember(_ id: UUID, ownerID: UUID) async throws -> BackendMemory? {
        do {
            var row = try await api.memory(id: id)
            try requireActive()
            guard row.id == id, row.ownerId == ownerID, row.owner.id == ownerID,
                  !blockedUserIDs.contains(ownerID), !deletedMemoryIDs.contains(id),
                  (row.kind == "poi" && row.place != nil || row.kind == "reel"), row.roadTrace == nil,
                  row.moderationStatus == nil || row.moderationStatus == "approved",
                  ownerID == user.id || Self.isPubliclyVisible(row) else { return nil }
            // A link grants no access to a legacy snapshot or a child's own group.
            row.cluster = nil; row.inlineBubbles = nil; row.inlinePlaceCategories = nil
            return row
        } catch let BackendClientError.http(status, _, _) where [403, 404, 410].contains(status) {
            return nil
        }
    }

    /// Only the current page downloads video. A slow download cannot resurrect
    /// a withdrawn parent/member: re-check the link before exposing the local URL.
    func hydrateInlineBubbleMember(parentID: UUID, offset: Int, memberID: UUID,
                                  matching groupIDs: [UUID]? = nil) async throws -> BackendMemory? {
        let revision = publicContentRevision, contacts = contactsGeneration
        let requested = groupIDs ?? [memberID]
        guard let row = try await readInlineBubbleMembers(parentID: parentID, offset: offset, requestedIDs: requested,
                                                          selecting: memberID).first
        else { return nil }
        var downloaded = false
        for medium in row.media where localMedia[medium.id] == nil {
            do { try await prepareMedium(medium, contentRevision: revision) }
            catch let BackendClientError.http(status, _, _) where [403, 404, 410].contains(status) { return nil }
            downloaded = true
        }
        try requireActive()
        guard revision == publicContentRevision, contacts == contactsGeneration else { throw CancellationError() }
        if downloaded {
            return try await readInlineBubbleMembers(parentID: parentID, offset: offset, requestedIDs: requested,
                                                     selecting: memberID).first
        }
        return row
    }

    func projectInlineBubbleMember(_ row: BackendMemory) -> (poi: RatedPOI?, post: RealPost?) {
        guard isActive, !deletedMemoryIDs.contains(row.id), !blockedUserIDs.contains(row.ownerId) else { return (nil, nil) }
        let visible = project([row], applyPendingFeedback: false)
        return (visible.pois.first, visible.reels.first)
    }

    private func isOrganizerPost(_ record: BackendMemory) -> Bool {
        record.ownerId == user.id && record.owner.id == user.id && record.kind == "reel"
            && (record.visibility == "private" || record.visibility == "public" || record.visibility == "friends")
            && (record.moderationStatus == nil || record.moderationStatus == "approved")
    }

    var organizerMapUnavailableIDs: Set<UUID> {
        Set(currentRecords(Array(knownMemories.values)).filter { !isOrganizerPost($0) }.map(\.id))
            .union(deletedMemoryIDs).union(localState.queued.map(\.id)).union(pendingInputs.keys)
            .union(localState.organizerHiddenPostIDs ?? [])
    }

    var organizerMapEditorRecords: [BackendPrivateMapEditorRecord] {
        guard isActive else { return [] }
        let queued = Set(localState.queued.map(\.id))
        return currentRecords(localState.mine).filter {
            isOrganizerPost($0)
                && !deletedMemoryIDs.contains($0.id) && !queued.contains($0.id)
                && localState.organizerHiddenPostIDs?.contains($0.id) != true
                && pendingInputs[$0.id] == nil
        }.sorted {
            $0.activityDate == $1.activityDate ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate
        }.compactMap { memory in
            guard let post = project([memory]).reels.first else { return nil }
            return .init(memory: memory, post: post, media: memory.media.map {
                .init(metadata: $0, localURL: localMedia[$0.id], posterURL: localPosters[$0.id])
            })
        }
    }

    func hydratePrivateMapEditorRecords(ids: [UUID]) async throws -> [BackendPrivateMapEditorRecord] {
        try requireActive()
        let requested = Set(ids)
        let allowed = Set(privateMapEditorRecords.map(\.id))
        guard requested.isSubset(of: allowed) else {
            throw BackendClientError.message("Only your confirmed private Posts can be edited here.")
        }
        let records = try await hydrateOrganizerMapEditorRecords(ids: ids)
        guard records.allSatisfy({ isWritablePrivatePost($0.memory) }) else {
            throw BackendClientError.message("This Post is no longer a private editable Post.")
        }
        return records
    }

    /// Publishing is an audience change on this exact saved Post, never a create
    /// or a replay of the offline outbox. Only the server's confirmed row is rendered.
    @discardableResult
    func changePostPublication(id: UUID, expectedRevision: Int, visibility: String) async throws -> BackendMemory {
        if supportsPostPublication != true { _ = try await preparePrivateMapEditor() }
        guard supportsPostPublication == true,
              ["private", "public"].contains(visibility) || (visibility == "friends" && supportsPostFriendsAudience)
        else { throw BackendClientError.message("This publishing option isn't available on this server yet.") }
        let original = try beginMemoryMutation(id)
        defer { pendingMemoryMutations.remove(id) }
        guard isOrganizerPost(original), original.cluster == nil || (visibility == "private" && supportsBubblePostWithdrawal)
                || (supportsLegacyBubbleEditing && validatedCluster(in: original) != nil),
              visibility == "private" || original.inlineBubbles?.isEmpty != false || supportsInlinePostBubbles,
              expectedRevision >= 0, expectedRevision < Int.max,
              (original.editRevision ?? 0) == expectedRevision, !organizerMapUnavailableIDs.contains(id) else {
            throw BackendClientError.message("This Post changed. Reopen it before changing who can see it.")
        }
        guard original.visibility != visibility else { return original }
        var saved: BackendMemory
        do {
            saved = try await api.changePostPublication(id: id, expectedRevision: expectedRevision, visibility: visibility)
        } catch let error as BackendClientError {
            if case .http(status: 409, message: _, code: _) = error,
               let latest = try? await api.memory(id: id), isActive, latest.id == id, isOrganizerPost(latest),
               latest.cluster?.id == original.cluster?.id, latest.createdAt == original.createdAt, !deletedMemoryIDs.contains(id),
               let revision = latest.editRevision, revision > expectedRevision,
               revision >= (ownedMemories[id]?.editRevision ?? 0) {
                // A different device saved a newer version. Show it for review;
                // never replay this audience intent onto that unseen revision.
                await adoptConfirmedPublication(latest)
            }
            throw error
        }
        try requireActive()
        // Changing the audience doesn't rewrite the document. A thinner PATCH
        // projection and concurrently hidden members can both look like missing
        // groups: consult the authenticated parent once, never copy old IDs back.
        // The normal, complete ACK requires no extra request.
        if saved.id == id, isOrganizerPost(saved), saved.visibility == visibility,
           saved.editRevision == expectedRevision + 1, original.cluster == nil,
           original.inlineBubbles?.isEmpty == false, original.inlineBubbles != saved.inlineBubbles {
            do {
                saved = try await api.memory(id: id)
            } catch let BackendClientError.http(status, _, _) where [401, 403, 404, 410].contains(status) {
                throw BackendClientError.message("This Post is no longer available. Refresh to see the latest version.")
            } catch {
                // The mutation already succeeded. Offline/transport failure is
                // not an invitation to republish or expose old member metadata.
                // Keep the server's narrower successful response until refresh.
            }
            try requireActive()
        }
        guard saved.id == id, isOrganizerPost(saved), saved.visibility == visibility, saved.cluster?.id == original.cluster?.id,
              saved.cluster?.members.map(\.id) == original.cluster?.members.map(\.id),
              saved.editRevision == expectedRevision + 1, !deletedMemoryIDs.contains(id),
              (ownedMemories[id]?.editRevision ?? 0) <= expectedRevision + 1,
              saved.title == original.title, saved.caption == original.caption, saved.media.map(\.id) == original.media.map(\.id),
              saved.location.latitude == original.location.latitude, saved.location.longitude == original.location.longitude,
              saved.locationId == original.locationId, saved.locationName == original.locationName,
              saved.createdAt == original.createdAt, original.publishedAt == nil || saved.publishedAt == original.publishedAt,
              visibility == "private" || saved.publishedAt != nil else {
            throw BackendClientError.message("Couldn't confirm this audience change. Refresh and reopen the Post.")
        }
        await adoptConfirmedPublication(saved)
        try requireActive()
        return saved
    }

    private func adoptConfirmedPublication(_ saved: BackendMemory) async {
        let id = saved.id
        publicContentRevision += 1
        mapCacheRevision += 1
        invalidateRefresh()
        invalidatePostReads()
        privateOverrides[id] = saved.visibility == "private" ? saved : nil
        knownMemories[id] = saved
        ownedMemories[id] = saved
        localState.mine.removeAll { $0.id == id }
        localState.mine.append(saved)
        localState.feed.removeAll { $0.id == id }
        localState.profile.removeAll { $0.id == id }
        localState.posts?.removeAll { $0.id == id }
        if Self.isPubliclyVisible(saved) {
            mapExcludedMemoryIDs.remove(id)
            restoreAuthoritativePosts([saved])
            localState.profile.append(saved)
            localState.posts = (localState.posts ?? []) + [saved]
            if Self.publicExpiry(for: saved) > Date() { localState.feed.append(saved) }
        } else {
            mapExcludedMemoryIDs.insert(id)
            withdrawnPostIDs.insert(id)
            commentThreads.removeValue(forKey: .memory(id))
        }
        if saved.visibility == "private", let privatePost = project([saved]).reels.first {
            // A Post being withdrawn doesn't change any place, road, pending
            // upload or other Post. In particular, don't remount the whole
            // background map while its owner's card is changing reader.
            archive.upsertPrivateServerPost(privatePost, bubble: journey(for: id))
            if ownPublicReels.contains(where: { $0.id == id }) {
                ownPublicReels.removeAll { $0.id == id }
                ownPublicSnapshots.send((ownPublicPOIs, ownPublicReels))
            }
            func remove<T: Identifiable>(from subject: CurrentValueSubject<[T], Never>) where T.ID == UUID {
                if subject.value.contains(where: { $0.id == id }) {
                    subject.send(subject.value.filter { $0.id != id })
                }
            }
            remove(from: feedReels)
            remove(from: postFeedReels)
            // BackendMemory's wire model is not Identifiable.
            for stream in [feedRecords, postFeedRecords] where stream.value.contains(where: { $0.id == id }) {
                stream.send(stream.value.filter { $0.id != id })
            }
        } else {
            rebuildLocalProjections()
        }
        if !Self.isPubliclyVisible(saved) { publicContentChanges.send([id]) }
        organizerArchiveChanges.send(())
        do { try await persistLocalState() }
        catch { issue = "Your audience change was saved. The offline copy will update when you reconnect." }
    }

    func hydrateOrganizerMapEditorRecords(ids: [UUID]) async throws -> [BackendPrivateMapEditorRecord] {
        try requireActive()
        let requested = Set(ids)
        guard !requested.isEmpty else { return [] }
        guard requested.isSubset(of: Set(organizerMapEditorRecords.map(\.id))) else {
            throw BackendClientError.message("This Post is no longer available on your map.")
        }
        let legacyPrivate = requested.filter { id in
            guard let owner = ownedMemories[id], owner.visibility == "private" else { return false }
            return editableLegacyMemberIDs(in: owner) != nil
        }
        for id in legacyPrivate { try await hydrateOwnerLegacyPage(parentID: id, memberID: nil) }
        _ = try await ensureMedia(for: Array(requested.subtracting(legacyPrivate)))
        try requireActive()
        let records = organizerMapEditorRecords.filter { requested.contains($0.id) }
        guard records.count == requested.count else {
            throw BackendClientError.message("This Post changed while its media was loading. Refresh and try again.")
        }
        return records
    }

    func applyPrivateMapEdits(mutationID: UUID, posts: [BackendPrivatePostEdit],
                              expectedSourceGroups: [BackendPrivatePostSourceGroup] = []) async throws -> [BackendMemory] {
        try requireActive()
        guard !posts.contains(where: { $0.inlineBubbles != nil }) || supportsInlinePostBubbles else {
            throw BackendClientError.message("Your Bubbles need a server update. The draft stays on this phone.")
        }
        let ids = Set(posts.map(\.id))
        guard !posts.isEmpty, posts.count <= 100, ids.count == posts.count,
              posts.allSatisfy({ edit in
                  (edit.expectedRevision.map { $0 >= 0 && $0 < Int.max } ?? true)
                      && CLLocationCoordinate2DIsValid(.init(latitude: edit.location.latitude, longitude: edit.location.longitude))
                      && edit.mediaIds.count <= 9 && Set(edit.mediaIds).count == edit.mediaIds.count
              }), expectedSourceGroups.count <= 100,
              Set(expectedSourceGroups.map(\.locationId)).count == expectedSourceGroups.count,
              expectedSourceGroups.allSatisfy({ group in
                  !group.postIds.isEmpty && Set(group.postIds).count == group.postIds.count
                      && Set(group.postIds).isSubset(of: ids)
              }) else {
            throw BackendClientError.message("This private Post edit is invalid. Keep your draft and try again.")
        }
        guard ids.isDisjoint(with: pendingMemoryMutations), ids.isDisjoint(with: deletedMemoryIDs),
              ids.isDisjoint(with: localState.organizerHiddenPostIDs ?? []),
              !localState.queued.contains(where: { ids.contains($0.id) }),
              !ids.contains(where: { pendingInputs[$0] != nil }) else {
            throw BackendClientError.message("Wait for the existing save to finish before editing these Posts.")
        }
        var originalClusters: [UUID: BackendCluster] = [:]
        for edit in posts {
            let existing = ownedMemories[edit.id] ?? knownMemories[edit.id]
            if let audience = edit.expectedAudience {
                guard supportsSharedPostEditing, ["friends", "public"].contains(audience), edit.postCompleted == nil,
                      let existing, isOrganizerPost(existing), existing.visibility == audience,
                      edit.expectedRevision == (existing.editRevision ?? 0) else {
                    throw BackendClientError.message("This Post changed. Reopen it before editing.")
                }
            } else if let existing, !isWritablePrivatePost(existing) {
                throw BackendClientError.message("This Post is no longer private.")
            }
            if let members = edit.legacyBubbleMemberIds {
                guard let existing, supportsLegacyBubbleEditing,
                      let cluster = existing.cluster, cluster.id == edit.id, edit.expectedRevision != nil, edit.inlineBubbles == nil,
                      members.count <= 50, !members.contains(edit.id), Set(members).count == members.count else {
                    throw BackendClientError.message("This original Bubble is not available to edit. Your draft is kept.")
                }
                originalClusters[edit.id] = cluster
            } else if existing?.cluster != nil {
                throw BackendClientError.message("Reopen this Post to edit its Bubble.")
            }
        }
        pendingMemoryMutations.formUnion(ids)
        defer { pendingMemoryMutations.subtract(ids) }
        let returned = try await api.applyPrivateMapEdits(mutationID: mutationID, posts: posts,
                                                        expectedSourceGroups: expectedSourceGroups)
        try requireActive()
        let byID = Dictionary(returned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func confirmsSnapshot(_ edit: BackendPrivatePostEdit, _ saved: BackendMemory, revision: Int) -> Bool {
            guard let memberIDs = edit.legacyBubbleMemberIds else { return saved.cluster == nil }
            guard let original = originalClusters[edit.id], let cluster = validatedCluster(in: saved),
                  cluster.id == original.id, cluster.title == original.title else { return false }
            guard revision == (edit.expectedRevision ?? 0) + 1 else { return true } // handled as a conflict by the queue
            guard saved.caption == edit.caption, saved.media.map(\.id) == edit.mediaIds,
                  cluster.members.map(\.id) == memberIDs else { return false }
            let previously = Dictionary(uniqueKeysWithValues: original.members.map { ($0.id, $0) })
            return cluster.members.allSatisfy { member in
                guard let old = previously[member.id] else { return true }
                return old.ownerId == member.ownerId && old.kind == member.kind && old.title == member.title &&
                    old.caption == member.caption && old.media == member.media && old.location == member.location &&
                    old.place?.id == member.place?.id && old.createdAt == member.createdAt && old.publishedAt == member.publishedAt
            }
        }
        guard returned.count == posts.count, byID.count == posts.count, Set(byID.keys) == ids,
              ids.isDisjoint(with: deletedMemoryIDs), posts.allSatisfy({ edit in
                  guard let saved = byID[edit.id], let revision = saved.editRevision else { return false }
                  return saved.ownerId == user.id && saved.owner.id == user.id && saved.kind == "reel"
                      && saved.visibility == (edit.expectedAudience ?? "private")
                      && (edit.expectedAudience == nil || (revision == (edit.expectedRevision ?? 0) + 1
                          && saved.media.map(\.id) == edit.mediaIds))
                      && (edit.postCompleted != true || saved.postCompleted == true)
                      && confirmsSnapshot(edit, saved, revision: revision)
                      && (revision != (edit.expectedRevision ?? 0) + 1 || edit.inlineBubbles == nil ||
                          ((saved.inlineBubbles ?? []) == edit.inlineBubbles && (edit.inlineBubbles?.isEmpty == true || saved.caption == edit.caption)))
                      && (revision != (edit.expectedRevision ?? 0) + 1 || edit.title == nil ||
                          PostCaption.visibleText(saved.title) == PostCaption.visibleText(edit.title))
                      && (saved.locationId != nil || ((edit.expectedAudience != nil || edit.legacyBubbleMemberIds != nil) && saved.id == edit.locationId))
                      && saved.media.count <= 9
                      && Set(saved.media.map(\.id)).count == saved.media.count
                      && revision > (edit.expectedRevision ?? 0)
                      && CLLocationCoordinate2DIsValid(.init(latitude: saved.location.latitude, longitude: saved.location.longitude))
              }) else {
            throw BackendClientError.message("The server didn't confirm this edit. Check the Post and try again.")
        }
        // Receipt replay returns the current server record, not necessarily the
        // first reply. Never roll back a newer revision already read locally.
        let accepted = try posts.map { edit -> BackendMemory in
            let saved = byID[edit.id]!
            guard let current = ownedMemories[edit.id] else { return saved }
            guard saved.createdAt == current.createdAt, saved.publishedAt == current.publishedAt else {
                throw BackendClientError.message("The edit changed the Post's original time. Refresh before retrying.")
            }
            if (current.editRevision ?? 0) > (saved.editRevision ?? 0) {
                guard current.ownerId == user.id, current.visibility == saved.visibility, current.kind == "reel",
                      current.cluster?.id == saved.cluster?.id else {
                    throw BackendClientError.message("This Post changed elsewhere. Your draft is still on this phone.")
                }
                return current
            }
            return saved
        }
        return try await adoptPostEdits(accepted)
    }

    /// Moves only existing records. A successful response replaces the rows
    /// already present in each surface; it never inserts a Post into a feed.
    func applyMapSpatialEdits(mutationID: UUID, posts: [BackendPostSpatialEdit],
                              expectedSourceGroups: [BackendPrivatePostSourceGroup]) async throws -> [BackendMemory] {
        try requireActive()
        let ids = Set(posts.map(\.id))
        guard (1...100).contains(posts.count), ids.count == posts.count,
              ids.isDisjoint(with: organizerMapUnavailableIDs),
              ids.isDisjoint(with: pendingMemoryMutations),
              posts.allSatisfy({ $0.expectedRevision >= 0 && $0.expectedRevision < Int.max &&
                  CLLocationCoordinate2DIsValid(.init(latitude: $0.location.latitude, longitude: $0.location.longitude)) }),
              expectedSourceGroups.count <= 100,
              Set(expectedSourceGroups.map(\.locationId)).count == expectedSourceGroups.count,
              expectedSourceGroups.allSatisfy({ !$0.postIds.isEmpty && Set($0.postIds).count == $0.postIds.count
                  && Set($0.postIds).isSubset(of: ids) }) else {
            throw BackendClientError.message("These Posts can't be moved right now. Your layout is still saved on this phone.")
        }
        let originals = Dictionary(uniqueKeysWithValues: currentRecords(localState.mine).filter { ids.contains($0.id) }
            .map { ($0.id, $0) })
        guard originals.count == ids.count, originals.values.allSatisfy(isOrganizerPost) else {
            throw BackendClientError.message("Reconnect to confirm the original Posts before moving them.")
        }
        pendingMemoryMutations.formUnion(ids)
        defer { pendingMemoryMutations.subtract(ids) }
        let result = try await api.applyMapSpatialEdits(.init(mutationId: mutationID, posts: posts,
                                                              expectedSourceGroups: expectedSourceGroups))
        try requireActive()
        var byID = Dictionary(result.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard Set(byID.keys) == ids, result.count == ids.count, ids.isDisjoint(with: organizerMapUnavailableIDs) else {
            throw BackendClientError.message("The server didn't confirm this move. Your local layout is kept.")
        }
        for edit in posts {
            let saved = byID[edit.id]!, original = originals[edit.id]!
            guard saved.editRevision == edit.expectedRevision + 1,
                  (ownedMemories[edit.id]?.editRevision ?? 0) <= edit.expectedRevision + 1 else {
                throw BackendClientError.http(status: 409, message: "This Post changed elsewhere.", code: "edit_conflict")
            }
            guard isOrganizerPost(saved), saved.visibility == original.visibility,
                  saved.locationId == edit.locationId, saved.location.latitude == edit.location.latitude,
                  saved.location.longitude == edit.location.longitude, saved.locationName == original.locationName,
                  saved.caption == original.caption, saved.title == original.title, saved.media.map(\.id) == original.media.map(\.id),
                  saved.cluster?.id == original.cluster?.id,
                  saved.cluster?.members.map(\.id) == original.cluster?.members.map(\.id),
                  saved.createdAt == original.createdAt, saved.publishedAt == original.publishedAt,
                  saved.expiresAt == original.expiresAt else {
                throw BackendClientError.http(status: 409, message: "The server returned a different Post. Your layout is kept.", code: "edit_conflict")
            }
            // The acknowledged delta is spatial. Even a malformed response
            // cannot replace media metadata or embedded Bubble snapshot data.
            var moved = original
            moved.location = saved.location
            moved.locationId = saved.locationId
            moved.editRevision = saved.editRevision
            byID[edit.id] = moved
        }
        return try await adoptPostEdits(posts.map { byID[$0.id]! })
    }

    /// Replace existing projections in place. An edit never inserts a feed item.
    private func adoptPostEdits(_ accepted: [BackendMemory]) async throws -> [BackendMemory] {
        publicContentRevision += 1
        mapCacheRevision += 1
        invalidateRefresh()
        invalidatePostReads()
        let byID = Dictionary(uniqueKeysWithValues: accepted.map { ($0.id, $0) })
        let hidden = Set(accepted.filter { $0.visibility == "private" }.map(\.id))
        func projected(_ row: BackendMemory) -> BackendMemory? {
            hidden.contains(row.id) ? nil : byID[row.id] ?? row
        }
        let existing = Set(localState.mine.map(\.id))
        localState.mine = localState.mine.map { byID[$0.id] ?? $0 } + accepted.filter { !existing.contains($0.id) }
        localState.profile = localState.profile.compactMap(projected)
        localState.feed = localState.feed.compactMap(projected)
        localState.posts = localState.posts?.compactMap(projected)
        for saved in accepted {
            knownMemories[saved.id] = saved
            if privateOverrides[saved.id] != nil { privateOverrides[saved.id] = saved }
        }
        // A draft receipt cannot change the public Feed, POIs or shared
        // profiles. Reuse the single-Post archive update, not a full reload.
        if accepted.allSatisfy({ $0.visibility == "private" && $0.postCompleted != true &&
            $0.publishedAt == nil && $0.cluster == nil }) {
            remember(accepted)
            archive.withSnapshotUpdate {
                for post in project(accepted).reels {
                    archive.upsertPrivateServerPost(post, bubble: nil)
                }
            }
        } else {
            rebuildLocalProjections()
        }
        // Content and position changes are never withdrawal events.
        organizerArchiveChanges.send(())
        do { try await persistLocalState() }
        catch { issue = "Your edit is saved. Its offline copy will update when you reconnect." }
        try requireActive()
        return accepted
    }

    /// Inputs are the editor's already-normalized, durable files. Their stable
    /// local ID is the upload idempotency key; neither success nor failure deletes them.
    func uploadPrivateMapMedia(localID: UUID, url: URL, videoURL: URL?) async throws -> BackendMedia {
        try requireActive()
        guard url.isFileURL, videoURL?.isFileURL != false else {
            throw BackendClientError.message("Choose media saved on this device.")
        }
        if let videoURL {
            try await PublishVideoNormalizer.validatePreparedFile(at: videoURL)
            try requireActive()
            let media = try await api.uploadVideo(at: videoURL, idempotencyKey: localID,
                                                 checkActive: { try self.requireActive() })
            try requireActive()
            guard media.mimeType == "video/mp4", media.path == "/v1/media/\(media.id.uuidString.lowercased())" else {
                throw BackendClientError.message("The server didn't confirm this video upload.")
            }
            let (cached, poster) = try await BackendPrivateMapEditorMediaIO.cacheVideo(at: videoURL, media: media, disk: mediaDisk)
            try requireActive()
            localMedia[media.id] = cached
            localPosters[media.id] = poster
            return media
        }
        let payload = try await BackendPrivateMapEditorMediaIO.photoPayload(at: url)
        try requireActive()
        let media = try await api.uploadPhoto(payload.data, mimeType: payload.mimeType, idempotencyKey: localID)
        try requireActive()
        guard media.mimeType == payload.mimeType, media.path == "/v1/media/\(media.id.uuidString.lowercased())" else {
            throw BackendClientError.message("The server didn't confirm this photo upload.")
        }
        let cached = try await mediaDisk.write(payload.data, for: media.id, mimeType: media.mimeType)
        try requireActive()
        localMedia[media.id] = cached
        return media
    }

    /// Editing changes this record in place; it is not a new publication and
    /// must not restart the active-map clock. A queued upload remains immutable
    /// until the server confirms it, because its original request may be live.
    func updateCaption(memoryID: UUID, caption: String) async throws -> BackendMemory {
        let original = try beginMemoryMutation(memoryID)
        defer { pendingMemoryMutations.remove(memoryID) }
        guard original.kind == "reel", !localState.queued.contains(where: { $0.id == memoryID }) else {
            throw BackendClientError.message("You can edit this reel after it finishes sharing.")
        }
        guard original.inlineBubbles?.isEmpty != false else {
            throw BackendClientError.message("Use the private Post editor to edit text with inline Bubbles.")
        }
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf16.count <= 2200, !text.isEmpty || PostCaption.visibleText(original.title) != nil
                || !original.media.isEmpty || original.cluster != nil else {
            throw BackendClientError.message(text.isEmpty ? "Keep a caption on a text-only reel." : "Keep the caption under 2,200 characters.")
        }
        let saved = try await api.updateMemoryCaption(id: memoryID, caption: text)
        try requireActive()
        guard saved.id == memoryID, saved.ownerId == user.id, saved.kind == "reel",
              saved.caption == text, saved.title == original.title, saved.visibility == original.visibility,
              saved.createdAt == original.createdAt, saved.publishedAt == original.publishedAt,
              saved.locationName == original.locationName, saved.locationId == original.locationId,
              saved.media.map(\.id) == original.media.map(\.id),
              saved.cluster?.id == original.cluster?.id,
              saved.cluster?.members.map(\.id) == original.cluster?.members.map(\.id) else {
            throw BackendClientError.message("The edit wasn't confirmed. Your text is kept here; please try again.")
        }
        // Invalidate reads begun before PATCH so they cannot roll the card back.
        publicContentRevision += 1
        refreshGeneration += 1
        refreshTask?.task.cancel()
        refreshTask = nil
        lastRefreshAt = nil
        knownMemories[memoryID] = saved
        ownedMemories[memoryID] = saved
        if privateOverrides[memoryID] != nil { privateOverrides[memoryID] = saved }
        localState.mine = localState.mine.map { $0.id == memoryID ? saved : $0 }
        localState.profile = localState.profile.map { $0.id == memoryID ? saved : $0 }
        localState.feed = localState.feed.map { $0.id == memoryID ? saved : $0 }
        localState.posts = localState.posts?.map { $0.id == memoryID ? saved : $0 }
        invalidatePostReads()
        rebuildLocalProjections()
        // The server already committed. A local cache-write error must not
        // label a successful edit as failed or discard the confirmed text.
        do { try await persistLocalState() }
        catch { issue = "Your edit is saved. Its offline copy will update when you refresh." }
        return saved
    }

    func deletePosts(memoryIDs: [UUID]) async throws {
        var completed = false
        var seen = Set<UUID>()
        do {
            for id in memoryIDs where seen.insert(id).inserted {
                try await deletePost(memoryID: id, refreshAfterward: false)
                completed = true
            }
        } catch {
            if completed { await refreshAfterMemoryMutation() }
            throw error
        }
        if completed { await refreshAfterMemoryMutation() }
    }

    func deletePost(memoryID: UUID, refreshAfterward: Bool = true) async throws {
        if localState.queued.contains(where: { $0.id == memoryID }) {
            try await cancelQueuedPublication(id: memoryID)
            return
        }
        let original = try beginMemoryMutation(memoryID)
        defer { pendingMemoryMutations.remove(memoryID) }
        try await api.deleteMemory(id: memoryID)
        try requireActive()
        recordConfirmedDeletion(original)
        try? await persistLocalState()
        if refreshAfterward { await refreshAfterMemoryMutation() }
    }

    /// Never downgrade an editor deletion to an unconditional archive/public delete.
    func deletePrivateMapPost(id: UUID, revision: Int, preservingMedia: Set<UUID>) async throws {
        let original = try beginMemoryMutation(id)
        defer { pendingMemoryMutations.remove(id) }
        guard original.kind == "reel", original.visibility == "private", original.cluster == nil,
              !localState.queued.contains(where: { $0.id == id }), pendingInputs[id] == nil,
              revision >= 0, (original.editRevision ?? 0) == revision else {
            throw BackendClientError.message("This Post changed. Reopen it before deleting.")
        }
        do {
            try await api.deletePrivateMapPost(id: id, revision: revision)
        } catch let BackendClientError.http(status, _, _) where [400, 422].contains(status) {
            throw BackendClientError.message("This server doesn’t support safe map Post deletion yet. Your Post was kept.")
        }
        try requireActive()
        recordConfirmedDeletion(original, preservingMedia: preservingMedia)
        try await persistLocalState()
    }

    private func recordConfirmedDeletion(_ original: BackendMemory, preservingMedia: Set<UUID> = []) {
        let memoryID = original.id
        deletedMemoryIDs.insert(memoryID)
        removePendingPOIFeedback(memoryID)
        privateOverrides.removeValue(forKey: memoryID)
        ownedMemories.removeValue(forKey: memoryID)
        knownMemories.removeValue(forKey: memoryID)
        finishMemoryMutation(original, deleted: true, preservingMedia: preservingMedia)
    }

    func blockUser(id: UUID) async throws {
        try requireActive()
        guard id != user.id else { throw BackendClientError.message("You can't block your own account.") }
        try await api.block(userID: id)
        try requireActive()
        blockedUserIDs.insert(id)
        inlineBubbleAccessChanges.send(())
        contactsGeneration &+= 1
        inboxGeneration &+= 1
        publicContentRevision += 1
        invalidatePOISocialReads()
        conversations.removeAll { $0.peer.id == id }
        invalidatePostReads()
        let removedRecords = knownMemories.values.filter { $0.ownerId == id }
        let ids = Set(removedRecords.map(\.id))
        var mediaIDs = Set(removedRecords.flatMap { $0.attachedMedia.map(\.id) })
        if let avatar = profileMetadata[id]?.avatar { mediaIDs.insert(avatar.id) }
        refreshGeneration += 1
        refreshTask?.task.cancel()
        refreshTask = nil
        lastRefreshAt = nil
        mediaRevision += 1
        for mediaID in mediaIDs {
            mediaDownloads.removeValue(forKey: mediaID)?.cancel()
            localMedia.removeValue(forKey: mediaID)
            localPosters.removeValue(forKey: mediaID)
        }
        mediaDisk.remove(mediaIDs)
        knownMemories = knownMemories.filter { $0.value.ownerId != id }
        rebuildClusterCatalogs()
        profileMetadata.removeValue(forKey: id)
        users.removeValue(forKey: id)
        commentThreads = commentThreads.reduce(into: [:]) { result, entry in
            if canComment(on: entry.key) {
                result[entry.key] = entry.value.filter { $0.userId != id }
            }
        }
        feedReels.send(feedReels.value.filter { $0.userId != id })
        feedPOIs.send(Self.removingMemories(ids, from: feedPOIs.value))
        publishFeedRecords()
        publishPostFeed()
        publicContentChanges.send(ids)
        try? await persistLocalState()
        await refreshAfterMemoryMutation(confirmation: "This account is blocked.")
    }

    private func beginMemoryMutation(_ id: UUID) throws -> BackendMemory {
        try requireActive()
        guard let record = ownedMemories[id], record.ownerId == user.id, !deletedMemoryIDs.contains(id) else {
            throw BackendClientError.message("You can only change your own posts. Refresh and try again.")
        }
        guard pendingMemoryMutations.insert(id).inserted else {
            throw BackendClientError.message("This post is already being updated.")
        }
        return record
    }

    private func currentRecords(_ records: [BackendMemory], publicOnly: Bool = false) -> [BackendMemory] {
        records.compactMap { record in
            guard !deletedMemoryIDs.contains(record.id), !blockedUserIDs.contains(record.ownerId) else { return nil }
            if withdrawnPostIDs.contains(record.id), publicOnly || record.ownerId != user.id { return nil }
            let current: BackendMemory
            if let override = privateOverrides[record.id], record.ownerId == override.ownerId,
               (record.visibility == "private" || record.kind == "poi" || record.kind == "reel" && supportsPostPublication == true),
               let revision = record.editRevision,
               revision > (override.editRevision ?? 0) {
                // A privacy override still suppresses stale public reads, but
                // must not hide a newer confirmed private-map edit forever.
                current = record
            } else if let override = privateOverrides[record.id] {
                current = override
            } else if record.ownerId == user.id, let newer = ownedMemories[record.id],
                      (newer.visibility == record.visibility || record.kind == "poi" || record.kind == "reel" && supportsPostPublication == true),
                      newer.moderationStatus == record.moderationStatus,
                      (newer.editRevision ?? 0) > (record.editRevision ?? 0) {
                // A map GET can return after the spatial mutation's response.
                // Do not let that older location overwrite our CAS-confirmed
                // row. A real privacy/moderation change is never suppressed.
                current = newer
            } else { current = record }
            return publicOnly && !Self.isPubliclyVisible(current) ? nil : current
        }
    }

    private static func isPubliclyVisible(_ record: BackendMemory) -> Bool {
        // For Posts, shared projections are the audience-scoped responses of
        // the authenticated API. A friends-only POI/road is not a public item.
        (record.visibility == "public" || (record.kind == "reel" && record.visibility == "friends")) &&
        (record.moderationStatus == nil || record.moderationStatus == "approved")
    }

    private static func publicExpiry(for record: BackendMemory) -> Date {
        guard Self.isPubliclyVisible(record) else { return record.expiresAt }
        // Older server/cache records may still carry a 72-hour expiry. Always
        // apply the current client window from publication, not capture time.
        // This only projects eligibility; stored history and queued previews remain intact.
        return StoryReadKeys.expiresAt(forActivityAt: record.activityDate)
    }

    private func currentMapRecords(_ records: [BackendMemory]) -> [BackendMemory] {
        currentRecords(records, publicOnly: true).filter {
            !mapExcludedMemoryIDs.contains($0.id)
                && ($0.kind != "reel" || Self.publicExpiry(for: $0) > .now)
        }
    }

    @discardableResult
    private func restoreMapEligibility(from records: [BackendMemory], ifRevision revision: Int) -> Bool {
        // A fresh feed/profile response can confirm public visibility again.
        // A read started before a newer viewport result may not undo its absence.
        guard revision == mapCacheRevision else { return false }
        let ids = Set(currentRecords(records, publicOnly: true).map(\.id))
        guard !mapExcludedMemoryIDs.isDisjoint(with: ids) else { return false }
        mapExcludedMemoryIDs.subtract(ids)
        mapCacheRevision += 1
        return true
    }

    /// Prune a single check-in from grouped places, retaining unrelated visits.
    static func removingMemories(_ ids: Set<UUID>, from places: [RatedPOI]) -> [RatedPOI] {
        places.compactMap { place in
            var result = place
            result.checkIns.removeAll { ids.contains($0.id) }
            result.refreshEndorsementSummary()
            return result.checkIns.isEmpty ? nil : result
        }
    }

    private func finishMemoryMutation(_ original: BackendMemory, deleted: Bool, preservingMedia: Set<UUID> = [], stillPublicCheckIn: Bool = false) {
        publicContentRevision += 1
        invalidatePOISocialReads()
        invalidatePostReads()
        refreshGeneration += 1
        refreshTask?.task.cancel()
        refreshTask = nil
        lastRefreshAt = nil
        commentThreads.removeValue(forKey: .memory(original.id))
        if let placeID = original.place?.id, !canComment(on: .place(placeID)) {
            commentThreads.removeValue(forKey: .place(placeID))
        }
        let ids: Set<UUID> = [original.id]
        replaceOwnPublicProjection((Self.removingMemories(ids, from: ownPublicPOIs),
            ownPublicReels.filter { !ids.contains($0.id) }))
        feedReels.send(feedReels.value.filter { !ids.contains($0.id) })
        feedPOIs.send(Self.removingMemories(ids, from: feedPOIs.value))
        publishFeedRecords()
        publishPostFeed()
        archive.withSnapshotUpdate {
            archive.replaceServerRecords(
                pois: deleted ? Self.removingMemories(ids, from: archive.privatePOIs) : archive.privatePOIs,
                reels: deleted ? archive.privateReels.filter { !ids.contains($0.id) } : archive.privateReels)
            if deleted {
                if original.kind == "reel" {
                    archive.removeFromPrivateArchive(.reel(original.id))
                } else if let placeID = original.place?.id,
                          !archive.privatePOIs.contains(where: { $0.id == placeID }) {
                    archive.removeFromPrivateArchive(.poi(placeID))
                }
                // Shared uploaded photos may still belong to another post. Keep
                // those; purge only assets no remaining known own post references.
                let retained = Set(ownedMemories.values.flatMap { $0.attachedMedia.map(\.id) }
                    + profileMetadata.values.compactMap { $0.avatar?.id })
                let removed = Set(original.attachedMedia.map(\.id)).subtracting(retained).subtracting(preservingMedia)
                mediaRevision += 1
                for id in removed {
                    mediaDownloads.removeValue(forKey: id)?.cancel()
                    localMedia.removeValue(forKey: id)
                    localPosters.removeValue(forKey: id)
                }
                uploadedMedia = uploadedMedia.filter { !removed.contains($0.value.id) }
                mediaDisk.remove(removed)
            }
            rebuildClusterCatalogs()
        }
        if stillPublicCheckIn { updatedPublicCheckIns.send(ids) }
        else { publicContentChanges.send(ids) }
    }

    private func refreshAfterMemoryMutation(confirmation: String = "Your post was updated.") async {
        do { try await refresh() }
        catch {
            // The mutation is already committed. Never present a successful
            // withdrawal as a failure or restore a stale public card.
            if isActive, !(error is CancellationError) {
                issue = "\(confirmation) Couldn't refresh all map data; pull to refresh."
            }
        }
    }

    func hideFromArchive(_ reference: JourneyFolder.MemberReference) async throws {
        try requireActive()
        let kind: String
        switch reference { case .poi: kind = "poi"; case .reel: kind = "reel" }
        try await api.hideArchive(kind: kind, id: reference.referencedID)
        try requireActive()
        refreshGeneration += 1
        archive.removeFromPrivateArchive(reference)
        if case let .reel(id) = reference {
            localState.organizerHiddenPostIDs = (localState.organizerHiddenPostIDs ?? []).union([id])
            localState.mine.removeAll { $0.id == id }
            // Update only the owner's archive/organizer, never the live Post.
            organizerArchiveChanges.send(())
            try? await persistLocalState()
        }
    }

    func publish(_ draft: MapTalkPublishDraft, audience: MapPublishAudience,
                 location: CLLocation, requestID: UUID) async throws -> BackendPublishResult {
        try requireActive()
        let publicationDate = Date()
        var urls: [URL] = []
        var contentTypes: [String] = []
        var posters: [URL?] = []
        var input = BackendMemoryInput(id: requestID, kind: "reel",
            visibility: audience == .livePublic ? "public" : "private",
            location: .init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
        switch draft {
        case let .place(place):
            input = BackendMemoryInput(id: requestID, kind: "poi", visibility: input.visibility, location: input.location)
            switch place.target {
            case let .new(name, category):
                input.place = .init(name: name, category: category.rawValue)
            case let .existing(rated):
                if knownPlaceIDs.contains(rated.poi.id) { input.placeId = rated.poi.id }
                else {
                    input.place = .init(name: rated.poi.name, category: rated.poi.category.rawValue,
                        coordinate: .init(latitude: rated.poi.coordinate.latitude, longitude: rated.poi.coordinate.longitude),
                        sourceId: rated.poi.id, directoryKind: rated.poi.directoryKind?.rawValue)
                }
            }
            if let media = place.media {
                switch media.kind {
                case let .photo(url): urls = [url]; contentTypes = ["image/jpeg"]; posters = [nil]
                case let .video(url, poster): urls = [url]; contentTypes = ["video/mp4"]; posters = [poster]
                }
            }
        case let .reel(reel):
            input.locationName = try await validatedPostLocationName(reel.location?.locationName)
            if let pending = pendingInputs[requestID] {
                // A capability learned between uncertain retries must not
                // alter the already-sent request, including an absent ID.
                input.locationId = pending.input.locationId == nil ? nil
                    : reel.location?.locationID.map { postLocationIdentity(for: $0) }
            } else {
                input.locationId = await supportedPostLocationIdentity(reel.location?.locationID)
            }
            try requireActive()
            if let source = reel.bubbleSource {
                let cluster = try makeClusterSelection(source, parentID: requestID).input
                input.cluster = cluster
                guard !localState.queued.contains(where: { cluster.memoryIds.contains($0.id) }) else {
                    throw BackendClientError.message("The selected memories are still uploading. Keep this draft and try again when they finish.")
                }
            }
            input.caption = reel.text
            for attachment in reel.attachments {
                switch attachment.kind {
                case let .photo(url): urls.append(url); contentTypes.append("image/jpeg"); posters.append(nil)
                case let .video(url, poster): urls.append(url); contentTypes.append("video/mp4"); posters.append(poster)
                case .emoji: throw BackendClientError.message("Choose photos or videos for this Reel.")
                }
            }
        }
        input.capturedAt = publicationDate.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        // Exclude changing GPS readings and the new attempt's clock from retry identity. A retry uses the
        // original sent coordinates and uploaded IDs, even after a timeout.
        let fingerprint = Self.publicationFingerprint(for: input, urls: urls, contentTypes: contentTypes)
        if let pending = pendingInputs[requestID] {
            guard pending.fingerprint == fingerprint else {
                throw BackendClientError.publishPending("The pending save must be checked before changing its content.")
            }
            input = pending.input
        } else {
            for (url, contentType) in zip(urls, contentTypes) {
                guard url.isFileURL else { throw BackendClientError.message("Choose a photo or video from this device.") }
                let data = try await Task.detached { try Data(contentsOf: url) }.value
                try requireActive()
                guard data.count <= (contentType == "video/mp4" ? 20 : 10) * 1024 * 1024 else {
                    throw BackendClientError.message("This file is too large. Choose a smaller photo or shorter video.")
                }
                let key = await Task.detached {
                    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }.value
                try requireActive()
                let media: BackendMedia
                if let previous = uploadedMedia[key] { media = previous }
                else {
                    let mime = contentType == "video/mp4" ? contentType : (data.starts(with: [137, 80, 78, 71]) ? "image/png" : "image/jpeg")
                    media = try await api.uploadMedia(data, mimeType: mime)
                    try requireActive()
                    uploadedMedia[key] = media
                }
                input.mediaIds.append(media.id)
            }
            // Duplicate visual selections must not generate a server-side
            // duplicate media ID. Keep the error actionable without data loss.
            guard Set(input.mediaIds).count == input.mediaIds.count else {
                throw BackendClientError.message("The same photo or video was selected twice. Remove one copy and retry.")
            }
            pendingInputs[requestID] = (fingerprint, input)
        }
        let saved: BackendMemory
        do {
            saved = try await api.publish(input)
        } catch let error as BackendClientError where error.confirmsPublishRejection {
            pendingInputs.removeValue(forKey: requestID)
            throw error
        } catch {
            // The server may have committed before the connection failed.
            // Keep the exact input so retrying cannot create a second post.
            throw BackendClientError.publishPending(error.localizedDescription)
        }
        try requireActive()
        // Use the submitted photos immediately; a subsequent read failure
        // cannot turn a confirmed save into a false "not published" result.
        for (index, pair) in zip(saved.media, urls).enumerated() {
            let (media, url) = pair
            localMedia[media.id] = url
            localPosters[media.id] = posters[index]
        }
        if saved.owner.id != user.id { applyProfile(saved.owner) }
        ownedMemories[saved.id] = saved
        knownMemories[saved.id] = saved
        if saved.kind == "poi" { invalidatePOISocialReads() }
        if let place = saved.place {
            knownPlaceIDs.insert(place.id)
            if let sourceID = place.sourceId { placeAliases[sourceID] = place.id }
        }
        let projection = project([saved])
        let visibleAudience: MapPublishAudience = Self.isPubliclyVisible(saved) ? .livePublic : .privateMyMap
        if visibleAudience == .livePublic {
            localState.feed.removeAll { $0.id == saved.id }
            localState.feed.insert(saved, at: 0)
            publishFeedRecords()
            if saved.kind == "reel" {
                localState.posts = [saved] + (localState.posts ?? []).filter { $0.id != saved.id }
                publishPostFeed()
            }
        }
        // The save has succeeded even if the following refresh is offline.
        // Do not keep the composer open and invite an accidental second post.
        if let reel = projection.reels.first {
            archive.withSnapshotUpdate {
                archive.saveReel(reel, audience: visibleAudience)
                rebuildClusterCatalogs()
            }
            if visibleAudience == .livePublic {
                replaceOwnPublicProjection((ownPublicPOIs, [reel] + ownPublicReels.filter { $0.id != reel.id }))
                feedReels.send([reel] + feedReels.value.filter { $0.id != reel.id })
            }
            refreshAfterConfirmedPublish()
            return .reel(reel)
        }
        guard let newPlace = projection.pois.first else { throw BackendClientError.message("The server returned an invalid place.") }
        func merging(_ original: RatedPOI?) -> RatedPOI {
            var value = original ?? newPlace
            value.checkIns.removeAll { $0.id == saved.id }
            value.checkIns.append(contentsOf: newPlace.checkIns)
            return value
        }
        let privatePlace = merging(archive.privatePOIs.first { $0.id == newPlace.id })
        let publicPlace = visibleAudience == .livePublic ? merging(ownPublicPOIs.first { $0.id == newPlace.id }) : nil
        archive.savePOI(privatePlace, publicVersion: publicPlace, audience: visibleAudience)
        if let publicPlace {
            replaceOwnPublicProjection(([publicPlace] + ownPublicPOIs.filter { $0.id != publicPlace.id }, ownPublicReels))
            var activePlace = feedPOIs.value.first { $0.id == newPlace.id } ?? newPlace
            activePlace.checkIns.removeAll { $0.id == saved.id }
            activePlace.checkIns.append(contentsOf: newPlace.checkIns)
            feedPOIs.send([activePlace] + feedPOIs.value.filter { $0.id != activePlace.id })
        }
        refreshAfterConfirmedPublish()
        return .poi(publicPlace ?? privatePlace)
    }

    private func refreshAfterConfirmedPublish() {
        // Invalidate a pre-publish refresh before yielding, so an old snapshot
        // cannot erase the just-confirmed local projection.
        refreshGeneration += 1
        refreshTask?.task.cancel()
        refreshTask = nil
        lastRefreshAt = nil
        Task { [weak self] in
            guard let self, isActive else { return }
            do { try await refresh() }
            catch { if isActive && !(error is CancellationError) { issue = error.localizedDescription } }
        }
    }

    /// Preserve the pre-directory-metadata identity byte for byte when the
    /// optional field is absent. In particular, an empty extra component would
    /// insert another NUL separator and invalidate an unchanged pending draft.
    nonisolated static func publicationFingerprint(for input: BackendMemoryInput,
                                                   urls: [URL], contentTypes: [String]) -> String {
        var intent = [input.kind, input.visibility, input.caption ?? ""]
        intent.append(contentsOf: [input.place?.name ?? "", input.place?.category ?? ""])
        intent.append(contentsOf: [input.place?.sourceId?.uuidString ?? "", input.placeId?.uuidString ?? ""])
        intent.append(contentsOf: urls.map(\.absoluteString))
        intent.append(contentsOf: contentTypes)
        if let directoryKind = input.place?.directoryKind {
            intent.append("directoryKind=\(directoryKind)")
        }
        if let cluster = input.cluster {
            // Add no component for legacy inputs: old retries remain identical.
            intent.append("clusterTitle=\(cluster.title)")
            intent.append("clusterMembers=\(cluster.memoryIds.map(\.uuidString).joined(separator: ","))")
        }
        if let name = input.locationName {
            intent.append("locationName=\(name)")
            intent.append("postLocation=\(input.location.latitude),\(input.location.longitude)")
        }
        if let identity = input.locationId {
            intent.append("locationId=\(identity.uuidString)")
        }
        return intent.joined(separator: "\u{0}")
    }

    /// Warm this while composing, not after the publish tap. A confirmed
    /// capability is persisted per server so later offline saves remain local.
    func prepareNamedPostLocations() async {
        guard isActive,
              localState.supportsPostLocationNames != true || localState.supportsPostLocationIdentity != true
                || (localState.poiCheckInRadiusMeters ?? 0) < POISelectionPolicy.searchRadius
                || localState.supportsPOIFeedback == nil || localState.supportsPOICustomFeelings == nil else { return }
        guard let supported = try? await api.postLocationCapabilities(), isActive else { return }
        applyPublicationCapabilities(supported)
        localState.supportsPostLocationNames = supported.supportsPostLocationNames == true
        localState.supportsPostLocationIdentity = supported.supportsPostLocationIdentity == true
        localState.poiCheckInRadiusMeters = supported.poiCheckInRadiusMeters
        localState.supportsPOIFeedback = supported.features?.poiFeedback == true
        localState.supportsPOICustomFeelings = supported.features?.poiCustomFeelings == true
        setRoadVideoCapability(supported.features?.roadVideos == true)
        try? await persistLocalState()
    }

    private func setRoadVideoCapability(_ supported: Bool) {
        localState.supportsRoadVideos = supported
        supportsRoadVideos = supported
        lastRoadCapabilityRead = .now
    }

    /// A previously confirmed server supports saving offline. Never offer to upload
    /// a trace to an older server or silently turn it into a normal Post/check-in.
    func prepareRoadVideoCapability() async {
        guard isActive else { return }
        if let running = roadCapabilityTask { await running.value; return }
        if let lastRoadCapabilityRead, Date().timeIntervalSince(lastRoadCapabilityRead) < 60 { return }
        let task = Task { [weak self] in
            guard let self, let health = try? await api.postLocationCapabilities(), isActive else { return }
            applyPublicationCapabilities(health)
            setRoadVideoCapability(health.features?.roadVideos == true)
            try? await persistLocalState()
        }
        roadCapabilityTask = task
        await task.value
        roadCapabilityTask = nil
    }

    private func supportedPostLocationIdentity(_ identity: UUID?) async -> UUID? {
        guard let identity else { return nil }
        if localState.supportsPostLocationIdentity == nil { await prepareNamedPostLocations() }
        // Older servers reject unknown JSON keys. Never retrofit persisted
        // queues: their original bytes and idempotency hashes remain valid.
        guard localState.supportsPostLocationIdentity == true else { return nil }
        return postLocationIdentity(for: identity)
    }

    private func validatedPostLocationName(_ name: String?) async throws -> String? {
        guard let name else { return nil }
        guard let clean = PostLocationPolicy.normalizedName(name) else {
            throw BackendClientError.message("Give this location a name of 80 characters or fewer.")
        }
        if localState.supportsPostLocationNames != true {
            await prepareNamedPostLocations()
        }
        try requireActive()
        guard localState.supportsPostLocationNames == true else {
            throw BackendClientError.message("Named locations aren't available on this server yet. Your draft is still here. Try again after connecting or updating the server.")
        }
        return clean
    }

    // MARK: - Offline archive and durable publishing

    /// Completes when the edit is safely on this phone. Publishing and feedback
    /// use separate durable intents, so a slow upload can never lose its hash.
    func savePOIFeedback(memoryID: UUID, endorsement: RatedPOI.Endorsement?,
                         customEmoji: String? = nil, comment: String) async throws {
        try requireActive()
        guard !pendingMemoryMutations.contains(memoryID) else {
            throw BackendClientError.message("This check-in is being updated. Try again in a moment.")
        }
        guard let original = ownedMemories[memoryID], original.ownerId == user.id,
              original.kind == "poi", !deletedMemoryIDs.contains(memoryID),
              !localState.queued.contains(where: { $0.id == memoryID && $0.cancelled }) else {
            throw BackendClientError.message("You can only add a feeling to your own place check-in.")
        }
        let clean = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf16.count <= 1_000, !clean.contains("\0") else {
            throw BackendClientError.message("Keep your comment to 1,000 characters or fewer.")
        }
        guard customEmoji == nil || (endorsement == nil && POICustomFeeling.normalized(customEmoji) != nil) else {
            throw BackendClientError.message("Choose one of the available feelings.")
        }
        let feedback = BackendPOIFeedback(endorsement: endorsement?.rawValue, comment: clean, customEmoji: customEmoji)
        let previous = localState.poiFeedbackQueue?.first { $0.id == memoryID }
        if previous == nil, feedback == original.feedback || (feedback.isEmpty && original.feedback == nil) { return }
        let entry = QueuedPOIFeedback(id: memoryID, ownerID: user.id, revision: UUID(), feedback: feedback)
        // A confirmed synchronous publish can be visible before its background
        // archive refresh. Keep that parent alongside the durable edit too.
        if !localState.queued.contains(where: { $0.id == memoryID }),
           !localState.mine.contains(where: { $0.id == memoryID }) {
            localState.mine.append(privateOverrides[memoryID] ?? knownMemories[memoryID] ?? original)
        }
        var queue = localState.poiFeedbackQueue ?? []
        queue.removeAll { $0.id == memoryID }
        queue.append(entry)
        localState.poiFeedbackQueue = queue
        do { try await persistLocalState() }
        catch {
            if localState.poiFeedbackQueue?.first(where: { $0.id == memoryID })?.revision == entry.revision {
                localState.poiFeedbackQueue?.removeAll { $0.id == memoryID }
                if let previous { localState.poiFeedbackQueue?.append(previous) }
                rebuildLocalProjections()
            }
            throw error
        }
        try requireActive()
        feedbackRetryDates.removeValue(forKey: memoryID)
        feedbackRetryCounts.removeValue(forKey: memoryID)
        rebuildLocalProjections()
        startPendingSync()
    }

    private func applyingPendingPOIFeedback(to record: BackendMemory) -> BackendMemory {
        guard record.ownerId == user.id, record.kind == "poi",
              let pending = localState.poiFeedbackQueue?.first(where: {
                  $0.id == record.id && $0.ownerID == user.id
              }) else { return record }
        var result = record
        result.feedback = pending.feedback.isEmpty ? nil : pending.feedback
        return result
    }

    private var eligiblePOIFeedback: [QueuedPOIFeedback] {
        guard localState.supportsPOIFeedback != false else { return [] }
        return (localState.poiFeedbackQueue ?? []).filter { entry in
            entry.ownerID == user.id && entry.failure == nil && !deletedMemoryIDs.contains(entry.id)
                && (entry.feedback.customEmoji == nil || localState.supportsPOICustomFeelings != false)
                && !pendingMemoryMutations.contains(entry.id)
                && !localState.queued.contains(where: { $0.id == entry.id })
        }
    }

    /// A confirmed old server keeps the edit local without repeatedly calling
    /// an unsupported endpoint. A normal refresh checks again after an upgrade.
    private func refreshPOIFeedbackCapability(retryRejected: Bool = false) async {
        guard isActive, let supported = try? await api.postLocationCapabilities(), isActive else { return }
        localState.supportsPOIFeedback = supported.features?.poiFeedback == true
        localState.supportsPOICustomFeelings = supported.features?.poiCustomFeelings == true
        if retryRejected, localState.supportsPOIFeedback == true, var queued = localState.poiFeedbackQueue {
            for index in queued.indices {
                queued[index].failure = nil
                feedbackRetryDates.removeValue(forKey: queued[index].id)
                feedbackRetryCounts.removeValue(forKey: queued[index].id)
            }
            localState.poiFeedbackQueue = queued
        }
        try? await persistLocalState()
    }

    private func removePendingPOIFeedback(_ id: UUID) {
        localState.poiFeedbackQueue?.removeAll { $0.id == id }
        pendingPOIFeedbackIDs.remove(id)
        feedbackRetryCounts.removeValue(forKey: id)
        feedbackRetryDates.removeValue(forKey: id)
    }

    private func deferPOIFeedbackRetry(_ id: UUID) {
        let attempt = min(6, (feedbackRetryCounts[id] ?? 0) + 1)
        feedbackRetryCounts[id] = attempt
        feedbackRetryDates[id] = Date().addingTimeInterval(max(0.01, retryDelay(attempt)))
    }

    private func syncPendingPOIFeedback(respectingBackoff: Bool) async {
        guard isActive, syncAuthorized, !Task.isCancelled else { return }
        let ready = eligiblePOIFeedback.filter {
            !respectingBackoff || (feedbackRetryDates[$0.id] ?? .distantPast) <= Date()
        }
        guard !ready.isEmpty else { return }
        if localState.supportsPOIFeedback == nil || localState.supportsPOICustomFeelings == nil {
            await refreshPOIFeedbackCapability()
        }
        guard isActive, !Task.isCancelled else { return }
        guard localState.supportsPOIFeedback == true else {
            if localState.supportsPOIFeedback == nil { ready.forEach { deferPOIFeedbackRetry($0.id) } }
            return
        }
        for candidate in ready {
            guard let entry = eligiblePOIFeedback.first(where: { $0.id == candidate.id }) else { continue }
            if entry.feedback.customEmoji != nil, localState.supportsPOICustomFeelings != true {
                deferPOIFeedbackRetry(entry.id)
                continue
            }
            do {
                let saved = try await api.updatePOIFeedback(id: entry.id, feedback: entry.feedback,
                    includeCustomEmoji: localState.supportsPOICustomFeelings == true)
                try requireActive()
                guard !deletedMemoryIDs.contains(entry.id),
                      let latest = localState.poiFeedbackQueue?.first(where: { $0.id == entry.id }) else { continue }
                guard saved.id == entry.id, saved.ownerId == user.id, saved.kind == "poi",
                      saved.feedback == (entry.feedback.isEmpty ? nil : entry.feedback) else {
                    throw BackendClientError.message("The server didn't confirm your feeling. It is still saved on this phone.")
                }
                // Another local edit won while this request was in flight.
                guard latest.revision == entry.revision else { continue }
                invalidateRefresh()
                // Merge only the feedback. A concurrent visibility change or
                // deletion must never be undone by a late public response.
                func merge(_ record: BackendMemory) -> BackendMemory {
                    guard record.id == entry.id, record.ownerId == user.id else { return record }
                    var changed = record
                    changed.feedback = saved.feedback
                    return changed
                }
                localState.mine = localState.mine.map(merge)
                localState.profile = localState.profile.map(merge)
                localState.feed = localState.feed.map(merge)
                if let record = privateOverrides[entry.id] { privateOverrides[entry.id] = merge(record) }
                if let record = knownMemories[entry.id] { knownMemories[entry.id] = merge(record) }
                confirmedPOIFeedbackRevisions[entry.id, default: 0] += 1
                localState.poiFeedbackQueue?.removeAll { $0.id == entry.id && $0.revision == entry.revision }
                do { try await persistLocalState() }
                catch {
                    // Retrying a PUT after disk failure is safe and never
                    // republishes the parent's media or publication time.
                    if localState.poiFeedbackQueue?.contains(where: { $0.id == entry.id }) != true {
                        localState.poiFeedbackQueue = (localState.poiFeedbackQueue ?? []) + [entry]
                    }
                    throw error
                }
                feedbackRetryCounts.removeValue(forKey: entry.id)
                feedbackRetryDates.removeValue(forKey: entry.id)
                rebuildLocalProjections()
            } catch is CancellationError { return }
            catch {
                guard isActive, let index = localState.poiFeedbackQueue?.firstIndex(where: {
                    $0.id == entry.id && $0.revision == entry.revision
                }) else { continue }
                if case let BackendClientError.http(status, _, _) = error,
                   [400, 403, 404, 409, 410, 413, 415, 422].contains(status) {
                    localState.poiFeedbackQueue?[index].failure = "Saved on this phone. Pull to refresh and try again."
                } else { deferPOIFeedbackRetry(entry.id) }
                try? await persistLocalState()
                updatePendingStatuses()
            }
        }
    }

    func cacheVerifiedIdentity(profile: BackendUser? = nil) async throws {
        try requireActive()
        if let profile, profile.id == user.id {
            localState.user = profile
            applyProfile(profile)
        }
        try await persistLocalState()
        resumeVerifiedConnection()
    }

    func restoreCachedState() async -> Bool {
        do {
            guard var saved = try await stateDisk.load(), saved.ownerID == user.id,
                  saved.user.id == user.id, saved.server == api.baseURL.absoluteString,
                  saved.queued.allSatisfy({ $0.record.ownerId == user.id && $0.record.id == $0.id }),
                  (saved.poiFeedbackQueue ?? []).allSatisfy({ $0.ownerID == user.id }) else { return false }
            try requireActive()
            // A cached foreign Post may have been withdrawn while the app was
            // closed. Keep the owner's archive and upload queue available offline.
            let owner = user.id
            let foreignPost: (BackendMemory) -> Bool = { $0.kind == "reel" && $0.ownerId != owner }
            saved.feed.removeAll(where: foreignPost)
            saved.profile.removeAll(where: foreignPost)
            if saved.posts?.contains(where: foreignPost) == true {
                saved.posts?.removeAll(where: foreignPost)
                saved.postsHasLoadedPage = false
                saved.postsNextCursor = nil
            }
            localState = saved
            supportsRoadVideos = saved.supportsRoadVideos == true
            deletedMemoryIDs = saved.deleted
            privateOverrides = Dictionary(uniqueKeysWithValues: saved.privateOverrides.map { ($0.id, $0) })
            blockedUserIDs = saved.blocked
            mapExcludedMemoryIDs = saved.mapExcludedMemoryIDs ?? []
            hasMorePosts = saved.postsHasLoadedPage != true || saved.postsNextCursor != nil
            remember(saved.mine + saved.profile + saved.feed + publicPostRecords(saved.posts ?? []))
            publishPostFeed()
            await loadCachedMedia(saved.mine + saved.profile + saved.feed + (saved.posts ?? []) + saved.queued.map(\.record), identity: saved.user)
            try requireActive()
            applyProfile(saved.user)
            rebuildLocalProjections()
            observeConnection()
            return true
        } catch { return false }
    }

    func resumeVerifiedConnection() {
        guard isActive else { return }
        syncAuthorized = true
        observeConnection()
        startPendingSync()
    }

    func retryPendingPublications(id: UUID? = nil) {
        guard isActive else { return }
        for index in localState.queued.indices where id == nil || localState.queued[index].id == id {
            let key = localState.queued[index].id
            localState.queued[index].failure = nil
            syncRetryCounts.removeValue(forKey: key)
            syncRetryDates.removeValue(forKey: key)
        }
        if var feedback = localState.poiFeedbackQueue {
            for index in feedback.indices where id == nil || feedback[index].id == id {
                feedback[index].failure = nil
                feedbackRetryCounts.removeValue(forKey: feedback[index].id)
                feedbackRetryDates.removeValue(forKey: feedback[index].id)
            }
            localState.poiFeedbackQueue = feedback
        }
        updatePendingStatuses()
        Task { [weak self] in
            guard let self else { return }
            do {
                try await persistLocalState()
                syncRetryTask?.cancel()
                syncRetryTask = nil
                startPendingSync()
            }
            catch { if isActive { issue = error.localizedDescription } }
        }
    }

    private func observeConnection() {
        guard automaticallySync, observesConnectivity, pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, isActive else { return }
                connectionAvailable = available
                guard available else {
                    // Stop the unacknowledged chunk, not the durable upload.
                    // Reconnection queries the server's last committed offset.
                    syncTask?.cancel()
                    syncRetryTask?.cancel()
                    syncRetryTask = nil
                    return
                }
                if syncAuthorized { startPendingSync(resumeImmediately: true) }
                else { onConnectionAvailable?() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "maptalk.connection"))
        pathMonitor = monitor
        activationSubscription = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, isActive else { return }
                    backgroundExecutionExpired = false
                    if syncAuthorized { startPendingSync(resumeImmediately: true) }
                    else { onConnectionAvailable?() }
                }
            }
    }

    private func persistLocalState() async throws {
        try requireActive()
        localState.deleted = deletedMemoryIDs
        localState.privateOverrides = Array(privateOverrides.values)
        localState.blocked = blockedUserIDs
        localState.mapExcludedMemoryIDs = mapExcludedMemoryIDs
        localState.mine = currentRecords(localState.mine)
        localState.profile = currentRecords(localState.profile, publicOnly: true)
        localState.feed = currentRecords(localState.feed, publicOnly: true)
        if let posts = localState.posts { localState.posts = publicPostRecords(posts) }
        stateRevision += 1
        try await stateDisk.save(localState, revision: stateRevision)
        // No throwing cancellation check after the atomic write: callers must
        // not erase durable photo files thinking this save failed to commit.
    }

    private func remember(_ records: [BackendMemory]) {
        var updatedOwned = ownedMemories
        var changedOwned = false
        var profiles: [UUID: BackendUser] = [:]
        for record in records {
            knownMemories[record.id] = record
            if record.ownerId == user.id {
                if record.kind == "poi" || record.kind == "reel" && supportsPostPublication == true, let old = privateOverrides[record.id],
                   (record.editRevision ?? 0) > (old.editRevision ?? 0) {
                    privateOverrides[record.id] = record.visibility == "private" ? record : nil
                }
                updatedOwned[record.id] = applyingPendingPOIFeedback(to: record)
                changedOwned = true
            } else { profiles[record.owner.id] = record.owner }
            if let place = record.place, record.moderationStatus != "local_pending" {
                knownPlaceIDs.insert(place.id)
                if let sourceID = place.sourceId { placeAliases[sourceID] = place.id }
            }
        }
        // Row action subscribers need the completed metadata batch, not one
        // full-dictionary notification for every record in a warm refresh.
        if changedOwned { ownedMemories = updatedOwned }
        for profile in profiles.values { applyProfile(profile) }
    }

    private func loadCachedMedia(_ records: [BackendMemory], identity: BackendUser) async {
        let items = records.flatMap(\.attachedMedia) + records.compactMap { $0.owner.avatar } + [identity.avatar].compactMap { $0 }
        for item in items where localMedia[item.id] == nil {
            if let url = try? await mediaDisk.cachedURL(for: item.id, mimeType: item.mimeType), isActive {
                localMedia[item.id] = url
                if item.mimeType == "video/mp4", let poster = try? await mediaDisk.cachedPosterURL(for: item.id), isActive {
                    localPosters[item.id] = poster
                }
            }
        }
    }

    private func updatePendingStatuses() {
        pendingPOIFeedbackIDs = Set((localState.poiFeedbackQueue ?? []).filter {
            $0.ownerID == user.id && !deletedMemoryIDs.contains($0.id)
        }.map(\.id))
        var statuses: [UUID: PendingPublicationStatus] = [:]
        for entry in localState.queued where !entry.cancelled {
            if let failure = entry.failure { statuses[entry.id] = .failed(failure) }
            else if pendingPublications[entry.id] == .uploading { statuses[entry.id] = .uploading }
            else if pendingPublications[entry.id] == .processing { statuses[entry.id] = .processing }
            else { statuses[entry.id] = .waiting }
        }
        if pendingPublications != statuses { pendingPublications = statuses }
        publicationProgress = publicationProgress.filter { statuses[$0.key] != nil }
    }

    private func setPendingPublicationStatus(_ status: PendingPublicationStatus, for id: UUID) {
        guard pendingPublications[id] != status else { return }
        pendingPublications[id] = status
    }

    private func rebuildLocalProjections(hydratedMediaIDs: Set<UUID>? = nil) {
        guard isActive else { return }
        if let hydratedMediaIDs, hydratedMediaIDs.isEmpty { return }
        let queued = localState.queued.filter { !$0.cancelled && !deletedMemoryIDs.contains($0.id) }
        for entry in hydratedMediaIDs == nil ? queued : [] {
            for photo in entry.photos {
                localMedia[photo.id] = stateDisk.mediaURL(photo)
                let poster = stateDisk.posterURL(photo.id)
                if photo.isVideo, FileManager.default.fileExists(atPath: poster.path) { localPosters[photo.id] = poster }
            }
            for preview in entry.clusterPreviews ?? [] {
                if localMedia[preview.mediaID].map({ FileManager.default.fileExists(atPath: $0.path) }) != true {
                    localMedia[preview.mediaID] = stateDisk.mediaURL(preview.file)
                }
                let poster = stateDisk.posterURL(preview.file.id)
                if preview.file.isVideo, localPosters[preview.mediaID] == nil,
                   FileManager.default.fileExists(atPath: poster.path) { localPosters[preview.mediaID] = poster }
            }
        }
        let queuedIDs = Set(queued.map(\.id))
        let mine = currentRecords(localState.mine).filter { !queuedIDs.contains($0.id) } + queued.map(\.record)
        func isAffected(_ records: [BackendMemory]) -> Bool {
            guard let hydratedMediaIDs else { return true }
            return records.contains { record in
                record.attachedMedia.contains { hydratedMediaIDs.contains($0.id) }
                    || record.owner.avatar.map { hydratedMediaIDs.contains($0.id) } == true
            }
        }
        if hydratedMediaIDs == nil {
            remember(mine + localState.profile + localState.feed + publicPostRecords(localState.posts ?? []))
        } else {
            // Avatar lookups read the user registry rather than card fields.
            var profiles: [UUID: BackendUser] = [:]
            for record in localState.feed where record.ownerId != user.id && isAffected([record]) {
                profiles[record.owner.id] = record.owner
            }
            for profile in profiles.values { applyProfile(profile) }
        }
        let privateChanged = isAffected(mine)
        let clustersChanged = hydratedMediaIDs == nil || knownMemories.values.contains {
            $0.cluster != nil && isAffected([$0])
        }
        archive.withSnapshotUpdate {
            if privateChanged {
                let projection = project(mine)
                archive.replaceServerRecords(pois: projection.pois, reels: projection.reels)
            }
            if clustersChanged { rebuildClusterCatalogs() }
        }
        if isAffected(localState.profile) {
            replaceOwnPublicProjection(project(currentRecords(localState.profile, publicOnly: true)))
        }
        if isAffected(localState.feed) {
            let projection = project(currentRecords(localState.feed, publicOnly: true))
            feedPOIs.send(projection.pois)
            feedReels.send(projection.reels)
        }
        if isAffected(localState.posts ?? []) { publishPostFeed() }
        if hydratedMediaIDs == nil {
            publishFeedRecords()
            updatePendingStatuses()
        }
    }

    private func publishFeedRecords() {
        guard isActive else { return }
        // Never derive this from knownMemories: that dictionary also contains
        // private, profile-history and arbitrary map-search records. Pending
        // publications remain local previews until the server confirms them.
        let queuedIDs = Set(localState.queued.map(\.id))
        let records = currentRecords(localState.feed, publicOnly: true)
            .filter { !queuedIDs.contains($0.id) }
            .sorted { $0.activityDate == $1.activityDate ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate }
            .map { record in
                var current = applyingPendingPOIFeedback(to: record)
                if let identity = profileMetadata[record.ownerId] { current.owner = identity }
                return current
            }
        feedRecords.send(records)
        publishRoadRecords(publicFeed: records)
    }

    private func publishRoadRecords(publicFeed: [BackendMemory]) {
        roadExpiryTask?.cancel()
        roadExpiryTask = nil
        let queued = localState.queued.filter { !$0.cancelled && $0.record.ownerId == user.id && $0.record.kind == "road" }
        let mine = currentRecords(localState.mine.filter { $0.kind == "road" && $0.ownerId == user.id } + queued.map(\.record))
        let now = Date()
        let authorized = publicFeed.filter {
            $0.kind == "road" && $0.ownerId != user.id && Self.isPubliclyVisible($0) &&
            min($0.expiresAt, Self.publicExpiry(for: $0)) > now
        }
        var unique: [UUID: BackendMemory] = [:]
        for record in authorized + mine where Self.isRoadVideo(record) { unique[record.id] = record }
        roadRecords.send(unique.values.sorted {
            $0.activityDate == $1.activityDate ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate
        })
        // A friend's line expires; the owner's road only leaves the 24h avatar
        // rail. Wake the same projection once at the next boundary, even idle.
        let nextOwnStoryExpiry = mine.lazy.map { StoryReadKeys.expiresAt(forActivityAt: $0.activityDate) }
            .filter { $0 > now }.min()
        let nextFriendExpiry = authorized.map { min($0.expiresAt, Self.publicExpiry(for: $0)) }.min()
        guard let expiry = [nextOwnStoryExpiry, nextFriendExpiry].compactMap({ $0 }).min() else { return }
        roadExpiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.05, expiry.timeIntervalSinceNow))) } catch { return }
            guard let self, isActive else { return }
            publishRoadRecords(publicFeed: feedRecords.value)
        }
    }

    private static func isRoadVideo(_ record: BackendMemory) -> Bool {
        guard record.kind == "road", record.owner.id == record.ownerId, record.place == nil, record.cluster == nil,
              let trace = record.roadTrace, (2...128).contains(trace.count),
              record.media.count == 1, record.media.first?.mimeType == "video/mp4" else { return false }
        return trace.allSatisfy { CLLocationCoordinate2DIsValid(.init(latitude: $0.latitude, longitude: $0.longitude)) }
    }

    /// Own check-in rows may show an already-cached poster, but scrolling the
    /// archive must never fetch a trail video or borrow a different item's thumbnail.
    func cachedRoadPoster(for record: BackendMemory) -> URL? {
        guard isActive, record.ownerId == user.id, record.kind == "road",
              !deletedMemoryIDs.contains(record.id),
              let owned = ownedMemories[record.id], owned.ownerId == user.id, owned.kind == "road",
              let mediaID = record.media.first?.id, owned.media.first?.id == mediaID else { return nil }
        return localPosters[mediaID]
    }

    /// Replay an exact visible road, not any media ID found in an old cache.
    /// Foreign road access is checked with the server even when its video is on disk.
    func roadVideoURL(for id: UUID) async throws -> URL {
        try requireActive()
        guard let road = roadRecords.value.first(where: { $0.id == id }),
              let medium = road.media.first else { throw BackendClientError.message("This road is no longer available.") }
        if road.ownerId != user.id {
            guard min(road.expiresAt, Self.publicExpiry(for: road)) > .now else { throw CancellationError() }
            do {
                let current = try await api.memory(id: id)
                try requireActive()
                guard current.id == id, current.ownerId == road.ownerId, Self.isPubliclyVisible(current),
                      Self.isRoadVideo(current), current.media.first?.id == medium.id,
                      min(current.expiresAt, Self.publicExpiry(for: current)) > .now else {
                    throw BackendClientError.http(status: 404, message: "This road is no longer available.")
                }
            } catch let error as BackendClientError {
                if case let .http(status, _, _) = error, [403, 404, 410].contains(status), isActive {
                    // Do not let an earlier in-flight feed GET restore a just-denied trail.
                    invalidateRefresh()
                    knownMemories.removeValue(forKey: id)
                    localState.feed.removeAll { $0.id == id }
                    publishFeedRecords()
                    publicContentChanges.send([id])
                    try? await persistLocalState()
                }
                throw error
            }
        }
        try requireActive()
        guard roadRecords.value.contains(where: { $0.id == id && $0.media.first?.id == medium.id }) else { throw CancellationError() }
        try await prepareMedium(medium, contentRevision: publicContentRevision)
        try requireActive()
        guard roadRecords.value.contains(where: { $0.id == id && $0.media.first?.id == medium.id }),
              let url = localMedia[medium.id] else { throw CancellationError() }
        return url
    }

    private func publicPostRecords(_ records: [BackendMemory]) -> [BackendMemory] {
        let queuedIDs = Set(localState.queued.map(\.id))
        var seen = Set<UUID>()
        return currentRecords(records, publicOnly: true)
            .filter { $0.kind == "reel" && !queuedIDs.contains($0.id) && seen.insert($0.id).inserted }
            .sorted { $0.activityDate == $1.activityDate ? $0.id.uuidString > $1.id.uuidString : $0.activityDate > $1.activityDate }
            .map { record in
                var current = record
                if let identity = profileMetadata[record.ownerId] { current.owner = identity }
                return current
            }
    }

    private func publishPostFeed() {
        guard isActive else { return }
        let records = publicPostRecords(localState.posts ?? [])
        postFeedRecords.send(records)
        let reels = Dictionary(project(records).reels.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        postFeedReels.send(records.compactMap { reels[$0.id] })
    }

    func enqueuePublish(_ draft: MapTalkPublishDraft, audience: MapPublishAudience,
                        location: CLLocation, requestID: UUID) async throws -> BackendPublishResult {
        try requireActive()
        guard !isEnqueuing else { throw BackendClientError.message("Your memory is being saved on this phone.") }
        guard !deletedMemoryIDs.contains(requestID) else { throw BackendClientError.message("This post was deleted.") }
        if let previous = localState.queued.first(where: { $0.id == requestID }) {
            return try localResult(for: previous.record)
        }
        isEnqueuing = true
        defer { isEnqueuing = false }
        let publicationDate = Date()
        let kind = if case .place = draft { "poi" } else { "reel" }
        var input = BackendMemoryInput(id: requestID, kind: kind,
            visibility: audience == .livePublic ? "public" : "private",
            location: .init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
        // Persist once before any file work or upload; retries resend this exact instant.
        input.capturedAt = publicationDate.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        var sources: [URL] = []
        var contentTypes: [String] = []
        var posters: [URL?] = []
        var place: BackendPlace?
        var cluster: BackendCluster?
        switch draft {
        case let .reel(reel):
            input.locationName = try await validatedPostLocationName(reel.location?.locationName)
            input.locationId = await supportedPostLocationIdentity(reel.location?.locationID)
            try requireActive()
            if let source = reel.bubbleSource {
                let selection = try makeClusterSelection(source, parentID: requestID)
                input.cluster = selection.input
                cluster = selection.snapshot
            }
            input.caption = reel.text
            for attachment in reel.attachments {
                switch attachment.kind {
                case let .photo(url): sources.append(url); contentTypes.append("image/jpeg"); posters.append(nil)
                case let .video(url, poster): sources.append(url); contentTypes.append("video/mp4"); posters.append(poster)
                case .emoji: throw BackendClientError.message("Choose photos or videos for this Reel.")
                }
            }
        case let .place(value):
            switch value.target {
            case let .new(name, category):
                // A stable source also joins subsequent offline visits to this
                // provisional place, without treating a local ID as a server ID.
                input.place = .init(name: name, category: category.rawValue, sourceId: requestID)
                place = BackendPlace(id: requestID, sourceId: requestID, name: name, category: category.rawValue, coordinate: input.location)
            case let .existing(rated):
                let selected = canonicalPlaceForSelection(rated.poi)
                guard POISelectionPolicy.canPublish(at: selected.coordinate, kind: selected.directoryKind,
                    from: location) else {
                    throw BackendClientError.message("Choose a place within 500 m of your current location.")
                }
                let distance = POISelectionPolicy.distance(from: location.coordinate, to: selected.coordinate)
                if distance > POISelectionPolicy.nearbyRadius {
                    // Capability is warmed while composing. Never make an
                    // offline publish tap wait for a network probe, or enqueue
                    // a new payload that the old server will refuse later.
                    guard let supportedRadius = localState.poiCheckInRadiusMeters,
                          supportedRadius.isFinite, supportedRadius >= POISelectionPolicy.searchRadius else {
                        throw BackendClientError.message("This server still supports check-ins within 150 m. Choose a closer place, or try again after the server update.")
                    }
                }
                let canonical = selected.id
                if knownPlaceIDs.contains(canonical) { input.placeId = canonical }
                else {
                    input.place = .init(name: selected.name, category: selected.category.rawValue,
                        coordinate: .init(latitude: selected.coordinate.latitude, longitude: selected.coordinate.longitude),
                        sourceId: rated.poi.id, directoryKind: selected.directoryKind?.rawValue)
                }
                place = BackendPlace(id: canonical, sourceId: rated.poi.id, name: selected.name,
                    category: selected.category.rawValue,
                    coordinate: .init(latitude: selected.coordinate.latitude, longitude: selected.coordinate.longitude),
                    directoryKind: selected.directoryKind?.rawValue)
            }
            if let media = value.media {
                switch media.kind {
                case let .photo(url): sources = [url]; contentTypes = ["image/jpeg"]; posters = [nil]
                case let .video(url, poster): sources = [url]; contentTypes = ["video/mp4"]; posters = [poster]
                }
            }
        }
        let record = try await persistNewPublication(input: input, createdAt: publicationDate, sources: sources,
            contentTypes: contentTypes, posters: posters, place: place, cluster: cluster)
        let result = try localResult(for: record)
        startPendingSync()
        return result
    }

    /// Capture has already ended and explicitly opted in before this call. No GPS
    /// lookup, directory POI creation, or fabricated Post is involved.
    @discardableResult
    func enqueueRoadVideo(videoURL: URL, posterURL: URL? = nil, trace: [CLLocationCoordinate2D],
                          audience: MapPublishAudience, requestID: UUID) async throws -> BackendMemory {
        try requireActive()
        guard !deletedMemoryIDs.contains(requestID) else { throw BackendClientError.message("This recording was deleted.") }
        if let previous = localState.queued.first(where: { $0.id == requestID })?.record ?? ownedMemories[requestID] {
            guard Self.isRoadVideo(previous), previous.ownerId == user.id else {
                throw BackendClientError.message("This recording couldn't be resumed.")
            }
            return previous
        }
        guard !isEnqueuing else { throw BackendClientError.message("Your memory is being saved on this phone.") }
        isEnqueuing = true
        defer { isEnqueuing = false }
        guard (2...128).contains(trace.count), let first = trace.first, trace.allSatisfy(CLLocationCoordinate2DIsValid),
              videoURL.isFileURL else { throw BackendClientError.message("Record a short video with a GPS trail first.") }
        var distance = 0.0
        for (a, b) in zip(trace, trace.dropFirst()) {
            // Share the API's spherical definition at both acceptance boundaries.
            let r = Double.pi / 180
            let dy = sin((b.latitude - a.latitude) * r / 2)
            let dx = sin((b.longitude - a.longitude) * r / 2)
            let h = dy * dy + cos(a.latitude * r) * cos(b.latitude * r) * dx * dx
            distance += 12_742_000 * asin(sqrt(min(1, max(0, h))))
        }
        guard (10...5_000).contains(distance) else { throw BackendClientError.message("Record a stretch between 10 m and 5 km.") }
        // A confirmed capability survives offline launches. Only an unknown
        // server is probed here; normally the camera/refresh already warmed it.
        if !supportsRoadVideos { await prepareRoadVideoCapability() }
        try requireActive()
        guard supportsRoadVideos else { throw BackendClientError.message("Road recording isn't available on this server yet.") }
        let publicationDate = Date()
        var input = BackendMemoryInput(id: requestID, kind: "road",
            visibility: audience == .livePublic ? "public" : "private",
            location: .init(latitude: first.latitude, longitude: first.longitude))
        input.capturedAt = publicationDate.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        input.roadTrace = trace.map { .init(latitude: $0.latitude, longitude: $0.longitude) }
        let record = try await persistNewPublication(input: input, createdAt: publicationDate, sources: [videoURL],
            contentTypes: ["video/mp4"], posters: [posterURL], place: nil, cluster: nil)
        startPendingSync()
        return record
    }

    private func persistNewPublication(input: BackendMemoryInput, createdAt publicationDate: Date,
                                       sources: [URL], contentTypes: [String], posters: [URL?],
                                       place: BackendPlace?, cluster: BackendCluster?) async throws -> BackendMemory {
        let requestID = input.id
        let photos = contentTypes.map { QueuedPublication.Photo(id: UUID(), mimeType: $0) }
        let record = BackendMemory(id: requestID, ownerId: user.id, owner: localState.user, kind: input.kind,
            visibility: "private", location: input.location, caption: input.caption ?? "", place: place,
            media: photos.map { BackendMedia(id: $0.id, mimeType: $0.contentType, byteCount: 0, path: "/v1/media/\($0.id.uuidString.lowercased())") },
            createdAt: publicationDate, publishedAt: nil, expiresAt: .distantFuture, moderationStatus: "local_pending",
            cluster: cluster, locationName: input.locationName, locationId: input.locationId, roadTrace: input.roadTrace)
        var entry = QueuedPublication(input: input, record: record, photos: photos)
        try await stateDisk.copyMedia(sources, items: photos, posters: posters)
        do {
            // Keep any already-available member media with the durable intent,
            // including across sign-out or source-upload file cleanup.
            var seen = Set<UUID>()
            let previewMedia = (cluster?.members.flatMap(\.media) ?? []).filter {
                seen.insert($0.id).inserted && localMedia[$0.id] != nil
            }
            let previews = previewMedia.map {
                QueuedPublication.ClusterPreview(mediaID: $0.id, file: .init(id: UUID(), mimeType: $0.mimeType))
            }
            entry.clusterPreviews = previews.isEmpty ? nil : previews
            try await stateDisk.copyMedia(previewMedia.compactMap { localMedia[$0.id] },
                items: previews.map(\.file), posters: previewMedia.map { localPosters[$0.id] })
            try requireActive()
            localState.queued.append(entry)
            try await persistLocalState()
        } catch {
            // Session expiry may already have persisted this intent for the
            // next sign-in. Never delete its photos after that handoff.
            if isActive {
                localState.queued.removeAll { $0.id == requestID }
                stateDisk.removePhotos(photos.map(\.id) + (entry.clusterPreviews ?? []).map { $0.file.id })
            }
            throw error
        }
        try requireActive()
        rebuildLocalProjections()
        return record
    }

    private func localResult(for record: BackendMemory) throws -> BackendPublishResult {
        let result = project([record])
        if let reel = result.reels.first { return .reel(reel) }
        if let poi = result.pois.first { return .poi(poi) }
        throw BackendClientError.message("This memory couldn't be prepared. Try again.")
    }

    private func startPendingSync(resumeImmediately: Bool = false) {
        if resumeImmediately {
            syncRetryTask?.cancel()
            syncRetryTask = nil
            syncRetryDates.removeAll()
            feedbackRetryDates.removeAll()
        }
        guard automaticallySync, syncAuthorized, isActive, connectionAvailable != false,
              !backgroundExecutionExpired, syncTask == nil,
              localState.queued.contains(where: { $0.cancelled || $0.failure == nil })
                || !eligiblePOIFeedback.isEmpty else { return }
        syncRetryTask?.cancel()
        syncRetryTask = nil
        syncTask = Task { [weak self] in
            guard let self else { return }
            beginSyncBackgroundGrace()
            await syncPendingPublications(respectingBackoff: true)
            endSyncBackgroundGrace()
            syncTask = nil
            schedulePendingRetry()
        }
    }

    private func schedulePendingRetry() {
        guard automaticallySync, isActive, syncAuthorized, connectionAvailable != false,
              !backgroundExecutionExpired else { return }
        var dates = localState.queued.filter { entry in
            if entry.cancelled { return true }
            guard entry.failure == nil else { return false }
            // A blocked source owns its retry/error UI. Do not wake forever
            // just to discover that its dependent cluster is still waiting.
            guard let cluster = entry.input.cluster else { return true }
            return !localState.queued.contains { cluster.memoryIds.contains($0.id) }
        }
            .map { syncRetryDates[$0.id] ?? Date() }
        dates += eligiblePOIFeedback.map { feedbackRetryDates[$0.id] ?? Date() }
        guard let next = dates.min() else { return }
        let delay = max(0.01, next.timeIntervalSinceNow)
        syncRetryTask?.cancel()
        syncRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, isActive else { return }
            syncRetryTask = nil
            startPendingSync()
        }
    }

    private func beginSyncBackgroundGrace() {
        guard backgroundTask == .invalid else { return }
        // A short OS-granted window can finish the current chunk when leaving
        // the app. It is not a promise of unlimited background uploading.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "MapTalk upload") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                backgroundExecutionExpired = true
                syncTask?.cancel()
                syncRetryTask?.cancel()
                syncRetryTask = nil
                endSyncBackgroundGrace()
            }
        }
    }

    private func endSyncBackgroundGrace() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// Also callable by isolated tests; never retries with a new post/photo ID.
    func syncPendingPublications(respectingBackoff: Bool = false) async {
        guard syncAuthorized, isActive, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false; currentSyncID = nil }
        let ids = localState.queued.map(\.id)
        for id in ids {
            guard let entry = localState.queued.first(where: { $0.id == id }), entry.cancelled || entry.failure == nil else { continue }
            if respectingBackoff, let next = syncRetryDates[id], next > Date() { continue }
            if !entry.cancelled, let cluster = entry.input.cluster,
               localState.queued.contains(where: { cluster.memoryIds.contains($0.id) }) {
                // Sources can fail/back off independently. Never send the
                // parent early (404), nor permanently fail it just for waiting.
                setPendingPublicationStatus(.waiting, for: id)
                syncRetryDates[id] = Date().addingTimeInterval(max(1, retryDelay(1)))
                continue
            }
            currentSyncID = id
            var reconcilingVideoUpload = false
            var failurePhase: QueuedPublication.FailureDiagnostic.Phase = entry.cancelled ? .cancellation : .mediaUpload
            do {
                try Task.checkCancellation()
                try requireActive()
                if entry.cancelled { try await finishCancelledPublication(id); continue }
                setPendingPublicationStatus(.uploading, for: id)
                for photo in entry.photos where photo.uploaded == nil {
                    let url = stateDisk.mediaURL(photo)
                    try requireActive()
                    guard let current = localState.queued.first(where: { $0.id == id }), !current.cancelled else { break }
                    let finishedCount = current.photos.filter { $0.uploaded != nil }.count
                    let attachmentCount = max(1, current.photos.count)
                    setPendingPublicationStatus(.uploading, for: id)
                    let confirmedProgress = Double(finishedCount) / Double(attachmentCount)
                    // Keep the last acknowledged fraction while PUT reconciles
                    // an interrupted video. Its response is authoritative and
                    // may reset this if the server expired/restarted the upload.
                    publicationProgress[id] = photo.isVideo
                        ? max(publicationProgress[id] ?? confirmedProgress, confirmedProgress)
                        : confirmedProgress
                    let media: BackendMedia
                    failurePhase = .mediaUpload
                    if photo.isVideo {
                        reconcilingVideoUpload = true
                        media = try await api.uploadVideo(at: url, idempotencyKey: photo.id,
                            checkActive: { [weak self] in
                                guard let self else { throw CancellationError() }
                                try requireActive()
                                guard localState.queued.contains(where: { $0.id == id && !$0.cancelled }) else { throw CancellationError() }
                            }, onProgress: { [weak self] fraction in
                                guard let self, canUpdatePublicationProgress(id) else { return }
                                publicationProgress[id] = (Double(finishedCount) + fraction) / Double(attachmentCount)
                                setPendingPublicationStatus(.uploading, for: id)
                            }, onProcessing: { [weak self] in
                                guard let self, canUpdatePublicationProgress(id) else { return }
                                failurePhase = .videoProcessing
                                setPendingPublicationStatus(.processing, for: id)
                            })
                        reconcilingVideoUpload = false
                    } else {
                        let data = try await Task.detached { try Data(contentsOf: url) }.value
                        try Task.checkCancellation()
                        media = try await api.uploadMedia(data, mimeType: photo.contentType, idempotencyKey: photo.id)
                    }
                    try requireActive()
                    guard let index = localState.queued.firstIndex(where: { $0.id == id }),
                          let photoIndex = localState.queued[index].photos.firstIndex(where: { $0.id == photo.id }) else { throw CancellationError() }
                    localState.queued[index].photos[photoIndex].uploaded = media
                    failurePhase = .localCommit
                    try await persistLocalState()
                    if canUpdatePublicationProgress(id) {
                        publicationProgress[id] = Double(finishedCount + 1) / Double(attachmentCount)
                        setPendingPublicationStatus(.uploading, for: id)
                    }
                }
                guard let index = localState.queued.firstIndex(where: { $0.id == id }) else { continue }
                if localState.queued[index].cancelled { try await finishCancelledPublication(id); continue }
                // Video processing is complete. Photo uploads and the final
                // post confirmation use the ordinary uploading state again.
                setPendingPublicationStatus(.uploading, for: id)
                localState.queued[index].input.mediaIds = localState.queued[index].photos.compactMap { $0.uploaded?.id }
                localState.queued[index].attemptedPost = true
                failurePhase = .localCommit
                try await persistLocalState()
                guard let sending = localState.queued.first(where: { $0.id == id }), !sending.cancelled else { continue }
                failurePhase = .publication
                let saved = try await api.publish(sending.input)
                try requireActive()
                if sending.input.kind == "road" {
                    guard Self.isRoadVideo(saved), saved.id == id, saved.ownerId == user.id,
                          saved.visibility == sending.input.visibility,
                          saved.roadTrace == sending.input.roadTrace,
                          saved.media.map(\.id) == sending.input.mediaIds else {
                        throw BackendClientError.message("Couldn't confirm the recorded road. Your local recording is safe.")
                    }
                }
                if localState.queued.first(where: { $0.id == id })?.cancelled == true {
                    try await finishCancelledPublication(id)
                    continue
                }
                failurePhase = .localCommit
                // Keep a cached copy after removing durable outbox files.
                for (photo, media) in zip(sending.photos, saved.media) {
                    let url = stateDisk.mediaURL(photo)
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    localMedia[media.id] = try await mediaDisk.write(data, for: media.id, mimeType: media.mimeType)
                    if media.mimeType == "video/mp4" {
                        localPosters[media.id] = try await mediaDisk.cachedPosterURL(for: media.id)
                    }
                }
                let clusterMedia = Dictionary((saved.cluster?.members.flatMap(\.media) ?? [])
                    .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for preview in sending.clusterPreviews ?? [] {
                    guard let media = clusterMedia[preview.mediaID] else { continue }
                    let url = stateDisk.mediaURL(preview.file)
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    localMedia[media.id] = try await mediaDisk.write(data, for: media.id, mimeType: media.mimeType)
                    if media.mimeType == "video/mp4" {
                        localPosters[media.id] = try await mediaDisk.cachedPosterURL(for: media.id)
                    }
                }
                try requireActive()
                if localState.queued.first(where: { $0.id == id })?.cancelled == true {
                    try await finishCancelledPublication(id)
                    continue
                }
                invalidateRefresh()
                if let source = sending.record.place?.id, let destination = saved.place?.id {
                    try archive.remapPOIReference(from: source, to: destination)
                    for index in localState.queued.indices where localState.queued[index].record.place?.id == source {
                        localState.queued[index].record.place = saved.place
                    }
                }
                remapQueuedClusterSource(from: sending.record, to: saved)
                localState.mine.removeAll { $0.id == id }
                localState.mine.insert(saved, at: 0)
                if Self.isPubliclyVisible(saved) {
                    restoreMapEligibility(from: [saved], ifRevision: mapCacheRevision)
                    localState.profile.removeAll { $0.id == id }
                    localState.profile.insert(saved, at: 0)
                    localState.feed.removeAll { $0.id == id }
                    localState.feed.insert(saved, at: 0)
                    if saved.kind == "reel" {
                        localState.posts = [saved] + (localState.posts ?? []).filter { $0.id != id }
                    }
                }
                localState.queued.removeAll { $0.id == id }
                do { try await persistLocalState() }
                catch {
                    // Disk full after a confirmed response: preserve the exact
                    // durable intent so a restart can safely reconcile it.
                    localState.queued.append(sending)
                    throw error
                }
                stateDisk.removePhotos(sending.photos.map(\.id) + (sending.clusterPreviews ?? []).map { $0.file.id })
                syncRetryCounts.removeValue(forKey: id)
                syncRetryDates.removeValue(forKey: id)
                for item in sending.photos {
                    localMedia.removeValue(forKey: item.id)
                    localPosters.removeValue(forKey: item.id)
                }
                if saved.kind == "poi" { invalidatePOISocialReads() }
                remember([saved])
                rebuildLocalProjections()
            } catch is CancellationError {
                if localState.queued.contains(where: { $0.id == id && !$0.cancelled }) {
                    setPendingPublicationStatus(.waiting, for: id)
                }
                return
            }
            catch {
                guard isActive else { return }
                if let index = localState.queued.firstIndex(where: { $0.id == id }) {
                    let permanent: Bool
                    if case let BackendClientError.http(status, _, code) = error {
                        let reconcile = reconcilingVideoUpload
                            && ["upload_offset_mismatch", "upload_incomplete", "incomplete_body", "not_found"].contains(code ?? "")
                        permanent = !reconcile && [400, 403, 404, 409, 410, 413, 415, 422].contains(status)
                    } else { permanent = error is CocoaError }
                    let message = publicationFailureMessage(error)
                    localState.queued[index].lastFailure = publicationFailureDiagnostic(error,
                        phase: localState.queued[index].cancelled ? .cancellation : failurePhase)
                    if permanent { localState.queued[index].failure = message }
                    // Cancellation remains eligible until the server confirms
                    // its tombstone and media cleanup. Even a permanent-looking
                    // cleanup refusal (e.g. media_in_use) must back off rather
                    // than bypassing failure and spinning on the next tick.
                    if !permanent || localState.queued[index].cancelled {
                        let attempt = min(6, (syncRetryCounts[id] ?? 0) + 1)
                        syncRetryCounts[id] = attempt
                        syncRetryDates[id] = Date().addingTimeInterval(max(0.01, retryDelay(attempt)))
                    }
                    setPendingPublicationStatus(permanent ? .failed(message) : .waiting, for: id)
                    try? await persistLocalState()
                    updatePendingStatuses()
                    // A single interrupted video must not strand independent
                    // photos/posts behind it. Each entry has bounded backoff.
                }
            }
        }
        await syncPendingPOIFeedback(respectingBackoff: respectingBackoff)
    }

    private func canUpdatePublicationProgress(_ id: UUID) -> Bool {
        isActive && !Task.isCancelled && currentSyncID == id
            && localState.queued.contains { $0.id == id && !$0.cancelled }
    }

    /// Source post IDs never change. Only provisional media/place identities
    /// change on confirmation; keep the selected caption/order frozen locally.
    private func remapQueuedClusterSource(from original: BackendMemory, to saved: BackendMemory) {
        let mediaIDs = Dictionary(zip(original.media.map(\.id), saved.media.map(\.id)), uniquingKeysWith: { first, _ in first })
        for index in localState.queued.indices {
            guard var cluster = localState.queued[index].record.cluster,
                  let memberIndex = cluster.members.firstIndex(where: { $0.id == original.id }) else { continue }
            let member = cluster.members[memberIndex]
            cluster.members[memberIndex] = BackendMemory(id: member.id, ownerId: member.ownerId, owner: member.owner,
                kind: member.kind, visibility: member.visibility, location: member.location, caption: member.caption,
                place: saved.place, media: saved.media, createdAt: member.createdAt, publishedAt: saved.publishedAt,
                expiresAt: saved.expiresAt, moderationStatus: saved.moderationStatus,
                locationName: member.locationName, locationId: member.locationId, feedback: member.feedback)
            localState.queued[index].record.cluster = cluster
            if let previews = localState.queued[index].clusterPreviews {
                localState.queued[index].clusterPreviews = previews.map { preview in
                    var updated = preview
                    updated.mediaID = mediaIDs[preview.mediaID] ?? preview.mediaID
                    return updated
                }
            }
        }
    }

    private func publicationFailureMessage(_ error: Error) -> String {
        if case let BackendClientError.http(_, _, code) = error {
            if code == "media_quota" {
                return "Your storage is full. Delete an older post to free space, then retry. Your media is saved on this phone."
            }
            // Server/decoder diagnostics are not instructions for the person
            // publishing. In particular, a validation error alone cannot prove
            // their original video is damaged. The local preview stays usable.
            return "Couldn't publish yet. Your post is saved on this phone. Please try again."
        }
        if error is CocoaError {
            return "The saved media couldn't be read. Your post is still on this phone; check available storage and retry."
        }
        return "Couldn't publish yet. Your post is saved on this phone. Please try again."
    }

    private func publicationFailureDiagnostic(_ error: Error,
        phase: QueuedPublication.FailureDiagnostic.Phase) -> QueuedPublication.FailureDiagnostic {
        let status: Int?
        let code: String?
        switch error {
        case let BackendClientError.http(httpStatus, _, serverCode):
            status = httpStatus
            // Error codes are identifiers, not a second channel for arbitrary
            // server text. Discard unexpected values instead of persisting it.
            code = serverCode.flatMap { value in
                guard !value.isEmpty, value.utf8.count <= 80,
                      value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else { return nil }
                return value
            }
        case BackendClientError.unauthorized:
            status = 401
            code = nil
        default:
            status = nil
            code = nil
        }
        return .init(phase: phase, httpStatus: status, code: code, occurredAt: Date())
    }

    private func cancelQueuedPublication(id: UUID) async throws {
        guard let index = localState.queued.firstIndex(where: { $0.id == id }) else { return }
        let original = localState.queued[index]
        let originalFeedback = localState.poiFeedbackQueue
        localState.queued[index].cancelled = true
        deletedMemoryIDs.insert(id)
        removePendingPOIFeedback(id)
        do { try await persistLocalState() }
        catch {
            if let index = localState.queued.firstIndex(where: { $0.id == id }) { localState.queued[index] = original }
            deletedMemoryIDs.remove(id)
            localState.poiFeedbackQueue = originalFeedback
            updatePendingStatuses()
            throw error
        }
        ownedMemories.removeValue(forKey: id)
        knownMemories.removeValue(forKey: id)
        finishMemoryMutation(original.record, deleted: true)
        rebuildLocalProjections()
        if currentSyncID == id { syncTask?.cancel() }
        startPendingSync(resumeImmediately: true)
    }

    private func finishCancelledPublication(_ id: UUID) async throws {
        guard let entry = localState.queued.first(where: { $0.id == id }) else { return }
        // This server-side tombstone also blocks a late POST whose response
        // was lost. A plain DELETE/404 would not prove cancellation succeeded.
        try await api.deleteMemory(id: id, cancelPending: true)
        // Resolve even uploads whose success response was lost, without
        // uploading them again or leaking their storage quota.
        for photo in entry.photos { try await api.cancelPhotoUpload(key: photo.id) }
        try requireActive()
        localState.queued.removeAll { $0.id == id }
        do { try await persistLocalState() }
        catch { localState.queued.append(entry); throw error }
        stateDisk.removePhotos(entry.photos.map(\.id) + (entry.clusterPreviews ?? []).map { $0.file.id })
        for preview in entry.clusterPreviews ?? [] where localMedia[preview.mediaID] == stateDisk.mediaURL(preview.file) {
            localMedia.removeValue(forKey: preview.mediaID)
            localPosters.removeValue(forKey: preview.mediaID)
        }
        // Cancellation can arrive while a confirmed upload is being copied to
        // the playback cache. Remove both provisional and server media IDs.
        let cancelledMedia = Set(entry.photos.map(\.id) + entry.photos.compactMap { $0.uploaded?.id })
        for id in cancelledMedia {
            mediaDownloads.removeValue(forKey: id)?.cancel()
            localMedia.removeValue(forKey: id)
            localPosters.removeValue(forKey: id)
        }
        mediaDisk.remove(cancelledMedia)
        rebuildLocalProjections()
    }

    func clearLocalMedia(preservePendingPublications: Bool = false, preservePendingPOIFeedback: Bool = false) {
        // The account owns a store for one signed-in lifetime. Awaited work from
        // that lifetime must never repopulate its cache after sign-out.
        isActive = false
        inlineBubbleAccessChanges.send(())
        postReactions.endSession()
        inboxGeneration &+= 1
        conversationsCursor = nil
        roadExpiryTask?.cancel()
        roadCapabilityTask?.cancel()
        supportsRoadVideos = false
        roadRecords.send([])
        invalidatePOISocialReads()
        savedPlaceStates.removeAll()
        savedPlaces.removeAll()
        conversations.removeAll()
        socialWrites.removeAll()
        socialItemRevisions.removeAll()
        invalidatePostReads()
        withdrawnPostIDs.removeAll()
        syncAuthorized = false
        syncTask?.cancel()
        syncTask = nil
        syncRetryTask?.cancel()
        syncRetryTask = nil
        syncRetryDates.removeAll()
        syncRetryCounts.removeAll()
        feedbackRetryDates.removeAll()
        feedbackRetryCounts.removeAll()
        confirmedPOIFeedbackRevisions.removeAll()
        endSyncBackgroundGrace()
        pathMonitor?.cancel()
        pathMonitor = nil
        activationSubscription = nil
        pendingPublications.removeAll()
        publicationProgress.removeAll()
        let feedbackIDs = Set((localState.poiFeedbackQueue ?? []).map(\.id))
        let keepFeedback = preservePendingPublications || preservePendingPOIFeedback
        let preserved = keepFeedback ? BackendLocalState(ownerID: user.id,
            server: api.baseURL.absoluteString, user: localState.user,
            queued: preservePendingPublications ? localState.queued : [],
            deleted: localState.deleted) : nil
        var durable = preserved
        durable?.mine = currentRecords(localState.mine.filter { feedbackIDs.contains($0.id) })
        durable?.poiFeedbackQueue = localState.poiFeedbackQueue
        durable?.supportsPOIFeedback = localState.supportsPOIFeedback
        durable?.supportsPOICustomFeelings = localState.supportsPOICustomFeelings
        stateDisk.invalidate(preserving: durable)
        localState.queued.removeAll()
        localState.poiFeedbackQueue = nil
        pendingPOIFeedbackIDs.removeAll()
        refreshTask?.task.cancel()
        refreshTask = nil
        for download in mediaDownloads.values { download.cancel() }
        mediaDownloads.removeAll()
        refreshGeneration += 1
        localMedia.removeAll()
        localPosters.removeAll()
        uploadedMedia.removeAll()
        pendingInputs.removeAll()
        ownedMemories.removeAll()
        privateOverrides.removeAll()
        deletedMemoryIDs.removeAll()
        pendingMemoryMutations.removeAll()
        knownMemories.removeAll()
        commentThreads.removeAll()
        commentThreadRevisions.removeAll()
        mapExcludedMemoryIDs.removeAll()
        mapCacheRevision += 1
        profileMetadata.removeAll()
        blockedUserIDs.removeAll()
        knownPlaceIDs.removeAll()
        placeAliases.removeAll()
        selectionDirectoryCategories.removeAll()
        user.avatarURL = nil
        users = [user.id: user]
        archive.withSnapshotUpdate {
            archive.replaceServerRecords(pois: [], reels: [])
            archive.replaceServerBubbles(privateBubbles: [], publicBubbles: [])
        }
        replaceOwnPublicProjection(([], []))
        feedPOIs.send([])
        feedReels.send([])
        feedRecords.send([])
        postFeedRecords.send([])
        postFeedReels.send([])
        hasMorePosts = false
        postFeedIssue = nil
        issue = nil
        mediaDisk.invalidate()
    }

    private func requireActive() throws {
        try Task.checkCancellation()
        guard isActive else { throw CancellationError() }
    }

    private func prepareMedia(_ records: [BackendMemory], includeVideos: Bool = true,
                              onMediaProgress: ((Set<UUID>) -> Void)? = nil,
                              onProgress: (() -> Void)? = nil) async throws {
        try requireActive()
        let contentRevision = publicContentRevision
        var mediaByID: [UUID: BackendMedia] = [:]
        var preparedOwned = ownedMemories
        var changedOwned = false
        for var record in records {
            if record.ownerId == user.id, let current = profileMetadata[user.id] { record.owner = current }
            knownMemories[record.id] = record
            if record.ownerId == user.id {
                preparedOwned[record.id] = record
                changedOwned = true
            }
            else { profileMetadata[record.owner.id] = record.owner }
            if let place = record.place {
                knownPlaceIDs.insert(place.id)
                if let sourceID = place.sourceId { placeAliases[sourceID] = place.id }
            }
            // Raw GPS memories are intentionally absent from regular Post and POI
            // projections; their video is fetched only by an authorized road replay.
            for media in record.attachedMedia where record.kind != "road" && localMedia[media.id] == nil {
                guard includeVideos || media.mimeType != "video/mp4" else { continue }
                mediaByID[media.id] = media
            }
            if record.ownerId != user.id, let avatar = record.owner.avatar, localMedia[avatar.id] == nil {
                mediaByID[avatar.id] = avatar
            }
        }
        if changedOwned { ownedMemories = preparedOwned }
        // Passive startup/viewport reads fetch covers, not every historical
        // MP4. Explicit card/profile/history requests may include full videos.
        // A small fixed concurrency limit avoids both serial photo waits and
        // hundreds of simultaneous downloads for a large map viewport.
        // Complete lightweight covers first, instead of an arbitrary dictionary
        // batch mixing one small photo with several full video downloads.
        let images = mediaByID.values.filter { $0.mimeType != "video/mp4" }.sorted { $0.id.uuidString < $1.id.uuidString }
        let videos = mediaByID.values.filter { $0.mimeType == "video/mp4" }.sorted { $0.id.uuidString < $1.id.uuidString }
        var firstDownloadFailure: Error?
        for media in [images, videos] {
            for start in stride(from: 0, to: media.count, by: 4) {
                try requireActive()
                guard contentRevision == publicContentRevision else { throw CancellationError() }
                let batch = media[start..<min(start + 4, media.count)]
                try await withThrowingTaskGroup(of: (any Error)?.self) { group in
                    for item in batch {
                        group.addTask {
                            do {
                                try await self.prepareMedium(item, contentRevision: contentRevision)
                                return nil
                            } catch {
                                try Task.checkCancellation()
                                // Revoked access and cancelled views still stop
                                // immediately. A broken download must not stop
                                // unrelated photos or every later video batch.
                                if Self.mustStopMediaPreparation(after: error) { throw error }
                                return error
                            }
                        }
                    }
                    for try await failure in group {
                        if firstDownloadFailure == nil { firstDownloadFailure = failure }
                    }
                }
                try requireActive()
                guard contentRevision == publicContentRevision else { throw CancellationError() }
                onProgress?()
                onMediaProgress?(Set(batch.compactMap { localMedia[$0.id] == nil ? nil : $0.id }))
            }
        }
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        var updatedOwned = ownedMemories
        var changedOwner = false
        var profiles: [UUID: BackendUser] = [:]
        for var record in records {
            // A map/list read started before a profile PATCH can finish later.
            // Only /me or the confirmed PATCH may change our own identity.
            if record.ownerId == user.id, let current = profileMetadata[user.id] { record.owner = current }
            if record.ownerId == user.id, updatedOwned[record.id] != nil {
                updatedOwned[record.id]?.owner = record.owner
                changedOwner = true
            } else if record.ownerId != user.id { profiles[record.owner.id] = record.owner }
        }
        if changedOwner { ownedMemories = updatedOwned }
        for profile in profiles.values { applyProfile(profile) }
        // Successful assets have already reached the visible projection. Keep
        // the failure recoverable so the next refresh retries only missing media.
        if let firstDownloadFailure { throw firstDownloadFailure }
    }

    private nonisolated static func mustStopMediaPreparation(after error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        switch error {
        case BackendClientError.unauthorized: return true
        case let BackendClientError.http(status, _, _): return [401, 403, 404, 410].contains(status)
        default: return false
        }
    }

    private func prepareMedium(_ media: BackendMedia, contentRevision: Int) async throws {
        try requireActive()
        guard contentRevision == publicContentRevision else { throw CancellationError() }
        let revision = mediaRevision
        guard localMedia[media.id] == nil else { return }
        let task: Task<URL, Error>
        if let existing = mediaDownloads[media.id] { task = existing }
        else {
            let disk = mediaDisk
            let api = api
            task = Task {
                if let cached = try await disk.cachedURL(for: media.id, mimeType: media.mimeType) { return cached }
                let data = try await api.downloadMedia(media)
                try Task.checkCancellation()
                return try await disk.write(data, for: media.id, mimeType: media.mimeType)
            }
            mediaDownloads[media.id] = task
        }
        do {
            let url = try await task.value
            try requireActive()
            guard revision == mediaRevision, contentRevision == publicContentRevision else { throw CancellationError() }
            localMedia[media.id] = url
            if media.mimeType == "video/mp4" {
                let poster = try await mediaDisk.cachedPosterURL(for: media.id)
                try requireActive()
                guard revision == mediaRevision, contentRevision == publicContentRevision else { throw CancellationError() }
                localPosters[media.id] = poster
            }
            mediaDownloads.removeValue(forKey: media.id)
        } catch {
            if revision == mediaRevision { mediaDownloads.removeValue(forKey: media.id) }
            throw error
        }
    }

    static func checkInOwnerOnly(visibility: String, moderation: String?, queuedVisibility: String?) -> Bool? {
        switch moderation == "local_pending" ? queuedVisibility : visibility {
        case "private": true
        case "public", "friends": false
        default: nil
        }
    }

    private func project(_ records: [BackendMemory], applyPendingFeedback: Bool = true) -> (pois: [RatedPOI], reels: [RealPost]) {
        var places: [UUID: RatedPOI] = [:]
        var reels: [RealPost] = []
        // Local previews are all stored as private until upload; that field is
        // not the author's choice. Only consult queued intent for such records.
        lazy var queuedAudience = Dictionary(self.localState.queued.lazy.filter { !$0.cancelled }
            .map { ($0.input.id, $0.input.visibility) }, uniquingKeysWith: { first, _ in first })
        for source in records.sorted(by: { $0.activityDate == $1.activityDate
            ? $0.id.uuidString < $1.id.uuidString : $0.activityDate > $1.activityDate }) {
            let record = applyPendingFeedback ? applyingPendingPOIFeedback(to: source) : source
            let attachments = record.media.compactMap { media -> RealPost.Attachment? in
                guard let url = localMedia[media.id] else { return nil }
                return .init(id: media.id, kind: media.mimeType == "video/mp4"
                    ? .video(url: url, poster: localPosters[media.id]) : .photo(url))
            }
            if record.kind == "reel" {
                reels.append(RealPost(id: record.id, userId: record.ownerId,
                    center: .init(latitude: record.location.latitude, longitude: record.location.longitude),
                    radiusMeters: 220, message: RealPost.readerMessage(title: record.title, body: record.caption),
                    attachments: attachments, capsuleId: validatedCluster(in: record)?.id, likes: [], comments: [],
                    visibility: record.visibility == "public" ? .publicAll : record.visibility == "friends" ? .friendsOnly : .privateOnly,
                    createdAt: record.createdAt, expiresAt: Self.publicExpiry(for: record), publishedAt: record.publishedAt,
                    locationName: record.locationName, locationID: record.locationId, postLike: record.postLike,
                    inlineBubbles: record.inlineBubbles, inlineBubbleBody: record.inlineBubbles?.isEmpty == false ? record.caption : nil,
                    albumTitle: record.title, albumBody: record.caption))
            } else if record.kind == "poi", let place = record.place {
                var rated = places[place.id] ?? RatedPOI(
                    poi: .init(id: place.id, name: place.name,
                        coordinate: .init(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude),
                        category: POICategory(rawValue: place.category) ?? .other,
                        directoryKind: place.directoryKind.flatMap(POIDirectoryKind.init(rawValue:))),
                    highlight: nil, secondary: nil, media: [], checkIns: [], comments: [],
                    endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0), tags: [],
                    isFavoritedByCurrentUser: false, favoritesCount: 0)
                let media = record.media.compactMap { item -> RatedPOI.Media? in
                    guard let url = localMedia[item.id] else { return nil }
                    return .init(id: item.id, kind: item.mimeType == "video/mp4"
                        ? .video(url: url, poster: localPosters[item.id]) : .photo(url))
                }
                rated.checkIns.append(.init(id: record.id, userId: record.ownerId, createdAt: record.createdAt,
                    endorsement: record.feedback?.endorsement.flatMap(RatedPOI.Endorsement.init(rawValue:)),
                    media: media, tag: nil, publishedAt: record.publishedAt,
                    comment: record.feedback?.comment.isEmpty == false ? record.feedback?.comment : nil,
                    visitDay: record.visitDay, customEmoji: record.feedback?.customEmoji,
                    ownerOnly: Self.checkInOwnerOnly(visibility: record.visibility,
                        moderation: record.moderationStatus,
                        queuedVisibility: record.moderationStatus == "local_pending" ? queuedAudience[record.id] : nil)))
                places[place.id] = rated
            }
        }
        let projectedPlaces = places.values.map { place in
            var result = place
            result.refreshEndorsementSummary()
            return result
        }
        return (projectedPlaces.sorted { $0.poi.name < $1.poi.name }, reels)
    }
}

@MainActor
final class BackendPOIRepository: POIRepository, ActivePOIRepository {
    let store: BackendStore
    init(store: BackendStore) { self.store = store }
    func active(in region: MKMapRect?) -> AnyPublisher<[RatedPOI], Never> { store.feedPOIs.eraseToAnyPublisher() }
    func near(_ coordinate: CLLocationCoordinate2D) -> AnyPublisher<[RatedPOI], Never> {
        Deferred { [store] in
            Future { promise in
                Task { @MainActor in
                    do {
                        let region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
                        promise(.success(try await store.loadMap(region, includeVideos: false).pois))
                    } catch { if store.isActive { store.issue = error.localizedDescription }; promise(.success([])) }
                }
            }
        }.eraseToAnyPublisher()
    }
}

@MainActor
final class BackendRealRepository: RealRepository {
    let store: BackendStore
    init(store: BackendStore) { self.store = store }
    func active(in rect: MKMapRect?) -> AnyPublisher<[RealPost], Never> {
        guard let rect else { return store.feedReels.eraseToAnyPublisher() }
        return Deferred { [store] in
            Future { promise in
                Task { @MainActor in
                    do { promise(.success(try await store.loadMap(MKCoordinateRegion(rect), includeVideos: false).reels)) }
                    catch { if store.isActive { store.issue = error.localizedDescription }; promise(.success([])) }
                }
            }
        }.eraseToAnyPublisher()
    }
}
