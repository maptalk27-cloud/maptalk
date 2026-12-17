import CoreLocation
import Foundation
import SwiftUI
import Testing
@testable import maptalk

@MainActor
struct HomePinHistoryTests {
    @Test func pinRequestsTheCanonicalHistoryEvenWithoutAPublicPreview() {
        let id = UUID()
        let other = stub(UUID())
        for preview in [nil, other] as [RatedPOI?] {
            let host = PublicPOIPlaceHistoryHost(placeID: id, preview: preview, isExpanded: false,
                localPinFallback: { AnyView(EmptyView()) }) { _ in EmptyView() }
            #expect(host.placeID == id)
            #expect(host.preview == nil)
            #expect(host.localPinFallback != nil)
        }
    }

    @Test func offlineFallbackOnlyUsesThisOwnersVisitsAndDeduplicatesRenamedPlaceIDs() throws {
        let owner = UUID(), otherOwner = UUID(), canonical = UUID(), alias = UUID()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pins = PersonalPOIPinStore(ownerID: owner, isDemo: true, storageRoot: root)
        let original = RatedPOI.CheckIn(userId: owner, comment: "original")
        var updated = original
        updated.comment = "new caption"
        let additional = RatedPOI.CheckIn(userId: owner)
        let old = stub(alias, [original, additional])
        try pins.setIcon("⭐️", for: alias, in: [old])
        let pin = try #require(pins.pins[alias])
        let archive = [old, stub(canonical, [updated, .init(userId: otherOwner)]), stub(UUID(), [.init(userId: owner)])]
        let resolve: (UUID) -> UUID = { $0 == alias ? canonical : $0 }

        let local = try #require(pin.ownerHistory(ownerID: owner, archiveOwnerID: owner, places: archive, canonicalID: resolve))
        #expect(local.id == canonical)
        #expect(local.checkIns.map(\.id) == [original.id, additional.id])
        #expect(local.checkIns.first?.comment == updated.comment)
        #expect(pin.ownerHistory(ownerID: owner, archiveOwnerID: otherOwner, places: archive, canonicalID: resolve) == nil)
        // A pinned place with its last visit deleted still opens an empty owner card (so it can be unpinned).
        let empty = try #require(pin.ownerHistory(ownerID: owner, archiveOwnerID: owner, places: [], canonicalID: resolve))
        #expect(empty.id == canonical && empty.checkIns.isEmpty)
    }

    private func stub(_ id: UUID, _ visits: [RatedPOI.CheckIn] = []) -> RatedPOI {
        .init(poi: .init(id: id, name: "Test place", coordinate: .init(latitude: 47, longitude: -122), category: .viewpoint),
              highlight: nil, secondary: nil, media: [], checkIns: visits, comments: [],
              endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
              tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
    }
}
