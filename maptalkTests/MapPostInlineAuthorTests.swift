#if targetEnvironment(simulator)
import CoreLocation
import MapKit
import Foundation
import Testing
@testable import maptalk

@MainActor
struct MapPostInlineAuthorTests {
    @Test func withdrawnOwnerReplayKeepsFrozenAndNewSourceSeparateInExactOrder() {
        let parent = UUID(), kept = UUID(), new = UUID(), missing = UUID(), outsider = UUID()
        let selection = OwnerPostBubbleSelection(parentID: parent, owner: UUID(),
            ids: [new, missing, kept, parent, kept], source: .original(frozenIDs: [kept, missing]))
        #expect(selection.ordered(frozen: [kept: "original", outsider: "not selected"],
            linked: [new: "added", missing: "wrong live source", kept: "changed", parent: "parent"],
            frozenIDs: selection.originalIDs) == ["added", "original"])
        let privateDraft = OwnerPostBubbleSelection(parentID: parent, owner: UUID(),
            ids: [new, kept], source: .linked)
        #expect(privateDraft.ordered(frozen: [kept: "unrelated snapshot"], linked: [new: "my memory"],
                                     frozenIDs: privateDraft.originalIDs) == ["my memory"])
    }

    @Test func anchorsRoundTripThroughAdjacentChipsEmojiAndExplicitEmptyCaption() {
        let a = UUID(), b = UUID()
        let family = "👩🏽‍🚀", text = " " + family + "在海边 "
        let offset = 1 + family.utf16.count
        let groups: [MapPostInlineBubble] = [.init(offset: offset, memberIds: [a]),
                                              .init(offset: offset, memberIds: [b, a])]
        var doc = MapInlineMemoryDocument(caption: text, inlineBubbles: groups)
        #expect(doc.plainCaption == text)
        #expect(doc.inlineBubbles == groups)
        let removed = doc.setGroup([], at: 0)
        #expect(removed)
        #expect(doc.inlineBubbles == [groups[1]])
        let only = MapInlineMemoryDocument(caption: "", inlineBubbles: [.init(offset: 0, memberIds: [a])])
        #expect(only.groups == [[a]])
        #expect(only.plainCaption.isEmpty)
    }

    @Test func invalidAnchorsDoNotBreakSurrogatesOrDiscardProse() {
        let id = UUID()
        let doc = MapInlineMemoryDocument(caption: "📷 ok", inlineBubbles: [
            .init(offset: 1, memberIds: [id]), .init(offset: 2, memberIds: [id]), .init(offset: 99, memberIds: [id])])
        #expect(doc.plainCaption == "📷 ok")
        #expect(doc.inlineBubbles == [.init(offset: 2, memberIds: [id])])
    }

    @Test func replacingProseKeepsTrailingAttachmentsAndMovesUnchangedSuffix() {
        let a = UUID(), b = UUID(), c = UUID(), old = "ABC def"
        let doc = MapInlineMemoryDocument(caption: old, inlineBubbles: [
            .init(offset: 1, memberIds: [a]), .init(offset: 5, memberIds: [b, c]),
            .init(offset: 7, memberIds: [b]), .init(offset: 7, memberIds: [c])])
        let inserted = doc.replacingPlainCaption("ABC longer def")
        #expect(inserted.inlineBubbles.map(\.offset) == [1, 12, 14, 14])
        let appended = inserted.replacingPlainCaption("ABC longer def 🏝️")
        let end = appended.plainCaption.utf16.count
        #expect(appended.inlineBubbles.map(\.offset) == [1, 12, end, end])
        #expect(appended.groups == doc.groups)
        #expect(appended.replacingPlainCaption(appended.plainCaption) == appended)
    }

    @Test func replacingAllWordsOrPastingUnicodeNeverErasesOrCreatesAttachments() {
        let a = UUID(), b = UUID()
        let doc = MapInlineMemoryDocument(caption: "1234", inlineBubbles: [
            .init(offset: 1, memberIds: [a]), .init(offset: 2, memberIds: [b, a]),
            .init(offset: 4, memberIds: [a])])
        let replaced = doc.replacingPlainCaption("x😀" + MapInlineMemoryDocument.token + "y")
        #expect(replaced.plainCaption == "x😀y")
        #expect(replaced.inlineBubbles.map(\.offset) == [1, 3, 4])
        #expect(replaced.groups == doc.groups)
        let empty = replaced.replacingPlainCaption("")
        #expect(empty.inlineBubbles.map(\.offset) == [0, 0, 0])
        #expect(empty.groups == doc.groups)
        let retyped = empty.replacingPlainCaption("👩🏽‍🚀")
        #expect(retyped.inlineBubbles.allSatisfy { $0.offset == retyped.plainCaption.utf16.count })
        #expect(retyped.groups == doc.groups)
    }

    @Test func sharedPlaceOffersOnlyExactConfirmedOwnerVisitsAndNoAggregateMedia() throws {
        let owner = UUID(), stranger = UUID(), first = UUID(), second = UUID(), other = UUID()
        let point = POI(id: UUID(), name: "Coffee", coordinate: .init(latitude: 47, longitude: -122), category: .coffee)
        let foreignPhoto = RatedPOI.Media(kind: .photo(URL(fileURLWithPath: "/not-the-owners/photo.jpg")))
        let place = RatedPOI(poi: point, media: [foreignPhoto], checkIns: [
            .init(id: first, userId: owner, ownerOnly: true), .init(id: second, userId: owner, ownerOnly: false),
            .init(id: other, userId: stranger, media: [foreignPhoto])], comments: [],
            endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0), tags: [],
            isFavoritedByCurrentUser: false, favoritesCount: 0)
        let results = MapPostInlineMember.ownItems(snapshot: .init(pois: [place], reels: [], bubbles: [], folders: []),
            owner: owner, excluding: UUID(), confirmed: [first, other])
        #expect(results.map(\.id) == [first])
        #expect(results.first?.ownerOnly == true)
        guard case .poi(let oneVisit) = try #require(results.first).record.kind else {
            Issue.record("Expected a visit, not a Post"); return
        }
        #expect(oneVisit.checkIns.map(\.id) == [first])
        #expect(oneVisit.media.isEmpty)
        let post = RealPost(id: UUID(), userId: owner, center: point.coordinate, radiusMeters: 500, message: "Same café",
                            attachments: [], likes: [], comments: [], visibility: .publicAll, createdAt: .now, expiresAt: .distantFuture)
        let archive = MapPostInlineMember.ownItems(snapshot: .init(pois: [place], reels: [post], bubbles: [], folders: []),
            owner: owner, excluding: UUID(), confirmed: [first, second, other, post.id])
        #expect(Set(archive.compactMap(\.pickerEntry).compactMap { $0.checkIn?.id }) == [first, second])
        #expect(archive.contains { $0.id == post.id }) // Still readable in an existing Bubble.
    }
}
#endif
