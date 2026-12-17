import Combine
import Foundation
import Testing
@testable import maptalk

@MainActor
@Suite(.serialized)
struct BackendPOISocialTests {
    @Test(.timeLimit(.minutes(1)))
    func aPostLikeTargetsOnlyThatPostAndCoalescesTwoRapidTaps() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let id = UUID(), me = fixture.ownerID
        let row = fixture.store.postReactions.row(id: id, seed: .init(liked: false, count: 3), demoIDs: [], me: me)
        #expect(row === fixture.store.postReactions.row(id: id, seed: nil, demoIDs: [], me: me))
        var requests = fixture.requests.makeAsyncIterator()
        let first = Task { try await row.toggle(backend: fixture.store) }
        let up = try #require(await requests.next())
        #expect(up.request.url?.path == "/v1/memories/\(id.uuidString)/like")
        #expect(up.request.httpMethod == "PUT")
        #expect(row.visible == PostLikeSummary(liked: true, count: 4))
        try await row.toggle(backend: fixture.store)
        #expect(row.visible == PostLikeSummary(liked: false, count: 3))
        up.respond(#"{"liked":true,"count":4}"#)
        let down = try #require(await requests.next())
        #expect(down.request.url?.path == up.request.url?.path)
        down.respond(#"{"liked":false,"count":3}"#)
        try await first.value
        #expect(row.visible == PostLikeSummary(liked: false, count: 3))
    }

    @Test(.timeLimit(.minutes(1)))
    func unansweredPostLikeRollsBackAndChecksServerBeforeNextTap() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let id = UUID()
        let row = fixture.store.postReactions.row(id: id, seed: .init(liked: false, count: 0), demoIDs: [], me: fixture.ownerID)
        var requests = fixture.requests.makeAsyncIterator()
        let write = Task { try await row.toggle(backend: fixture.store) }
        (try #require(await requests.next())).respond(#"{"error":{"message":"offline"}}"#, status:503)
        await #expect(throws: BackendClientError.self) { try await write.value }
        #expect(row.visible == PostLikeSummary(liked: false, count: 0))
        let retry = Task { try await row.toggle(backend: fixture.store) }
        let read = try #require(await requests.next())
        #expect(read.request.httpMethod == "GET")
        read.respond(#"{"liked":false,"count":1}"#)
        let ack = try #require(await requests.next())
        #expect(ack.request.httpMethod == "PUT")
        ack.respond(#"{"liked":true,"count":2}"#)
        try await retry.value
        #expect(row.visible == PostLikeSummary(liked: true, count: 2))
    }

    @Test(.timeLimit(.minutes(1)))
    func withdrawnPostDiscardsInFlightLikeWithoutAffectingTheNextPost() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let id = UUID()
        let row = fixture.store.postReactions.row(id: id, seed: .init(liked: false, count: 1), demoIDs: [], me: fixture.ownerID)
        let other = fixture.store.postReactions.row(id: UUID(), seed: .init(liked: true, count: 8), demoIDs: [], me: fixture.ownerID)
        var requests = fixture.requests.makeAsyncIterator()
        let pending = Task { try await row.toggle(backend: fixture.store) }
        let ack = try #require(await requests.next())
        fixture.store.publicContentChanges.send([id])
        ack.respond(#"{"liked":true,"count":2}"#)
        await #expect(throws: CancellationError.self) { try await pending.value }
        #expect(row.invalidated && row.visible == nil)
        #expect(other.visible == PostLikeSummary(liked: true, count: 8))
    }

    @Test(.timeLimit(.minutes(1)))
    func cachedAuthorsAndBlindInvitationsDoNotProduceContacts() async throws {
        let fixture = SocialTestContext(controlProfileLookup: true)
        defer { fixture.finish() }
        var requests = fixture.requests.makeAsyncIterator()
        let fetch = Task { try await fixture.store.resolveChatContact(fixture.peerID) }
        (try #require(await requests.next())).respond("""
        {"user":{"id":"\(fixture.peerID)","handle":"public_author"}}
        """)
        _ = try await fetch.value
        let inbox = FriendsViewModel(environment: .connected(to: fixture.store))
        inbox.searchText = "public"
        #expect(inbox.filteredConversations.isEmpty && inbox.conversations.isEmpty)
        let lookup = Task { try await fixture.store.friends() }
        let onlyContacts = try #require(await requests.next())
        #expect(onlyContacts.request.url?.path == "/v1/friends")
        onlyContacts.respond(#"{"items":[]}"#)
        #expect(try await lookup.value.isEmpty)
        await #expect(throws: BackendClientError.self) { try await fixture.store.requestFriend(handle: "@a*") }
        let request = Task { try await fixture.store.requestFriend(handle: " @a_user ") }
        let invite = try #require(await requests.next())
        #expect(invite.request.url?.path == "/v1/friend-requests" && invite.request.httpMethod == "POST")
        invite.respond("{}", status: 202)
        try await request.value
        #expect(inbox.conversations.isEmpty && inbox.filteredConversations.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func oldServerNeverClaimsFriendsSupportOrDisclosesCachedPeople() async throws {
        let fixture = SocialTestContext(controlHealth: true)
        defer { fixture.finish() }
        var requests = fixture.requests.makeAsyncIterator()
        let read = Task { try await fixture.store.mutualFriendsAvailable() }
        let health = try #require(await requests.next())
        #expect(health.request.url?.path == "/health")
        health.respond(#"{"features":{"directMessages":true}}"#)
        #expect(try await read.value == false)
        #expect(try await fixture.store.mutualFriendsAvailable() == false)
        // Legacy servers have neither Post reactions nor viewer-specific
        // summaries. Mock fixture IDs must never appear as live reactions.
        let discover = Task { try await fixture.store.preparePrivateMapEditor() }
        let capability = try #require(await requests.next())
        #expect(capability.request.url?.path == "/health")
        capability.respond(#"{"features":{"directMessages":true}}"#)
        #expect(try await discover.value == false)
        let row = fixture.store.postReactions.row(id: UUID(), seed: nil,
            demoIDs: [fixture.ownerID], me: fixture.ownerID)
        #expect(fixture.store.supportsPostLikes == false)
        #expect(row.visible == nil)
        await #expect(throws: BackendClientError.self) { try await row.toggle(backend: fixture.store) }
        #expect(row.visible == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func sharedContactVerifiesExactPeerWithoutCreatingAMessageOrRelyingOnCache() async throws {
        let fixture = SocialTestContext(controlProfileLookup: true)
        defer { fixture.finish() }
        var requests = fixture.requests.makeAsyncIterator()
        await #expect(throws: BackendClientError.self) { try await fixture.store.resolveChatContact(fixture.ownerID) }
        let open = Task { try await fixture.store.resolveChatContact(fixture.peerID) }
        let lookup = try #require(await requests.next())
        #expect(lookup.request.httpMethod == "GET")
        #expect(lookup.request.url?.lastPathComponent.lowercased() == fixture.peerID.uuidString.lowercased())
        lookup.respond("""
        {"user":{"id":"\(fixture.peerID)","handle":"new_member"}}
        """)
        #expect(try await open.value.id == fixture.peerID)
        #expect(fixture.store.conversations.isEmpty, "Opening a contact must not start a conversation until the first send.")
        let retry = Task { try await fixture.store.resolveChatContact(fixture.peerID) }
        let second = try #require(await requests.next())
        second.respond(#"{"error":{"message":"Not found"}}"#, status:404)
        await #expect(throws: BackendClientError.self) { try await retry.value }
        let wrong = Task { try await fixture.store.resolveChatContact(fixture.peerID) }
        (try #require(await requests.next())).respond("""
        {"user":{"id":"\(UUID())","handle":"different_account"}}
        """)
        await #expect(throws: BackendClientError.self) { try await wrong.value }
    }

    @Test(.timeLimit(.minutes(1)))
    func inboxShowsConfirmedSendAndIgnoresARefreshThatStartedBeforeTheSend() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let me = fixture.ownerID, other = fixture.peerID
        let first = UUID(), sent = UUID()
        var requests = fixture.requests.makeAsyncIterator()
        let open = Task { try await fixture.store.loadConversations() }
        let firstPage = try #require(await requests.next())
        firstPage.respond("""
        {"items":[{"peer":{"id":"\(other)","handle":"sam"},
         "lastMessage":{"id":"\(first)","senderId":"\(other)","recipientId":"\(me)","text":"Hello","createdAt":"2026-12-05T01:00:00Z"},
         "updatedAt":"2026-12-05T01:00:00Z"}],"nextCursor":null}
        """)
        try await open.value
        #expect(fixture.store.messageRecipient(for: other)?.handle == "sam")
        let staleRefresh = Task { try await fixture.store.loadConversations() }
        let latePage = try #require(await requests.next())
        let reply = Task { try await fixture.store.sendDirectMessage(to: other, id: sent, text:"Hi!", context:nil) }
        let ack = try #require(await requests.next())
        #expect(ack.request.httpMethod == "POST")
        #expect(fixture.store.conversations.first?.lastMessage.id == first, "Don't invent delivery before the server confirms.")
        ack.respond("""
        {"id":"\(sent)","senderId":"\(me)","recipientId":"\(other)","text":"Hi!","createdAt":"2026-12-05T01:01:00Z"}
        """, status: 201)
        _ = try await reply.value
        latePage.respond(#"{"items":[],"nextCursor":null}"#)
        try await staleRefresh.value
        #expect(fixture.store.conversations.map(\.lastMessage.id) == [sent])
        let revoked = Task { try await fixture.store.loadConversations() }
        (try #require(await requests.next())).respond(#"{"error":{"message":"Access revoked"}}"#, status:403)
        await #expect(throws: BackendClientError.self) { try await revoked.value }
        #expect(fixture.store.conversations.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func inboxRejectsAnEntryFromADifferentConversation() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        var requests = fixture.requests.makeAsyncIterator()
        let read = Task { try await fixture.store.loadConversations() }
        (try #require(await requests.next())).respond("""
        {"items":[{"peer":{"id":"\(fixture.peerID)","handle":"sam"},"lastMessage":{
         "id":"\(UUID())","senderId":"\(UUID())","recipientId":"\(fixture.peerID)","text":"Wrong pair","createdAt":"2026-12-05T01:00:00Z"},
         "updatedAt":"2026-12-05T01:00:00Z"}],"nextCursor":null}
        """)
        await #expect(throws: BackendClientError.self) { try await read.value }
        #expect(fixture.store.conversations.isEmpty)
        #expect(fixture.store.messageRecipient(for: fixture.peerID) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func visitCountRerequestWinsAfterInvalidationEvenWhenOldResponseArrivesLast() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let placeID = UUID()
        let ownerID = fixture.ownerID
        var requests = fixture.requests.makeAsyncIterator()
        #expect(fixture.store.visiblePOIVisitDayCount(placeID: placeID, authorID: ownerID) == nil)
        let earlier = Task {
            await fixture.store.ensurePOIVisitDayCounts(placeID: placeID, ownerIDs: [ownerID])
        }
        defer { earlier.cancel() }
        let oldRequest = try #require(await requests.next())
        let revision = fixture.store.poiVisitCountRevision
        // Blocking a different person invalidates the read generation, while
        // this still-allowed owner/place key must be free to request again.
        try await fixture.store.blockUser(id: fixture.peerID)
        #expect(fixture.store.poiVisitCountRevision > revision)
        #expect(fixture.store.visiblePOIVisitDayCount(placeID: placeID, authorID: ownerID) == nil)
        let latest = Task {
            await fixture.store.ensurePOIVisitDayCounts(placeID: placeID, ownerIDs: [ownerID])
        }
        defer { latest.cancel() }
        let newRequest = try #require(await requests.next())
        newRequest.respond("""
        {"items":[{"placeId":"\(placeID)","ownerId":"\(ownerID)","count":7}],"dayPolicy":"place-iana-v1"}
        """)
        await latest.value
        #expect(fixture.store.visiblePOIVisitDayCount(placeID: placeID, authorID: ownerID) == 7)
        oldRequest.respond("""
        {"items":[{"placeId":"\(placeID)","ownerId":"\(ownerID)","count":99}],"dayPolicy":"place-iana-v1"}
        """)
        await earlier.value
        #expect(fixture.store.visiblePOIVisitDayCount(placeID: placeID, authorID: ownerID) == 7)
    }

    @Test(.timeLimit(.minutes(1)))
    func blockedScopeDoesNotAcceptAnEarlierLikeAcknowledgement() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let key = BackendMediaLikeKey(memoryID: UUID(), mediaID: UUID())
        var requests = fixture.requests.makeAsyncIterator()
        let write = Task { try await fixture.store.setMediaLiked(key, liked: true) }
        defer { write.cancel() }
        let pending = try #require(await requests.next())
        try await fixture.store.blockUser(id: fixture.peerID)
        pending.respond(#"{"liked":true,"count":1}"#)
        _ = try? await write.value
        #expect(fixture.store.mediaLikes[key] == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func blockedRecipientDoesNotReceiveALateSendAcknowledgementInTheUI() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let messageID = UUID()
        var requests = fixture.requests.makeAsyncIterator()
        let send = Task {
            try await fixture.store.sendDirectMessage(to: fixture.peerID, id: messageID,
                text: "Hello", context: nil)
        }
        defer { send.cancel() }
        let pending = try #require(await requests.next())
        try await fixture.store.blockUser(id: fixture.peerID)
        pending.respond("""
        {"id":"\(messageID)","senderId":"\(fixture.ownerID)","recipientId":"\(fixture.peerID)",
         "text":"Hello","createdAt":"2026-11-24T12:00:00Z","context":null}
        """)
        do {
            _ = try await send.value
            Issue.record("A pre-block send acknowledgement must not be returned to append to the open thread")
        } catch is CancellationError { }
        catch let error as BackendClientError {
            #expect(error.localizedDescription.contains("available"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func lateSavedListCannotUndoANewerConfirmedUnsave() async throws {
        let fixture = SocialTestContext()
        defer { fixture.finish() }
        let placeID = UUID()
        var requests = fixture.requests.makeAsyncIterator()
        let listing = Task { try await fixture.store.loadSavedPlaces() }
        defer { listing.cancel() }
        let listRequest = try #require(await requests.next())
        let removing = Task { try await fixture.store.setPlaceSaved(placeID, saved: false) }
        defer { removing.cancel() }
        let removeRequest = try #require(await requests.next())
        removeRequest.respond(#"{"saved":false}"#)
        try await removing.value
        listRequest.respond("""
        {"items":[{"place":{"id":"\(placeID)","sourceId":null,"name":"Old saved place",
        "category":"viewpoint","coordinate":{"latitude":47.6,"longitude":-122.3}},
        "savedAt":"2026-11-24T12:00:00Z"}],"nextCursor":null}
        """)
        try await listing.value
        #expect(fixture.store.savedPlaceStates[placeID] == false)
        #expect(!fixture.store.savedPlaces.contains { $0.id == placeID })
    }
}

@MainActor
private struct SocialTestContext {
    let ownerID = UUID()
    let peerID = UUID()
    let store: BackendStore
    let requests: AsyncStream<SocialTestProtocol>
    private let continuation: AsyncStream<SocialTestProtocol>.Continuation
    private let session: URLSession
    private let directory: URL

    init(controlProfileLookup: Bool = false, controlHealth: Bool = false) {
        let (requests, continuation) = AsyncStream<SocialTestProtocol>.makeStream()
        self.requests = requests
        self.continuation = continuation
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("poi-social-\(UUID())")
        SocialTestProtocol.install { request in
            let path = request.request.url?.path ?? ""
            if path == "/v1/blocks" {
                request.respond("{}")
            } else if path.hasPrefix("/v1/messages") || (controlProfileLookup && path.hasPrefix("/v1/users/"))
                        || path == "/v1/friends" || path == "/v1/friend-requests" || (controlHealth && path == "/health")
                        || path.hasSuffix("/like")
                        || path.hasSuffix("/saved") || path == "/v1/me/saved-places"
                        || path == "/v1/places/visit-counts" {
                continuation.yield(request)
            } else {
                // A block's best-effort map refresh is unrelated to these
                // controlled social responses and must never use the network.
                request.respond(#"{"error":{"message":"Fixture has no map data"}}"#, status: 503)
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SocialTestProtocol.self]
        session = URLSession(configuration: configuration)
        let api = BackendAPI(baseURL: URL(string: "http://127.0.0.1:8787")!, session: session)
        api.token = "isolated-social-fixture"
        store = BackendStore(user: .init(id: ownerID, handle: "social_test", avatarURL: nil),
            api: api, storageDirectory: directory, automaticallySync: false, observesConnectivity: false)
    }

    func finish() {
        store.clearLocalMedia()
        session.invalidateAndCancel()
        continuation.finish()
        SocialTestProtocol.install(nil)
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class SocialTestProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (SocialTestProtocol) -> Void)?
    static func install(_ value: (@Sendable (SocialTestProtocol) -> Void)?) { lock.withLock { handler = value } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.handler }?(self) }
    override func stopLoading() { }
    func respond(_ json: String, status: Int = 200) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                            headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
