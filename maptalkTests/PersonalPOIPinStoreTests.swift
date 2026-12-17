import CoreLocation
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import maptalk

@MainActor
struct PersonalPOIPinStoreTests {
    private let owner = UUID()
    private let friend = UUID()

    @Test func pinLockRequiresOnlyConfirmedPrivateVisitsAndNoPublicMapActivity() {
        let archive = MyMapArchiveStore(currentUserID: owner, startsEmpty: true)
        var mine = place(visitors: [owner])
        mine.checkIns[0].ownerOnly = true
        var alias = place(visitors: [owner])
        let samePlace: (UUID) -> UUID = { [aliasID = alias.id, id = mine.id] in $0 == aliasID ? id : $0 }
        let others = place(visitors: [friend])
        let saved = place(visitors: [], saved: true)
        archive.replaceServerRecords(pois: [mine, others, saved], reels: [])
        let ids = archive.knownPrivateOnlyPOIIDs(canonicalID: samePlace)
        #expect(ids == [mine.id])
        for activity in [HomePinActivity.history(people: 1), .recent(unseen: true, people: 1)] {
            let publicMap = HomePinProjection(recent: [], historical: [], activity: [mine.id: activity])
            #expect(!publicMap.showsOwnerLock(for: mine.id, privateOnlyPlaces: ids))
        }
        let quietMap = HomePinProjection(recent: [], historical: [], activity: [:])
        #expect(quietMap.showsOwnerLock(for: mine.id, privateOnlyPlaces: ids))
        #expect(!quietMap.showsOwnerLock(for: saved.id, privateOnlyPlaces: ids))
        for visibility in [nil, false, true] as [Bool?] {
            alias.checkIns[0].ownerOnly = visibility
            archive.replaceServerRecords(pois: [mine, alias], reels: [])
            #expect(archive.knownPrivateOnlyPOIIDs(canonicalID: samePlace).contains(mine.id) == (visibility == true))
        }
    }

    @Test func onlyAnActualOwnVisitUnlocksThePin_evenWithoutMediaOrRecentActivity() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root)
        let savedOnly = place(visitors: [], saved: true)
        let others = place(visitors: [friend], saved: true)
        let own = place(visitors: [friend, owner])
        let archive = [savedOnly, others, own]

        for forbidden in [savedOnly.id, others.id, UUID()] {
            #expect(!store.canPin(forbidden, in: archive))
            #expect(throws: PersonalPOIPinStore.PinError.self) {
                try store.setIcon("⭐️", for: forbidden, in: archive)
            }
        }
        #expect(store.canPin(own.id, in: archive))
        try store.setIcon("⭐️", for: own.id, in: archive)
        #expect(store.pins.count == 1)
        let stored = try #require(store.pins[own.id])
        #expect(stored.icon == "⭐️")
        #expect(stored.latitude == own.poi.coordinate.latitude && stored.longitude == own.poi.coordinate.longitude)
        #expect(stored.name == own.poi.name && stored.category == own.poi.category)
    }

    @Test func changeIconAndUnpinAreDurableAndNeverCreateAnotherMarker() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        func open() -> PersonalPOIPinStore { .init(ownerID: owner, isDemo: false, storageRoot: root) }
        let visited = place(visitors: [owner, owner])
        let initial = open()
        try initial.setIcon("⭐️", for: visited.id, in: [visited])
        try initial.setIcon("☕️", for: visited.id, in: [visited])
        let reopened = open()
        #expect(reopened.orderedPins.map(\.id) == [visited.id])
        #expect(reopened.icon(for: visited.id) == "☕️")
        #expect(throws: PersonalPOIPinStore.PinError.self) {
            try reopened.setIcon("unknown", for: visited.id, in: [visited])
        }
        #expect(reopened.icon(for: visited.id) == "☕️")
        try reopened.remove(visited.id)
        try reopened.remove(visited.id)
        #expect(open().orderedPins.isEmpty)
    }

    @Test func everydayPinChoicesPersistAlongsideTheOriginalIcons() throws {
        let original = ["⭐️", "❤️", "☕️", "🍜", "🌊", "🌿", "🏠", "📷"]
        let everyday = ["🏋️", "⛳️", "🏫", "💼", "🛒"]
        let expected = original + everyday
        #expect(Set(expected).isSubset(of: Set(PersonalPOIPinStore.icons)))

        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        func open() -> PersonalPOIPinStore { .init(ownerID: owner, isDemo: false, storageRoot: root) }
        let places = expected.map { _ in place(visitors: [owner]) }
        let store = open()
        for (place, icon) in zip(places, expected) {
            try store.setIcon(icon, for: place.id, in: places)
        }
        let reopened = open()
        #expect(places.compactMap { reopened.icon(for: $0.id) } == expected)
    }

    @Test func clubArtworkIsBundledForDistinctGymAndGolfChoices() throws {
        for (id, label, asset) in [("🏋️", "Gym", "PersonalPinGymClub"), ("⛳️", "Golf", "PersonalPinGolfClub")] {
            let choice = try #require(PersonalPOIPinStore.iconChoices.first { $0.emoji == id })
            #expect(choice.label == label)
            #expect(PersonalPOIPinGlyph.assetName(for: id) == asset)
            #expect(UIImage(named: asset) != nil)
        }
        #expect(PersonalPOIPinGlyph.assetName(for: "⭐️") == nil)
    }

    @Test func localPinsNeverCarryOverToAnotherOwnerOrDemo() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root)
        let visited = place(visitors: [owner])
        try real.setIcon("🌊", for: visited.id, in: [visited])
        let demo = PersonalPOIPinStore(ownerID: owner, isDemo: true, storageRoot: root)
        let other = PersonalPOIPinStore(ownerID: friend, isDemo: false, storageRoot: root)
        #expect(demo.pins.isEmpty && other.pins.isEmpty)
        try demo.setIcon("🌿", for: visited.id, in: [visited])
        try real.removeAll()
        #expect(PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root).pins.isEmpty)
        #expect(PersonalPOIPinStore(ownerID: owner, isDemo: true, storageRoot: root).icon(for: visited.id) == "🌿")
    }

    @Test func offlinePlaceRemapSurvivesRestartAndDoesNotOverwriteCanonicalIcon() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root)
        let provisional = place(visitors: [owner])
        let canonical = place(visitors: [owner])
        try store.setIcon("❤️", for: provisional.id, in: [provisional])
        try store.remap(from: provisional.id, to: canonical.id)
        try store.remap(from: provisional.id, to: canonical.id)
        #expect(store.orderedPins.map(\.id) == [canonical.id])
        #expect(store.icon(for: canonical.id) == "❤️")
        try store.setIcon("🌊", for: canonical.id, in: [canonical])
        try store.setIcon("🏠", for: provisional.id, in: [provisional])
        try store.remap(from: provisional.id, to: canonical.id)
        let reopened = PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root)
        #expect(reopened.orderedPins.map(\.id) == [canonical.id])
        #expect(reopened.icon(for: canonical.id) == "🌊")
    }

    @Test func homeMapReplacesAnExistingMarkerButDoesNotAffectGuestOrOtherPlaces() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root)
        let visited = place(visitors: [owner])
        let oldAlias = UUID()
        let neighbor = place(visitors: [friend])
        let canonical: (UUID) -> UUID = { $0 == oldAlias ? visited.id : $0 }
        try store.setIcon("🌿", for: visited.id, in: [visited])
        let mine = HomeMapPersonalPOILayer(store: store, canonicalID: canonical)
        let recent = [neighbor, visited]
        let footprints = [oldAlias, neighbor.id]
        #expect(mine.pins.map(\.id) == [visited.id])
        #expect(mine.selectedPinID(for: oldAlias) == visited.id)
        #expect(mine.selectedPinID(for: neighbor.id) == nil)
        let projection = mine.project(recent: recent, historical: [], isUnseen: { _ in true })
        #expect(projection.activity[visited.id] == .recent(unseen: true, people: 1))
        #expect(projection.recent.map(\.id) == [neighbor.id])
        #expect(mine.unpinned(footprints, id: \.self) == [neighbor.id])
        let guest = HomeMapPersonalPOILayer(store: nil, canonicalID: canonical)
        #expect(guest.pins.isEmpty)
        let guestProjection = guest.project(recent: recent, historical: [], isUnseen: { _ in true })
        #expect(guestProjection.recent == recent && guestProjection.activity.isEmpty)
        #expect(guest.unpinned(footprints, id: \.self) == footprints)
    }

    @Test func pinnedPlaceUsesExistingActivityAndOnlyCountsDistinctVisiblePeople() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersonalPOIPinStore(ownerID: owner, isDemo: false, storageRoot: root)
        let here = place(visitors: [owner, owner])
        let alias = place(visitors: [friend, friend])
        let other = place(visitors: [friend])
        try store.setIcon("⭐️", for: here.id, in: [here])
        let layer = HomeMapPersonalPOILayer(store: store, canonicalID: { $0 == alias.id ? here.id : $0 })
        let past = MapTalkFriendFootprint(id: "old", ratedPOI: alias, friendIDs: [friend, friend])
        let same = MapTalkFriendFootprint(id: "same", ratedPOI: here, friendIDs: [owner, friend])
        let elsewhere = MapTalkFriendFootprint(id: "other", ratedPOI: other, friendIDs: [friend])
        let visible = [past, same, elsewhere]
        let unread = layer.project(recent: [here, alias], historical: visible, isUnseen: { $0.id == alias.id })
        #expect(unread.activity(for: here.id) == .recent(unseen: true, people: 2))
        #expect(unread.recent.isEmpty && unread.historical.map(\.id) == ["other"])
        let read = layer.project(recent: [here], historical: visible, isUnseen: { _ in false })
        #expect(read.activity(for: here.id) == .recent(unseen: false, people: 1))
        let history = layer.project(recent: [], historical: visible, isUnseen: { _ in true })
        #expect(history.activity(for: here.id) == .history(people: 2))
        let privateOnly = layer.project(recent: [], historical: [], isUnseen: { _ in true })
        #expect(privateOnly.activity(for: here.id) == .quiet)
        #expect(layer.pins.map(\.id) == [here.id])
    }

    @Test func visitorBadgeMatchesTheOriginalRecentAndHistoricalMarkers() {
        #expect(HomePinActivity.recent(unseen: true, people: 12).badgeText == "12")
        #expect(HomePinActivity.history(people: 12).badgeText == "9+")
        #expect(HomePinActivity.history(people: 1).badgeText == nil)
        #expect(HomePinActivity.quiet.badgeText == nil)
    }

    @Test func allPersonalPinsStayLargeAndGrowOnlyOnSelection() {
        let states: [HomePinActivity] = [.quiet, .history(people: 1), .recent(unseen: false, people: 1),
                                         .recent(unseen: true, people: 1)]
        for selected in [false, true] {
            let ordinary = HomePOIMarkerMetrics.recent(isSelected: selected)
            #expect(ordinary.bodySize == (selected ? 48 : 44))
            #expect(ordinary.ringSize == (selected ? 60 : 56))
            for state in states {
                #expect(state.glyphSize(isSelected: selected) == (selected ? 39 : 36))
                let pin = state.metrics(isSelected: selected)
                #expect(pin.bodySize == ordinary.bodySize)
                #expect(pin.ringSize == ordinary.ringSize)
            }
        }
    }

    @Test func recentPinsGlowEvenAfterReadingWithoutASeparateRingOrBacking() throws {
        func raster<V: View>(_ view: V) throws -> (width: Int, alpha: [UInt8]) {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            let image = try #require(renderer.cgImage)
            var rgba = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
            }
            return (image.width, stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] })
        }
        func pin(_ state: HomePinActivity, selected: Bool = false, glyph: String = "☕️") throws -> (width: Int, alpha: [UInt8]) {
            try raster(PersonalPOIPinMarker(icon: glyph, isSelected: selected, activity: state))
        }

        // Keep the real Text view and frames but remove its ink: any remaining
        // pixels are marker chrome, independent of the OS's emoji artwork.
        let blank = "\u{200B}"
        let read = HomePinActivity.recent(unseen: false, people: 1)
        let unread = HomePinActivity.recent(unseen: true, people: 1)
        for state in [HomePinActivity.quiet, .history(people: 1), read, unread] {
            for selected in [false, true] {
                let empty = try pin(state, selected: selected, glyph: blank)
                #expect(empty.alpha.allSatisfy { $0 == 0 }, "No ink means no glow, backing, ring or selection outline")
            }
        }
        // Compare the painted glyph, not the hit target, to iOS's own emoji at each size.
        for (state, selected, size) in [(HomePinActivity.quiet, false, CGFloat(36)), (.history(people: 1), true, 39)] {
            let art = try pin(state, selected: selected)
            let side = CGFloat(art.width) / 3
            let reference = try raster(Text(verbatim: "☕️").font(.system(size: size)).frame(width: side, height: side))
            let expectedInk = reference.alpha.filter { $0 > 100 }.count
            let actualInk = art.alpha.filter { $0 > 100 }.count
            #expect(expectedInk > 0 && abs(actualInk - expectedInk) <= max(2, expectedInk / 30))
        }
        #expect(!HomePinActivity.quiet.showsActivityGlow && !HomePinActivity.history(people: 1).showsActivityGlow)
        #expect(read.showsActivityGlow && unread.showsActivityGlow)
        for selected in [false, true] {
            let lit = try pin(unread, selected: selected), seen = try pin(read, selected: selected)
            let plain = try pin(.quiet, selected: selected)
            #expect(lit.width == plain.width && lit.alpha == seen.alpha)
            #expect(zip(lit.alpha, plain.alpha).contains { $0.0 > 20 && $0.1 < 5 },
                    "Recent light reaches beyond the emoji ink at the same size, even after reading")
        }
        let visitors = try pin(.history(people: 2), glyph: blank)
        #expect(visitors.alpha.contains { $0 > 100 }, "Two visitors still have a badge")
    }

    @Test func aPinnedHistoryStaysLargeAmongNeighborsAndLightsUpWithANewCheckIn() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PersonalPOIPinStore(ownerID: owner, isDemo: true, storageRoot: root)
        let here = place(visitors: [owner])
        try store.setIcon("☕️", for: here.id, in: [here])
        let layer = HomeMapPersonalPOILayer(store: store, canonicalID: { $0 })
        let old = MapTalkFriendFootprint(id: "past", ratedPOI: here, friendIDs: [owner])
        let neighbors = (0..<15).map { index in
            MapTalkFriendFootprint(id: "neighbor-\(index)", ratedPOI: place(visitors: [friend]), friendIDs: [friend])
        }
        for surroundings in [[], neighbors] {
            let historical = layer.project(recent: [], historical: [old] + surroundings, isUnseen: { _ in false })
            #expect(historical.historical.map(\.id) == surroundings.map(\.id))
            #expect(historical.activity(for: here.id).metrics(isSelected: false).bodySize == 44)
            #expect(historical.activity(for: here.id).metrics(isSelected: true).bodySize == 48)
            #expect(!historical.activity(for: here.id).showsActivityGlow)
        }
        let promoted = layer.project(recent: [here], historical: [old], isUnseen: { _ in true })
        let size = promoted.activity(for: here.id).metrics(isSelected: false).bodySize
        #expect(size == 44)
        #expect(promoted.activity(for: here.id).showsActivityGlow)
        #expect(promoted.recent.isEmpty && promoted.historical.isEmpty)
        #expect(layer.pins.map(\.icon) == ["☕️"])
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func place(visitors: [UUID], saved: Bool = false) -> RatedPOI {
        .init(poi: .init(id: UUID(), name: "Seaside", coordinate: .init(latitude: 20.8, longitude: -156.3),
                         category: .viewpoint),
              highlight: nil, secondary: nil, media: [],
              checkIns: visitors.map { .init(userId: $0, createdAt: .distantPast) }, comments: [],
              endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
              tags: [], isFavoritedByCurrentUser: saved, favoritesCount: saved ? 1 : 0)
    }
}
