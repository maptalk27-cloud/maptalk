import CoreLocation
import Foundation
import MapKit
import Testing
@testable import maptalk

@MainActor
struct HomeMapPlaceEntryTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var alice: UUID { uuid(1) }
    private var bob: UUID { uuid(2) }

    @Test
    func homePinRouteDoesNotDependOnAgePeopleOrMedia() {
        let examples = [
            place(500, visits: []),
            place(500, visits: [visit(101, author: alice, ago: 10, media: [])]),
            place(500, visits: [visit(101, author: alice, ago: StoryReadKeys.freshWindow + 100, media: [701])]),
            place(500, visits: [
                visit(101, author: alice, ago: 10, media: [701]),
                visit(102, author: bob, ago: 20, media: []),
                visit(103, author: uuid(3), ago: 30, media: [703]),
                visit(104, author: uuid(4), ago: StoryReadKeys.freshWindow + 100, media: [704])
            ])
        ]
        for example in examples {
            #expect(MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: false, isInsideBubble: false))
            let history = POIPlaceHistoryPresentation.contributors(for: example, userProvider: user)
            #expect(Set(history.map(\.userId)) == Set(example.checkIns.map(\.userId)))
            #expect(history.flatMap(\.items).count == example.checkIns.reduce(0) { $0 + max(1, $1.media.count) })
        }
    }

    @Test
    func personalMapsAndBubbleMembersKeepTheirExistingEntry() {
        #expect(!MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: true, isInsideBubble: false))
        #expect(!MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: false, isInsideBubble: true))
        #expect(!MapTalkMapPOIEntry.opensPlaceHistory(isUserScope: true, isInsideBubble: true))
    }

    @Test
    func historyAndPersonFlowKeepIndependentOrderAndMembership() throws {
        let old = visit(100, author: alice, ago: StoryReadKeys.freshWindow + 100, media: [700])
        let first = visit(101, author: alice, ago: 30, media: [701, 702])
        let middle = visit(102, author: alice, ago: 20, media: [703])
        let latest = visit(103, author: alice, ago: 10, media: [709, 704])
        let firstPlace = place(500, visits: [old, first, latest])
        let source = groups([firstPlace, place(501, visits: [middle])])
        let originalPages = source.flatMap(\.pages).map(\.id)
        let history = POIPlaceHistoryPresentation.contributors(for: firstPlace, userProvider: user)
        #expect(history.first?.items.map(\.id) == [uuid(709), uuid(704), uuid(701), uuid(702), uuid(700)])

        let navigation = FriendStoryNavigation()
        navigation.begin(groups: source, authorID: alice, viewedKeys: [], origin: origin)
        let session = try #require(navigation.session)
        #expect(session.currentGroup?.pages.map(\.memoryID)
            == [first.id, first.id, middle.id, latest.id, latest.id])
        #expect(session.currentGroup?.moments.map(\.placeID) == [uuid(500), uuid(501), uuid(500)])
        #expect(source.flatMap(\.pages).map(\.id) == originalPages)
        #expect(firstPlace.checkIns.map(\.id) == [old.id, first.id, latest.id])
    }

    @Test
    func sameDayContinuousMediaShareChromeWithoutReorderingABAOrJoiningDays() throws {
        let source = groups([
            place(500, visits: [visit(101, author: alice, ago: 50, media: [701, 702], day: "2026-09-21"),
                visit(102, author: alice, ago: 40, media: [703], day: "2026-09-21"),
                visit(104, author: alice, ago: 20, media: [705], day: "2026-09-21"),
                visit(105, author: alice, ago: 10, media: [706], day: "2026-09-22")]),
            place(501, visits: [visit(103, author: alice, ago: 30, media: [704], day: "2026-09-21")])
        ])
        let group = try #require(source.first)
        #expect(group.pages.map(\.memoryID) == [uuid(101), uuid(101), uuid(102), uuid(103), uuid(104), uuid(105)])
        #expect(group.moments.map(\.pageRange.count) == [3, 1, 1, 1])
        #expect(group.moments.map(\.placeID) == [uuid(500), uuid(501), uuid(500), uuid(500)])
        let chrome = group.pages.map { page -> FriendStoryPOIChromePage in
            guard case let .poi(place, _, _) = page.content else { preconditionFailure() }
            return .init(id: page.id, place: place, authorID: page.authorID, visitDayKey: page.poiVisitDayKey)
        }
        #expect(FriendStoryPOIChromeRun(pages: chrome, selectedID: chrome[0].id)?.pageIDs == Array(chrome.prefix(3)).map(\.id))
        #expect(FriendStoryPOIChromeRun(pages: chrome, selectedID: chrome[4].id)?.pageIDs == [chrome[4].id])
        #expect(FriendStoryPOIChromeRun(pages: chrome, selectedID: chrome[5].id)?.pageIDs == [chrome[5].id])
        var otherAuthor = chrome[5]
        otherAuthor.authorID = bob
        #expect(!chrome[5].sharesStop(with: otherAuthor))
    }

    private func groups(_ places: [RatedPOI]) -> [FriendStoryGroup] {
        FriendStoryFeed.groups(reals: [], ratedPOIs: places, userProvider: user, now: now)
    }

    private func visit(_ id: Int, author: UUID, ago: TimeInterval, media ids: [Int], day: String? = nil) -> RatedPOI.CheckIn {
        .init(id: uuid(id), userId: author, createdAt: now.addingTimeInterval(-ago), media: ids.map {
            .init(id: uuid($0), kind: .photo(URL(fileURLWithPath: "/tmp/place-entry-fixture-\($0).jpg")))
        }, visitDay: day)
    }

    private func place(_ id: Int, visits: [RatedPOI.CheckIn]) -> RatedPOI {
        .init(poi: .init(id: uuid(id), name: "Place entry fixture",
                        coordinate: .init(latitude: 47.6 + Double(id - 500) * 0.1, longitude: -122.3),
                        category: .coffee),
              highlight: nil, secondary: nil, media: visits.flatMap(\.media), checkIns: visits,
              comments: [], endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0),
              tags: [], isFavoritedByCurrentUser: false, favoritesCount: 0)
    }

    private func user(_ id: UUID) -> User? { .init(id: id, handle: "person", avatarURL: nil) }

    private var origin: FriendStoryNavigation.MapSnapshot {
        .init(camera: nil, region: .init(center: .init(latitude: 47.6, longitude: -122.3),
                                       span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1)))
    }

    private func uuid(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", value))!
    }
}
