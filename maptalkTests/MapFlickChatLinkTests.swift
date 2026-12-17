import Foundation
import Testing
@testable import maptalk

struct MapFlickChatLinkTests {
    private let peer = UUID(uuidString: "409F1631-5AA9-40D6-B494-20ACAC12E57C")!

    @Test func sharedLinkOnlyContainsItsIntendedRecipient() {
        let link = MapFlickChatLink.url(for: peer)
        #expect(link.absoluteString == "mapflick://chat/409f1631-5aa9-40d6-b494-20acac12e57c")
        #expect(MapFlickChatLink.peerID(from: link) == peer)
        let upperCase = URL(string: "MAPFLICK://CHAT/" + peer.uuidString)!
        #expect(MapFlickChatLink.peerID(from: upperCase) == peer)
    }

    @Test func rejectsExtraInstructionsAndAlternateURLShapes() throws {
        let id = peer.uuidString.lowercased()
        let root = "mapflick://chat/"
        for raw in [
            root, root + id + "/", root + id + "?text=send", root + id + "?", root + id + "#",
            root + id + "#message", root + id + "/another", root + "/" + id,
            root + "%34" + id.dropFirst(), root + id + "%2Fother", root + "../chat/" + id,
            "mapflick://attacker@chat/" + id, "mapflick://chat:443/" + id,
            "mapflick://chat.example.org/" + id, "https://chat/" + id, "sampleoauth://chat/" + id,
            root + String(id.dropLast()), root + id.replacingOccurrences(of: "-", with: "")
        ] {
            let url = try #require(URL(string: raw))
            #expect(MapFlickChatLink.peerID(from: url) == nil, "Unexpected chat action from \(raw)")
        }
        let relative = try #require(URL(string: id, relativeTo: URL(string: root)))
        #expect(MapFlickChatLink.peerID(from: relative) == nil)
    }

    @Test func friendCardsAndMessagesAreDistinctAndCarryNoImplicitAction() throws {
        let friend = MapFlickFriendLink.url(for: peer)
        #expect(friend.absoluteString == "mapflick://friend/409f1631-5aa9-40d6-b494-20acac12e57c")
        #expect(MapFlickFriendLink.peerID(from: friend) == peer)
        #expect(MapFlickChatLink.peerID(from: friend) == nil)
        let request = try #require(MapFlickChatLink.request(from: friend))
        #expect(request.destination == .friendCard && request.peerID == peer)
        let chat = MapFlickChatLink.url(for: peer)
        #expect(MapFlickFriendLink.peerID(from: chat) == nil)
        #expect(MapFlickChatLink.request(from: chat)?.destination == .chat)
        #expect(MapFlickChatLink.request(from: friend)?.id != request.id)
        for suffix in ["?accept=1", "?request=1", "#accept", "/friends", "/"] {
            let invalid = try #require(URL(string: friend.absoluteString + suffix))
            #expect(MapFlickChatLink.request(from: invalid) == nil)
        }
        for raw in ["mapflick://friend", "mapflick://friend/sam", "mapflick://user@friend/\(peer)",
                    "mapflick://friend:443/\(peer)", "mapflick://friends/\(peer)"] {
            let invalid = try #require(URL(string: raw))
            #expect(MapFlickChatLink.request(from: invalid) == nil)
        }
    }
}
