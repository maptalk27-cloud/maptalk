import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
struct POICheckInPeopleTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func unreadRingsFollowViewerPagesPerPersonIncludingUnloadedVideo() throws {
        let reads = StoryReadStore()
        let me = UUID(), friend = UUID()
        var mine = checkIn(user: me, secondsAgo: 30)
        mine.media.append(.init(kind: .video(url: URL(fileURLWithPath: "/tmp/clip.mov"), poster: nil)))
        let theirs = checkIn(user: friend, secondsAgo: 20)
        var locked = checkIn(user: me, secondsAgo: 10)
        locked.ownerOnly = true
        let place = rated([mine, theirs, locked, checkIn(user: me, secondsAgo: StoryReadKeys.freshWindow)])
        let pages = POIPlaceHistoryPresentation.contributors(for: place, userProvider: { _ in nil })
        let mineKeys = try #require(pages.first { $0.userId == me }?.items.filter { $0.timestamp == mine.activityDate }.map(\.readKey))
        let friendKey = try #require(pages.first { $0.userId == friend }?.items.first?.readKey)
        let metadata = [mine.id: mine.media.map(\.id)]
        var visits = place.checkIns
        visits[0].media.removeLast()
        func rings() -> Set<UUID> {
            reads.unreadVisitors(at: place.id, visits: visits, mediaIDs: metadata, now: now)
        }
        #expect(rings() == [me, friend])
        reads.markViewed(try #require(mineKeys.first), now: now)
        #expect(rings() == [me, friend])
        reads.markViewed(friendKey, now: now)
        #expect(rings() == [me])
        reads.markViewed(try #require(mineKeys.last), now: now)
        #expect(rings().isEmpty)
        visits.append(checkIn(user: friend, secondsAgo: 1))
        #expect(rings() == [friend])
    }

    @Test func onlyThePrivateVisitShowsALockToItsOwner() {
        let owner = UUID()
        let mine = RatedPOI.CheckIn(userId: owner, ownerOnly: true)
        let shared = RatedPOI.CheckIn(userId: owner, ownerOnly: false)
        let other = RatedPOI.CheckIn(userId: UUID(), ownerOnly: true)
        let unknown = RatedPOI.CheckIn(userId: owner)
        let visits = rated([mine, shared, other, unknown]).checkIns
        #expect(visits.filter { $0.isPrivate(to: owner) }.map(\.id) == [mine.id])
        #expect(!mine.isPrivate(to: nil))
    }

    @Test func pendingPlaceholderUsesIntendedAudienceNotItsPrivateStorageFlag() {
        #expect(BackendStore.checkInOwnerOnly(visibility: "private", moderation: "approved", queuedVisibility: nil) == true)
        #expect(BackendStore.checkInOwnerOnly(visibility: "public", moderation: "pending", queuedVisibility: nil) == false)
        #expect(BackendStore.checkInOwnerOnly(visibility: "private", moderation: "local_pending", queuedVisibility: "public") == false)
        #expect(BackendStore.checkInOwnerOnly(visibility: "private", moderation: "local_pending", queuedVisibility: "private") == true)
        #expect(BackendStore.checkInOwnerOnly(visibility: "private", moderation: "local_pending", queuedVisibility: nil) == nil)
        #expect(BackendStore.checkInOwnerOnly(visibility: "unknown", moderation: nil, queuedVisibility: nil) == nil)
    }

    @Test
    func repeatVisitsHaveOneStableAvatarWithAllMediaAndUnreadKeys() throws {
        let person = UUID()
        let friend = UUID()
        let first = checkIn(user: person, secondsAgo: 1_000)
        let second = checkIn(user: person, secondsAgo: 100)
        let other = checkIn(user: friend, secondsAgo: 500)
        let place = rated([first, other, second])
        let group = try #require(MapStoryFeed.poiGroup(for: place, onlyRecentStories: true,
            userProvider: { User(id: $0, handle: "person", avatarURL: nil) }, now: now))

        #expect(group.sharers.map(\.id) == [person, friend])
        #expect(group.sharers.first?.timestamp == second.activityDate)
        #expect(group.sharers.first?.readKeys.count == 2)
        #expect(group.sharers.first?.hasStory == true)
        #expect(group.ratedPOI.checkIns == place.checkIns)
        #expect(group.ratedPOI.media.count == 3)
        let before = try #require(MapStoryFeed.poiGroup(for: rated([first, other]), onlyRecentStories: true,
            userProvider: { _ in nil }, now: now))
        let beforeKeys = Set(before.sharers.flatMap(\.readKeys))
        let newKeys = group.sharers.flatMap(\.readKeys).filter { !beforeKeys.contains($0) }
        #expect(newKeys.count == 1)
        #expect(newKeys.first == readKey(placeID: place.id, checkIn: second))
        #expect(before.sharers.first { $0.id == person }?.id == group.sharers.first?.id)
    }

    @Test
    func freshVisitsAreFilteredBeforeGroupingWithoutErasingOldVisits() throws {
        let person = UUID()
        let old = checkIn(user: person, secondsAgo: StoryReadKeys.freshWindow + 100)
        let fresh = checkIn(user: person, secondsAgo: 100, media: false)
        let place = rated([old, fresh])
        let recent = try #require(MapStoryFeed.poiGroup(for: place, onlyRecentStories: true,
            userProvider: { _ in nil }, now: now))
        #expect(recent.sharers.count == 1)
        #expect(recent.sharers.first?.hasStory == false)
        #expect(recent.sharers.first?.readKeys.isEmpty == true)
        #expect(recent.ratedPOI.checkIns.count == 2)
        let all = try #require(MapStoryFeed.poiGroup(for: place, onlyRecentStories: false,
            userProvider: { _ in nil }, now: now))
        #expect(all.sharers.count == 1)
        #expect(all.sharers.first?.readKeys.count == 1)
    }

    @Test
    func footprintsAndMarkerCountRepresentUniquePeopleUsingTheirLatestVisit() throws {
        let person = UUID()
        let friend = UUID()
        let old = checkIn(user: person, secondsAgo: 300)
        var latest = checkIn(user: person, secondsAgo: 10)
        latest.endorsement = .hype
        let place = rated([old, checkIn(user: friend, secondsAgo: 100), latest])
        let detail = ExperienceDetailView(mode: .poi(place))
        let footprints = detail.checkInEngagements(for: place)
        #expect(place.checkInPersonCount == 2)
        #expect(footprints.map(\.userId) == [person, friend])
        #expect(footprints.map(\.id) == [person, friend])
        #expect(footprints.first?.timestamp == latest.activityDate)
        #expect(footprints.first?.endorsement == .hype)
        #expect(detail.contentData(for: .poi(place)).poiStats?.checkIns == 2)
        #expect(place.checkIns.count == 3)
    }

    @Test
    func storyViewerAndFeedUseIdenticalKeysForDelayedPublishedVisits() throws {
        var visit = checkIn(user: UUID(), secondsAgo: 100_000)
        visit.publishedAt = now.addingTimeInterval(-10)
        let place = rated([visit])
        let group = try #require(MapStoryFeed.poiGroup(for: place, onlyRecentStories: true,
            userProvider: { _ in nil }, now: now))
        let contributors = ExperienceDetailView(mode: .poi(place)).poiStoryContributors(for: place)
        #expect(contributors.first?.mostRecent == visit.activityDate)
        #expect(contributors.flatMap(\.items).map(\.readKey) == group.sharers.flatMap(\.readKeys))
    }

    @Test
    func missingUserProfilesDoNotMergeDifferentPeopleAndPlaceBoundariesStaySeparate() throws {
        let first = checkIn(user: UUID(), secondsAgo: 10)
        let second = checkIn(user: UUID(), secondsAgo: 10)
        let place = rated([first, second])
        let group = try #require(MapStoryFeed.poiGroup(for: place, onlyRecentStories: true,
            userProvider: { _ in nil }, now: now))
        #expect(group.sharers.count == 2)
        #expect(Set(group.sharers.map(\.id)) == Set([first.userId, second.userId]))
        #expect(rated([first]).checkInPersonCount == 1)
        #expect(rated([second]).checkInPersonCount == 1)
        #expect(rated([]).checkInPersonCount == 0)
    }

    @Test
    func updatedPlaceOverviewKeepsOldAndLocationOnlyVisitsWithoutDuplicatingPeople() throws {
        let person = UUID()
        let friend = UUID()
        let old = checkIn(user: person, secondsAgo: StoryReadKeys.freshWindow + 100)
        let latest = checkIn(user: person, secondsAgo: 10, media: false)
        let other = checkIn(user: friend, secondsAgo: 20)
        let place = rated([old, other, latest])
        let contributors = POIPlaceHistoryPresentation.contributors(for: place, userProvider: { _ in nil })

        #expect(contributors.map(\.userId) == [person, friend])
        let own = try #require(contributors.first)
        #expect(own.items.map(\.id) == [latest.id, old.media[0].id])
        #expect(own.items.first?.media.content == .emoji("📍"))
        #expect(own.items.last?.readKey == readKey(placeID: place.id, checkIn: old))
        #expect(own.mostRecent == latest.activityDate)
        // Passing a narrower visibility projection must never recover others.
        let restricted = POIPlaceHistoryPresentation.contributors(
            for: rated([latest]), userProvider: { _ in nil })
        #expect(restricted.map(\.userId) == [person])
        #expect(restricted.first?.items.map(\.id) == [latest.id])
    }

    @Test
    func placeHistoryStartsAtLatestPublicationAndKeepsEachVisitsMediaOrder() throws {
        let owner = UUID()
        var earlier = checkIn(user: owner, secondsAgo: 100)
        earlier.media.append(.init(kind: .photo(URL(fileURLWithPath: "/tmp/earlier-second.jpg"))))
        var latest = checkIn(user: owner, secondsAgo: 10_000)
        latest.publishedAt = now.addingTimeInterval(-10)
        latest.media.append(.init(kind: .video(url: URL(fileURLWithPath: "/tmp/latest-second.mov"), poster: nil)))
        let place = rated([earlier, latest])
        let contributor = try #require(POIPlaceHistoryPresentation.contributors(
            for: place, userProvider: { _ in nil }).first)

        #expect(contributor.items.map(\.id) == latest.media.map(\.id) + earlier.media.map(\.id))
        #expect(POIPlaceHistoryPresentation.startIndex(in: contributor, mediaID: nil) == 0)
        #expect(POIPlaceHistoryPresentation.startIndex(in: contributor, mediaID: earlier.media[0].id) == 2)
        #expect(POIPlaceHistoryPresentation.startIndex(in: contributor, mediaID: latest.media[1].id) == 1)
        #expect(POIPlaceHistoryPresentation.startIndex(in: contributor, mediaID: UUID()) == nil)
        #expect(contributor.items.map(\.timestamp) == [latest.activityDate, latest.activityDate,
                                                       earlier.activityDate, earlier.activityDate])
        #expect(contributor.mostRecent == latest.activityDate)
        // The presentation sorts locally; the shared person model and source
        // visits retain their existing semantics for every other consumer.
        #expect(place.checkInPeople().first?.checkIns.map(\.id) == [earlier.id, latest.id])
        #expect(place.checkIns.map(\.id) == [earlier.id, latest.id])
    }

    @Test
    func placeHistoryKeepsEveryAccessiblePersonAndOldVisitWithoutThreeAuthorLimit() throws {
        let people = (0..<5).map { _ in UUID() }
        let oldVisits = people.enumerated().map { index, person in
            checkIn(user: person, secondsAgo: StoryReadKeys.freshWindow + 1_000 + Double(index))
        }
        let latest = checkIn(user: people[0], secondsAgo: 10, media: false)
        let place = rated(oldVisits + [latest])
        let contributors = POIPlaceHistoryPresentation.contributors(for: place, userProvider: { _ in nil })

        #expect(contributors.count == people.count)
        #expect(Set(contributors.map(\.userId)) == Set(people))
        #expect(contributors.first?.userId == people[0])
        #expect(contributors.first?.items.map(\.id) == [latest.id, oldVisits[0].media[0].id])
        #expect(contributors.flatMap(\.items).count == oldVisits.count + 1)
        #expect(place.checkInPersonCount == people.count)
    }

    @Test(arguments: [false, true])
    func personalMediaSlicePreservesAggregatedPlaceHistoryInBothCardSizes(expanded: Bool) {
        let person = UUID()
        let visits = [
            checkIn(user: person, secondsAgo: StoryReadKeys.freshWindow + 100),
            checkIn(user: person, secondsAgo: 10)
        ]
        let place = rated(visits)
        // Both list and map entries use the same slice, keeping the original
        // place history available for an explicit place open.
        let detail = ExperienceDetailView(mode: .poi(place), isExpanded: expanded,
                                         usesUpdatedPOIStyle: true, poiBrowsingUserID: person)
        #expect(detail.browsingPOISelection(for: place)?.checkIn.id == visits.last?.id)
        #expect(detail.galleryItems(for: place).count == 1)
        #expect(detail.poi?.checkIns.map(\.id) == visits.map(\.id))
        #expect(POIPlaceHistoryPresentation.contributors(for: place,
            userProvider: { _ in nil }).first?.items.count == 2)
    }

    @Test
    func visitDayCountsKeepAllOriginalMediaButCountEachPersonDayOnce() throws {
        let owner = UUID()
        var first = checkIn(user: owner, secondsAgo: 300)
        var repeated = checkIn(user: owner, secondsAgo: 200)
        var anotherDay = checkIn(user: owner, secondsAgo: 100)
        first.visitDay = "2026-11-23"
        repeated.visitDay = "2026-11-23"
        anotherDay.visitDay = "2026-11-24"
        let place = rated([first, repeated, anotherDay])
        let person = try #require(place.checkInPeople().first)
        #expect(person.visitDayCount == 2)
        #expect(person.checkIns.count == 3)
        #expect(person.checkIns.flatMap(\.media).count == 3)
        #expect(UserMapViewModel.Footprint(ratedPOI: place, visits: place.checkIns).totalVisits == 2)
    }

    @Test
    func canonicalVisitDayWinsAndLegacyFallbackUsesFixedCoordinateRounding() {
        let midnight = Date(timeIntervalSince1970: 0)
        var visit = RatedPOI.CheckIn(userId: UUID(), createdAt: midnight)
        visit.visitDay = "2026-11-24"
        #expect(POIVisitDay.key(for: visit, coordinate: .init(latitude: 0, longitude: -180)) == "2026-11-24")
        #expect(POIVisitDay.key(for: midnight, coordinate: .init(latitude: 0, longitude: -7.5)) == "1970-01-01")
        #expect(POIVisitDay.key(for: midnight, coordinate: .init(latitude: 0, longitude: -7.6)) == "1969-12-31")
        #expect(POIVisitDay.key(for: midnight, coordinate: .init(latitude: 0, longitude: 180)) == "1970-01-01")
    }

    private func checkIn(user: UUID, secondsAgo: Double, media: Bool = true) -> RatedPOI.CheckIn {
        .init(userId: user, createdAt: now.addingTimeInterval(-secondsAgo),
            media: media ? [.init(kind: .photo(URL(fileURLWithPath: "/tmp/photo.jpg")))] : [])
    }

    private func rated(_ checkIns: [RatedPOI.CheckIn]) -> RatedPOI {
        .init(poi: .init(id: UUID(uuidString: "00000000-0000-0000-0000-000000000123")!, name: "One place",
                        coordinate: .init(latitude: 47.6, longitude: -122.3), category: .viewpoint),
            highlight: nil, secondary: nil, media: checkIns.flatMap(\.media), checkIns: checkIns, comments: [],
            endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0), tags: [],
            isFavoritedByCurrentUser: false, favoritesCount: 0)
    }

    private func readKey(placeID: UUID, checkIn: RatedPOI.CheckIn) -> String {
        StoryReadKeys.poiStoryPage(poiId: placeID, checkInId: checkIn.id,
            mediaId: checkIn.media[0].id, timestamp: checkIn.activityDate)
    }
}
