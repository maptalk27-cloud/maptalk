import CoreLocation
import Foundation
import Testing
@testable import maptalk

@MainActor
struct FriendStoryFeedTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let alice = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let bob = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    @Test
    func mountedPostRefreshesTextAndBubbleTogetherOnlyForItsOwner() {
        var source = reel(id: 314, author: alice, ago: 1)
        source.message = "Old text"
        var row = record(id: 314, author: alice, kind: "reel", ago: 1)
        row.title = "New title"
        row.inlineBubbles = [.init(offset: 1, memberIds: [uuid(211)])]
        let owner = FriendStoryContentView.refreshOwnerDocument(source, from: row, viewer: alice)
        #expect(owner.message == "New title\n" + row.caption)
        #expect(owner.inlineBubbles == row.inlineBubbles && owner.inlineBubbleBody == row.caption)
        let guest = FriendStoryContentView.refreshOwnerDocument(source, from: row, viewer: bob)
        #expect(guest.message == source.message && guest.inlineBubbles == nil)
        row.inlineBubbles = nil
        let cleared = FriendStoryContentView.refreshOwnerDocument(owner, from: row, viewer: alice)
        #expect(cleared.inlineBubbles == nil && cleared.inlineBubbleBody == nil)
    }

    @Test
    func ownRoadRailKeepsPendingAndPrivateWithoutLeakingToAnotherViewer() throws {
        let pending = recordCopy(record(id: 301, author: alice, kind: "road", ago: 400,
            media: [backendMedia(701, video: true)]), visibility: "private", moderation: "local_pending")
        let saved = recordCopy(record(id: 302, author: alice, kind: "road", ago: 200,
            media: [backendMedia(702, video: true)]), visibility: "private")
        let old = recordCopy(record(id: 303, author: alice, kind: "road", ago: StoryReadKeys.freshWindow + 1,
            media: [backendMedia(703, video: true)]), visibility: "private")
        let published = record(id: 304, author: alice, kind: "road", ago: 50, media: [backendMedia(704, video: true)])
        let friend = record(id: 305, author: bob, kind: "road", ago: 60, media: [backendMedia(705, video: true)])
        let otherPrivate = recordCopy(friend, visibility: "private")
        let all = [pending, saved, old, published, otherPrivate]
        let roadPlaces = zip([301, 302, 303, 304, 305], all).map { id, row in
            place(id: id, visits: [.init(id: row.id, userId: row.ownerId, createdAt: row.activityDate)])
        }
        func feed(_ viewer: UUID, _ publicRows: [BackendMemory]) -> [FriendStoryGroup] {
            FriendStoryFeed.groups(reals: [], ratedPOIs: [], roadPlaces: roadPlaces, backendRecords: publicRows,
                ownRoads: .init(viewerID: viewer, records: all), userProvider: { _ in nil }, now: now)
        }
        let mine = try #require(feed(alice, [published, friend]).first { $0.authorID == alice })
        #expect(mine.pages.map(\.memoryID) == [pending.id, saved.id, published.id])
        #expect(mine.pages.compactMap { p in
            if case let .poi(_, visit, _) = p.content { return visit.ownerOnly }
            return nil
        } == [true, true, false])
        // Even when supplied the same local source, another viewer cannot gain
        // Alice's private or unconfirmed activity, or discover foreign public
        // roads absent from that viewer's authorized feed.
        let aliceFromBob = feed(bob, [published]).first { $0.authorID == alice }
        #expect(aliceFromBob?.pages.map(\.memoryID) == [published.id])
        #expect(feed(alice, []).allSatisfy { $0.authorID == alice })
    }

    @Test
    func ownRoadAcknowledgementKeepsSelectedStoryAndExactVideoTarget() throws {
        let confirmed = record(id: 306, author: alice, kind: "road", ago: 120,
            media: [backendMedia(807, video: true)])
        let pending = recordCopy(record(id: 306, author: alice, kind: "road", ago: 120,
            media: [backendMedia(706, video: true)]), visibility: "private", moderation: "local_pending")
        let places = [place(id: 306, visits: [.init(id: confirmed.id, userId: alice, createdAt: confirmed.activityDate)])]
        func rail(_ original: BackendMemory, publicRows: [BackendMemory]) -> [FriendStoryGroup] {
            FriendStoryFeed.groups(reals: [], ratedPOIs: [], roadPlaces: places, backendRecords: publicRows,
                ownRoads: .init(viewerID: alice, records: [original]), userProvider: { _ in nil }, now: now)
        }
        var session = try #require(FriendStorySession(groups: rail(pending, publicRows: []), authorID: alice))
        let selected = try #require(session.currentPage)
        #expect(selected.mediaID == pending.media.first?.id)
        session.reconcile(with: rail(confirmed, publicRows: [confirmed]), now: now)
        #expect(session.currentPage?.id == selected.id)
        #expect(session.currentPage?.readKey == selected.readKey)
        #expect(session.currentPage?.mediaID == confirmed.media.first?.id)
        #expect(session.currentGroup?.pages.count == 1)
    }

    @Test
    func directMapTapReplaysOnlyTheSelectedHistoricalPrivateRoadWithoutAddingItToTheRail() throws {
        let video = backendMedia(809, video: true)
        var original = recordCopy(record(id: 308, author: alice, kind: "road",
            ago: 3 * StoryReadKeys.freshWindow, media: [video]), visibility: "private")
        original.roadTrace = [.init(latitude: 47.61, longitude: -122.31),
                              .init(latitude: 47.62, longitude: -122.30)]
        let road = try #require(RecordedRoadStore.mapRecord(original))
        let rail = FriendStoryFeed.groups(reals: [], ratedPOIs: [], roadPlaces: FriendStoryFeed.roadStoryPlaces([road]),
            backendRecords: [], ownRoads: .init(viewerID: alice, records: [original]), userProvider: { _ in nil }, now: now)
        #expect(rail.isEmpty)

        func open(_ row: BackendMemory, as viewer: UUID) -> FriendStoryGroup? {
            FriendStoryFeed.mapRoadGroup(for: road, record: row, viewerID: viewer, user: nil, now: now)
        }
        let group = try #require(open(original, as: alice))
        #expect(group.authorID == alice)
        #expect(group.pages.count == 1)
        let page = try #require(group.pages.first)
        #expect(page.kind == .roadVideo)
        #expect(page.memoryID == original.id)
        #expect(page.mediaID == video.id)
        #expect(page.publishedAt == original.activityDate)
        guard case let .poi(_, visit, _) = page.content else {
            Issue.record("A map-selected road should reuse the POI check-in card")
            return
        }
        #expect(visit.ownerOnly == true)
        // Keep the foreign privacy check independent of expiry.
        var freshPrivate = recordCopy(record(id: 310, author: alice, kind: "road", ago: 30,
                                            media: [video]), visibility: "private")
        freshPrivate.roadTrace = original.roadTrace
        let freshRoad = try #require(RecordedRoadStore.mapRecord(freshPrivate))
        #expect(FriendStoryFeed.mapRoadGroup(for: freshRoad, record: freshPrivate, viewerID: bob,
                                            user: nil, now: now) == nil)
        let another = record(id: 309, author: alice, kind: "road", ago: 30, media: [video])
        #expect(open(another, as: alice) == nil)
    }

    @Test
    func seattleMockMediaMatrixAppearsAsOnePublicPostFeedRun() throws {
        let groups = FriendStoryFeed.postGroups(reals: PreviewData.sampleReals,
            userProvider: PreviewData.user(for:))
        let posts = groups.flatMap(\.pages).sorted(by: FriendStoryPage.newestPostFirst).compactMap { page -> RealPost? in
            if case let .reel(post) = page.content { return post }
            return nil
        }
        let ownSeattle = posts.filter {
            $0.userId == PreviewData.currentUser.id && $0.locationName == "Seattle Waterfront"
        }
        #expect(ownSeattle.count == 25, "All public photo/video/text samples must reach the Home Post feed")
        let ownIDs = Set(ownSeattle.map(\.id))
        let runs = PostPlaceGrouping.groups(posts, mode: .consecutive).filter { run in
            run.posts.contains { ownIDs.contains($0.id) }
        }
        #expect(runs.count == 1, "A friend mock must not split the requested Seattle preview matrix")
        #expect(runs.first?.count == 25)
        #expect(Set(ownSeattle.compactMap(\.locationID)).count == 1)
        #expect(posts.allSatisfy { $0.visibility == .publicAll }, "Private samples must remain private")
    }

    @Test
    func consecutiveVisitsAtOnePlaceShareOneMomentWithoutLosingOriginalPages() throws {
        let first = visit(id: 101, author: alice, ago: 100, media: [media(700), media(701)])
        let second = visit(id: 102, author: alice, ago: 50, media: [media(702)])
        let group = try #require(groups(places: [place(id: 500, visits: [second, first])]).first)
        #expect(group.moments.count == 1)
        #expect(group.moments[0].pageRange == 0..<3)
        #expect(group.moments[0].placeID == uuid(500))
        #expect(group.moments[0].id == group.pages[0].id)
        #expect(group.pages.map(\.memoryID) == [first.id, first.id, second.id])
        #expect(group.pages.map(\.mediaID) == [uuid(700), uuid(701), uuid(702)])
        #expect(Set(group.readKeys).count == 3)
        #expect(group.momentIndex(containing: 0) == 0)
        #expect(group.momentIndex(containing: 2) == 0)
        #expect(group.momentIndex(containing: 3) == nil)
        #expect(group.momentIndex(containing: -1) == nil)
    }

    @Test
    func anotherPlaceOrReelSeparatesReturnVisitsInsteadOfReorderingTheStory() throws {
        let first = visit(id: 101, author: alice, ago: 500)
        let elsewhere = visit(id: 102, author: alice, ago: 400)
        let returned = visit(id: 103, author: alice, ago: 300)
        let originalReel = reel(id: 201, author: alice, ago: 200)
        let afterReel = visit(id: 104, author: alice, ago: 100)
        let group = try #require(groups(reals: [originalReel], places: [
            place(id: 500, visits: [first, returned, afterReel]),
            // Same display name and coordinate must not merge separate IDs.
            place(id: 501, visits: [elsewhere])
        ]).first)
        #expect(group.pages.map(\.memoryID) == [first.id, elsewhere.id, returned.id, originalReel.id, afterReel.id])
        #expect(group.moments.map(\.pageRange) == [0..<1, 1..<2, 2..<3, 3..<4, 4..<5])
        #expect(group.moments.map(\.placeID) == [uuid(500), uuid(501), uuid(500), nil, uuid(500)])
    }

    @Test
    func sharedPlaceMomentsNeverCombineDifferentAuthors() throws {
        let first = visit(id: 101, author: alice, ago: 100)
        let other = visit(id: 102, author: bob, ago: 75)
        let repeated = visit(id: 103, author: alice, ago: 50)
        let result = groups(places: [place(id: 500, visits: [first, other, repeated])])
        let own = try #require(result.first { $0.authorID == alice })
        let friend = try #require(result.first { $0.authorID == bob })
        #expect(own.moments.count == 1)
        #expect(own.pages.map(\.memoryID) == [first.id, repeated.id])
        #expect(friend.moments.count == 1)
        #expect(friend.pages.map(\.memoryID) == [other.id])
    }

    @Test
    func backendRepeatedVisitsGroupBeforeDownloadsAndKeepTheirIdentityAfterDownloads() throws {
        let first = record(id: 101, author: alice, kind: "poi", ago: 100, media: [backendMedia(700)])
        let second = record(id: 102, author: alice, kind: "poi", ago: 50, media: [backendMedia(701)])
        let pending = try #require(groups(records: [second, first]).first)
        #expect(pending.moments.count == 1)
        #expect(pending.moments[0].pageRange == 0..<2)
        #expect(pending.pages.allSatisfy { !$0.isMediaReady })
        let loaded = try #require(groups(places: [place(id: 500, visits: [
            visit(id: 101, author: alice, ago: 100, media: [media(700)]),
            visit(id: 102, author: alice, ago: 50, media: [media(701)])
        ])], records: [first, second]).first)
        #expect(loaded.pages.allSatisfy { $0.isMediaReady })
        #expect(loaded.pages.map(\.id) == pending.pages.map(\.id))
        #expect(loaded.moments.map(\.id) == pending.moments.map(\.id))
        #expect(loaded.readKeys == pending.readKeys)
    }

    @Test
    func groupedVisitCanBeSwipedAndDeletedIndependently() throws {
        let first = visit(id: 101, author: alice, ago: 100)
        let second = visit(id: 102, author: alice, ago: 50)
        let result = groups(places: [place(id: 500, visits: [first, second])])
        var session = try #require(FriendStorySession(groups: result, authorID: alice))
        #expect(session.currentPage?.memoryID == first.id)
        let advanced = session.movePage(by: 1)
        #expect(advanced)
        #expect(session.currentPage?.memoryID == second.id)
        #expect(session.currentGroup?.moments.count == 1)
        session.invalidate(memoryIDs: [first.id])
        #expect(session.currentPage?.memoryID == second.id)
        #expect(session.currentPageIndex == 0)
        #expect(session.currentGroup?.moments.first?.pageRange == 0..<1)
    }

    @Test
    func oneAuthorHasOneEntryAcrossPlacesRepeatedVisitsAndReels() throws {
        let first = visit(id: 101, author: alice, ago: 300)
        let repeated = visit(id: 102, author: alice, ago: 100)
        let elsewhere = visit(id: 103, author: alice, ago: 50)
        let other = visit(id: 104, author: bob, ago: 20)
        let reel = reel(id: 201, author: alice, ago: 200)
        let groups = groups(reals: [reel], places: [place(id: 500, visits: [first, repeated, other]),
                                                   place(id: 501, visits: [elsewhere])])
        #expect(groups.count == 2)
        let group = try #require(groups.first { $0.authorID == alice })
        #expect(group.pages.map(\.memoryID) == [first.id, reel.id, repeated.id, elsewhere.id])
        #expect(group.pages.allSatisfy { $0.authorID == alice })
        #expect(group.latestTimestamp == elsewhere.activityDate)
        #expect(groups.first?.authorID == bob)
    }

    @Test
    func sharedPlaceSlicesKeepExactOriginalAuthorAndVisit() throws {
        let a = visit(id: 101, author: alice, ago: 100)
        let b = visit(id: 102, author: bob, ago: 80)
        let rated = place(id: 500, visits: [a, b])
        let groups = groups(places: [rated])
        let page = try #require(groups.first { $0.authorID == alice }?.pages.first)
        guard case let .poi(originalPlace, checkIn, media) = page.content else {
            Issue.record("A POI must not be represented as a fake Reel")
            return
        }
        #expect(originalPlace.id == rated.id)
        #expect(checkIn.id == a.id)
        #expect(checkIn.userId == alice)
        #expect(media?.id == a.media.first?.id)
        #expect(page.discussionTarget == .place(rated.id))
        #expect(originalPlace.checkIns.count == 2)
    }

    @Test
    func oldVisitDoesNotReturnWhenSamePersonChecksInAgain() {
        let old = visit(id: 101, author: alice, ago: StoryReadKeys.freshWindow + 1)
        let boundary = visit(id: 102, author: alice, ago: StoryReadKeys.freshWindow)
        let fresh = visit(id: 103, author: alice, ago: StoryReadKeys.freshWindow - 0.001)
        let rated = place(id: 500, visits: [old, boundary, fresh])
        let result = groups(places: [rated])
        #expect(result.first?.pages.map(\.memoryID) == [fresh.id])
        #expect(rated.checkIns.count == 3)
    }

    @Test
    func offlineCaptureBecomesRecentAtFirstPublicationAndPreservesCaptureTime() throws {
        var saved = visit(id: 101, author: alice, ago: StoryReadKeys.freshWindow * 2)
        saved.publishedAt = now.addingTimeInterval(-20)
        let page = try #require(groups(places: [place(id: 500, visits: [saved])]).first?.pages.first)
        #expect(page.publishedAt == saved.publishedAt)
        #expect(page.capturedAt == saved.createdAt)
        #expect(page.expiresAt == saved.publishedAt!.addingTimeInterval(StoryReadKeys.freshWindow))
        #expect(page.readKey == StoryReadKeys.poiStoryPage(poiId: uuid(500), checkInId: saved.id,
            mediaId: saved.media[0].id, timestamp: saved.activityDate))
    }

    @Test
    func delayedUploadsKeepStoryOrderAndAgeFromFirstPublishTap() throws {
        var first = reel(id: 201, author: alice, ago: 10)
        first.publishedAt = now.addingTimeInterval(-200)
        var second = visit(id: 101, author: alice, ago: 1_000)
        second.publishedAt = now.addingTimeInterval(-100)

        let group = try #require(groups(reals: [first], places: [place(id: 500, visits: [second])]).first)

        #expect(group.pages.map(\.memoryID) == [first.id, second.id])
        #expect(group.pages.map(\.publishedAt) == [first.activityDate, second.activityDate])
        #expect(group.pages.map(\.expiresAt) == [first.activityDate, second.activityDate].map {
            $0.addingTimeInterval(StoryReadKeys.freshWindow)
        })
    }

    @Test
    func uploadCompletingAfterSeventyTwoHoursDoesNotReviveEitherPostKind() {
        var oldReel = reel(id: 201, author: alice, ago: 0)
        oldReel.publishedAt = now.addingTimeInterval(-StoryReadKeys.freshWindow)
        var oldVisit = visit(id: 101, author: alice, ago: 0)
        oldVisit.publishedAt = now.addingTimeInterval(-StoryReadKeys.freshWindow)

        #expect(groups(reals: [oldReel], places: [place(id: 500, visits: [oldVisit])]).isEmpty)
    }

    @Test
    func nineMediaReelRemainsOneOriginalCardAndBubbleIsNotFlattened() throws {
        var original = reel(id: 201, author: alice, ago: 100)
        original.attachments = (0..<9).map { .init(id: uuid(700 + $0), kind: .photo(photoURL)) }
        original.capsuleId = uuid(900)
        let group = try #require(groups(reals: [original]).first)
        #expect(group.pages.count == 1)
        #expect(group.pages.first?.expectedMedia.count == 9)
        #expect(group.pages.first?.kind == .reelCard)
        guard case let .reel(stored) = group.pages[0].content else { Issue.record("Missing Reel"); return }
        #expect(stored.id == original.id)
        #expect(stored.attachments.map(\.id) == original.attachments.map(\.id))
        #expect(stored.capsuleId == original.capsuleId)
        #expect(group.pages.first?.discussionTarget == .memory(original.id))
    }

    @Test
    func actualNoMediaPOIAndCaptionOnlyReelAreReadablePages() throws {
        let checkIn = visit(id: 101, author: alice, ago: 100, media: [])
        let original = reel(id: 201, author: alice, ago: 50)
        let result = try #require(groups(reals: [original], places: [place(id: 500, visits: [checkIn])]).first)
        #expect(result.pages.map(\.kind) == [.poiLocationOnly, .reelCard])
        #expect(result.pages.allSatisfy { $0.isMediaReady })
        #expect(result.pages.first?.mediaID == nil)
        let readKey = StoryReadKeys.poiVisit(poiId: uuid(500), checkInId: checkIn.id,
            timestamp: checkIn.activityDate)
        #expect(result.pages.first?.readKey == readKey)
        #expect(readKey == "poi-visit:\(uuid(500).uuidString):\(checkIn.id.uuidString):\(Int(checkIn.activityDate.timeIntervalSinceReferenceDate))",
            "Extracting the helper must preserve existing persisted read keys")
    }

    @Test
    func locationOnlyBackendAndProjectedVisitsShareTheirOriginalReadKey() throws {
        let metadata = record(id: 101, author: alice, kind: "poi", ago: 20)
        var projected = visit(id: 101, author: alice, ago: 120, media: [])
        projected.publishedAt = metadata.publishedAt
        let backendPage = try #require(groups(records: [metadata]).first?.pages.first)
        let projectedPage = try #require(groups(places: [place(id: 500, visits: [projected])]).first?.pages.first)
        let publishedAt = try #require(metadata.publishedAt)

        #expect(backendPage.readKey == projectedPage.readKey)
        #expect(backendPage.readKey == StoryReadKeys.poiVisit(poiId: uuid(500), checkInId: metadata.id,
            timestamp: publishedAt))
        #expect(groups(records: [metadata], viewed: [backendPage.readKey]).first?.hasUnviewed == false)
    }

    @Test
    func sourceMediaOrderWinsOverUUIDOrdering() throws {
        let assets: [RatedPOI.Media] = [media(800), media(600), media(700)]
        let visit = visit(id: 101, author: alice, ago: 100, media: assets)
        let result = try #require(groups(places: [place(id: 500, visits: [visit])]).first)
        #expect(result.pages.map(\.mediaID) == assets.map { Optional($0.id) })
        #expect(Set(result.pages.map(\.id)).count == 3)
    }

    @Test
    func equalPublicationTimeUsesStableRecordAndAuthorOrdering() {
        let a = reel(id: 203, author: alice, ago: 20)
        let b = reel(id: 201, author: alice, ago: 20)
        let c = reel(id: 202, author: bob, ago: 20)
        let result = groups(reals: [a, c, b])
        #expect(result.map(\.authorID) == [alice, bob])
        #expect(result.first?.pages.map(\.memoryID) == [b.id, a.id])
        #expect(groups(reals: [b, a, c]).first?.pages.map(\.id) == result.first?.pages.map(\.id))
    }

    @Test
    func unreadAuthorsPrecedeNewerReadAuthors() throws {
        let a = reel(id: 201, author: alice, ago: 200)
        let b = reel(id: 202, author: bob, ago: 20)
        let result = groups(reals: [a, b], viewed: [StoryReadKeys.real(b)])
        #expect(result.map(\.authorID) == [alice, bob])
        #expect(result.first?.hasUnviewed == true)
        #expect(result.last?.hasUnviewed == false)
    }

    @Test
    func privateReelsAndExpiredReelsNeverEnterProjectedStories() {
        var privateReel = reel(id: 201, author: alice, ago: 10)
        privateReel.visibility = .privateOnly
        let old = reel(id: 202, author: alice, ago: StoryReadKeys.freshWindow)
        var shortened = reel(id: 203, author: alice, ago: 10)
        shortened.expiresAt = now.addingTimeInterval(-1)
        #expect(groups(reals: [privateReel, old, shortened]).isEmpty)
    }

    @Test
    func authoritativeEmptyBackendSnapshotDoesNotFallbackToStaleProjection() {
        let cached = reel(id: 201, author: alice, ago: 20)
        #expect(groups(reals: [cached], records: []).isEmpty)
        #expect(groups(reals: [cached], records: nil).count == 1)
    }

    @Test
    func backendOnlyAllowsEligiblePublicRecords() {
        var record = record(id: 101, author: alice, kind: "poi", ago: 20)
        record.moderationStatus = "local_pending"
        let privateRecord = recordCopy(record, visibility: "private", moderation: "approved")
        let rejected = recordCopy(record, moderation: "rejected")
        let unknown = self.record(id: 104, author: alice, kind: "collection", ago: 20)
        #expect(groups(records: [record, privateRecord, rejected, unknown]).isEmpty)
    }

    @Test
    func missingDownloadsKeepStablePOIMediaPagesInsteadOfBecomingNoMedia() throws {
        let descriptors = [backendMedia(800, video: true), backendMedia(600)]
        let metadata = record(id: 101, author: alice, kind: "poi", ago: 20, media: descriptors)
        let before = try #require(groups(records: [metadata]).first)
        #expect(before.pages.count == 2)
        #expect(before.pages.allSatisfy { $0.kind == .poiMedia && !$0.isMediaReady })
        #expect(before.pages.map(\.mediaID) == descriptors.map { Optional($0.id) })
        #expect(before.pages.first?.expectedMedia.first?.kind == .video)

        let loaded = visit(id: 101, author: alice, ago: 20,
            media: [.init(id: uuid(800), kind: .video(url: photoURL, poster: nil)), media(600)])
        let after = try #require(groups(places: [place(id: 500, visits: [loaded])], records: [metadata]).first)
        #expect(after.pages.map(\.id) == before.pages.map(\.id))
        #expect(after.readKeys == before.readKeys)
        #expect(after.pages.allSatisfy { $0.isMediaReady })
    }

    @Test(arguments: [false, true])
    func backendPOIFeedbackAppearsWithoutACachedVisit(hasMedia: Bool) throws {
        var metadata = record(id: 101, author: alice, kind: "poi", ago: 20,
            media: hasMedia ? [backendMedia(700)] : [])
        metadata.feedback = .init(endorsement: "hype", comment: "A lovely quiet stop")
        let page = try #require(groups(records: [metadata]).first?.pages.first)
        guard case let .poi(place, visit, _) = page.content else { Issue.record("Missing POI"); return }

        #expect(visit.endorsement == .hype)
        #expect(visit.comment == "A lovely quiet stop")
        #expect(place.checkIns.first { $0.id == metadata.id }?.comment == visit.comment)
        #expect(page.authorID == metadata.ownerId)
        #expect(page.memoryID == metadata.id)
        #expect(page.publishedAt == metadata.publishedAt)
        #expect(page.isMediaReady == !hasMedia)
    }

    @Test(arguments: [false, true])
    func backendPOIFeedbackPreservesProjectedEditsIncludingExplicitClears(cleared: Bool) throws {
        var metadata = record(id: 101, author: alice, kind: "poi", ago: 20,
            media: [backendMedia(700), backendMedia(701)])
        metadata.feedback = .init(endorsement: "hype", comment: "Older server feedback")
        var projected = visit(id: 101, author: alice, ago: 20, media: [media(700), media(701)])
        projected.endorsement = cleared ? nil : .solid
        projected.comment = cleared ? nil : "Newer local feedback"
        let pages = try #require(groups(places: [place(id: 500, visits: [projected])],
            records: [metadata]).first?.pages)

        #expect(pages.count == 2)
        #expect(pages.map(\.mediaID) == [uuid(700), uuid(701)])
        for page in pages {
            guard case let .poi(place, visit, _) = page.content else { Issue.record("Missing POI"); continue }
            #expect(visit.endorsement == projected.endorsement)
            #expect(visit.comment == projected.comment)
            #expect(place.checkIns.first { $0.id == metadata.id }?.comment == projected.comment)
            #expect(page.memoryID == metadata.id)
            #expect(page.publishedAt == metadata.publishedAt)
            #expect(page.isMediaReady)
        }
    }

    @Test(arguments: [false, true])
    func backendCustomFeelingAppearsWithoutACachedVisit(hasMedia: Bool) throws {
        var metadata = record(id: 101, author: alice, kind: "poi", ago: 20,
            media: hasMedia ? [backendMedia(700)] : [])
        metadata.feedback = .init(endorsement: nil, comment: "Just taking it in", customEmoji: "🫠")
        let page = try #require(groups(records: [metadata]).first?.pages.first)
        guard case let .poi(place, visit, _) = page.content else { Issue.record("Missing POI"); return }

        #expect(visit.customEmoji == "🫠")
        #expect(visit.endorsement == nil)
        #expect(visit.comment == "Just taking it in")
        #expect(place.checkIns.first { $0.id == metadata.id }?.customEmoji == "🫠")
        #expect(place.endorsements == .init(hype: 0, solid: 0, meh: 0, questionable: 0))
        #expect(page.publishedAt == metadata.publishedAt)
        #expect(page.isMediaReady == !hasMedia)
    }

    @Test(arguments: [false, true])
    func backendCustomFeelingPreservesPendingEditsAndExplicitClear(cleared: Bool) throws {
        var metadata = record(id: 101, author: alice, kind: "poi", ago: 20,
            media: [backendMedia(700), backendMedia(701)])
        metadata.feedback = .init(endorsement: nil, comment: "Older note", customEmoji: "🫠")
        var projected = visit(id: 101, author: alice, ago: 20, media: [media(700), media(701)])
        projected.customEmoji = cleared ? nil : "🥹"
        projected.comment = cleared ? nil : "Newer note"
        let pages = try #require(groups(places: [place(id: 500, visits: [projected])],
            records: [metadata]).first?.pages)

        #expect(pages.count == 2)
        for page in pages {
            guard case let .poi(place, visit, _) = page.content else { Issue.record("Missing POI"); continue }
            #expect(visit.customEmoji == projected.customEmoji)
            #expect(visit.endorsement == nil)
            #expect(visit.comment == projected.comment)
            #expect(place.checkIns.first { $0.id == metadata.id }?.customEmoji == projected.customEmoji)
            #expect(page.publishedAt == metadata.publishedAt)
        }
    }

    @Test(arguments: [false, true])
    func backendPOIFeedbackRejectsMismatchedCachedVisit(wrongAuthor: Bool) throws {
        var metadata = record(id: 101, author: alice, kind: "poi", ago: 20)
        metadata.feedback = .init(endorsement: "solid", comment: "The actual author's note")
        var mismatched = visit(id: 101, author: wrongAuthor ? bob : alice, ago: 20)
        mismatched.endorsement = .questionable
        mismatched.comment = "Must not appear"
        let page = try #require(groups(places: [place(id: wrongAuthor ? 500 : 501, visits: [mismatched])],
            records: [metadata]).first?.pages.first)
        guard case let .poi(place, visit, _) = page.content else { Issue.record("Missing POI"); return }

        #expect(place.id == uuid(500))
        #expect(visit.userId == alice)
        #expect(visit.endorsement == .solid)
        #expect(visit.comment == "The actual author's note")
    }

    @Test
    func backendReelSlotsRemainStableWhileCachedAttachmentsArePartial() throws {
        let assets = (0..<9).map { backendMedia(700 + $0) }
        let metadata = record(id: 201, author: alice, kind: "reel", ago: 20, media: assets)
        var cached = reel(id: 201, author: alice, ago: 20)
        cached.attachments = [.init(id: uuid(704), kind: .photo(photoURL)), .init(id: uuid(700), kind: .photo(photoURL))]
        let before = try #require(groups(reals: [cached], records: [metadata]).first?.pages.first)
        #expect(before.expectedMedia.map(\.id) == assets.map(\.id))
        #expect(before.isMediaReady == false)
        guard case let .reel(partial) = before.content else { Issue.record("Missing Reel"); return }
        #expect(partial.attachments.map(\.id) == [uuid(700), uuid(704)])
        cached.attachments = assets.map { .init(id: $0.id, kind: .photo(photoURL)) }
        let after = try #require(groups(reals: [cached], records: [metadata]).first?.pages.first)
        #expect(after.id == before.id)
        #expect(after.expectedMedia.count == 9)
        #expect(after.isMediaReady)
    }

    @Test
    func backendMetadataRefreshesCaptionOwnerAndPublicationRatherThanCachedValues() throws {
        var cached = reel(id: 201, author: alice, ago: 50)
        cached.message = "stale caption"
        var metadata = record(id: 201, author: alice, kind: "reel", ago: 20)
        metadata.title = "Friday"
        metadata.postLike = .init(liked: true, count: 2)
        let page = try #require(groups(reals: [cached], records: [metadata]).first?.pages.first)
        guard case let .reel(real) = page.content else { Issue.record("Missing Reel"); return }
        #expect(real.message == "Friday\ncaption")
        #expect(real.postLike == metadata.postLike)
        #expect(page.publishedAt == metadata.publishedAt)
        #expect(page.expiresAt == metadata.publishedAt!.addingTimeInterval(StoryReadKeys.freshWindow))
        #expect(real.id == cached.id)
    }

    @Test
    func backendPostPagesKeepStablePlaceIdentityBeforeAndAfterMediaHydration() throws {
        let locationID = UUID()
        var first = record(id: 241, author: alice, kind: "reel", ago: 30)
        first.locationId = locationID
        first.locationName = "Waterfront"
        var second = record(id: 242, author: alice, kind: "reel", ago: 20)
        second.locationId = locationID
        second.locationName = "Seattle Waterfront"
        var stale = reel(id: 241, author: alice, ago: 30)
        stale.locationID = UUID()

        for cached in [[RealPost](), [stale]] {
            let pages = groups(reals: cached, records: [first, second]).flatMap(\.pages)
            let posts = pages.compactMap { page -> RealPost? in
                if case let .reel(post) = page.content { return post }
                return nil
            }
            #expect(posts.count == 2)
            #expect(posts.allSatisfy { $0.locationID == locationID })
            #expect(Set(pages.compactMap(\.locationKey)).count == 1)
            #expect(PostPlaceGrouping.groups(posts, mode: .consecutive).map(\.count) == [2])
        }
    }

    @Test
    func backendOwnerCannotBeReplacedByMismatchingCachedAuthor() throws {
        var cached = reel(id: 201, author: bob, ago: 20)
        cached.attachments = [.init(id: uuid(700), kind: .photo(photoURL))]
        let metadata = record(id: 201, author: alice, kind: "reel", ago: 20, media: [backendMedia(700)])
        let page = try #require(groups(reals: [cached], records: [metadata]).first?.pages.first)
        #expect(page.authorID == alice)
        #expect(!page.isMediaReady)
    }

    @Test
    func duplicatesDoNotCreateDuplicateEntriesOrCrash() {
        let original = reel(id: 201, author: alice, ago: 20)
        let visit = visit(id: 101, author: alice, ago: 30)
        let rated = place(id: 500, visits: [visit, visit])
        let projected = groups(reals: [original, original], places: [rated, rated])
        #expect(projected.first?.pages.count == 2)
        let metadata = record(id: 101, author: alice, kind: "poi", ago: 20,
            media: [backendMedia(700), backendMedia(700)])
        #expect(groups(places: [rated, rated], records: [metadata, metadata]).first?.pages.count == 1)
    }

    @Test
    func oneHeavyAuthorDoesNotHideAuthorsAfterFirstHundredRecords() {
        let records = (0..<150).map { record(id: 1_000 + $0, author: alice, kind: "reel", ago: Double($0 + 1)) }
            + [record(id: 2_000, author: bob, kind: "poi", ago: 300)]
        let result = groups(records: records)
        #expect(result.count == 2)
        #expect(result.first { $0.authorID == alice }?.pages.count == 150)
        #expect(result.first { $0.authorID == bob }?.pages.count == 1)
    }

    @Test
    func canonicalPlaceLocationIsSharedButInvalidCoordinatesNeverUsePhoneFallback() throws {
        let visits = [visit(id: 101, author: alice, ago: 20), visit(id: 102, author: bob, ago: 10)]
        let result = groups(places: [place(id: 500, visits: visits)])
        #expect(Set(result.flatMap(\.pages).compactMap(\.locationKey)).count == 1)
        #expect(result.first?.pages.first?.coordinate?.latitude == 47.6)
        var invalid = reel(id: 201, author: alice, ago: 20)
        invalid.center = .init(latitude: .nan, longitude: 250)
        let page = try #require(groups(reals: [invalid]).first?.pages.first)
        #expect(page.coordinate == nil)
        #expect(page.locationKey == nil)
    }

    @Test
    func firstEntryStartsAtFirstUnreadAndAllReadReplaysFromFirstSlice() throws {
        let first = visit(id: 101, author: alice, ago: 100)
        let last = visit(id: 102, author: alice, ago: 20, media: [media(700), media(701)])
        let result = groups(places: [place(id: 500, visits: [first, last])])
        let pages = try #require(result.first?.pages)
        let partial = try #require(FriendStorySession(groups: result, authorID: alice, viewedKeys: [pages[0].readKey]))
        #expect(partial.currentPage?.id == pages[1].id)
        let complete = try #require(FriendStorySession(groups: result, authorID: alice,
            viewedKeys: Set(pages.map(\.readKey))))
        #expect(complete.currentPage?.id == pages[0].id)
        #expect(complete.currentPageIndex == 0)
    }

    @Test
    func pageBoundariesNeverImplicitlySwitchAuthorsOrWrap() throws {
        let result = groups(reals: [reel(id: 201, author: alice, ago: 30), reel(id: 202, author: bob, ago: 20)])
        var session = try #require(FriendStorySession(groups: result, authorID: alice))
        let original = session.currentPage?.id
        let navigationResult1 = !session.movePage(by: -1)
        #expect(navigationResult1)
        let navigationResult2 = !session.movePage(by: 1)
        #expect(navigationResult2)
        let navigationResult3 = !session.movePage(by: Int.max)
        #expect(navigationResult3)
        #expect(session.selectedAuthorID == alice)
        #expect(session.currentPage?.id == original)
        let navigationResult4 = !session.moveAuthor(by: Int.max)
        #expect(navigationResult4)
        let navigationResult5 = session.selectAuthor(id: bob)
        #expect(navigationResult5)
        let navigationResult6 = !session.moveAuthor(by: -1)
        #expect(navigationResult6)
        #expect(session.selectedAuthorID == bob)
    }

    @Test
    func switchingBackToAuthorResumesTheirExactSlice() throws {
        let a = visit(id: 101, author: alice, ago: 100, media: [media(700), media(701), media(702)])
        let b = visit(id: 102, author: bob, ago: 20)
        let result = groups(places: [place(id: 500, visits: [a, b])])
        var session = try #require(FriendStorySession(groups: result, authorID: alice))
        let navigationResult7 = session.movePage(by: 2)
        #expect(navigationResult7)
        let saved = session.currentPage?.id
        let navigationResult8 = session.selectAuthor(id: bob)
        #expect(navigationResult8)
        let navigationResult9 = session.selectAuthor(id: alice)
        #expect(navigationResult9)
        #expect(session.currentPage?.id == saved)
        #expect(session.currentPageIndex == 2)
        let navigationResult10 = !session.selectPage(id: "another-author-or-unknown-page")
        #expect(navigationResult10)
    }

    @Test
    func sessionFreezesOrderAndMembershipWhileUpdatingLoadedPayloads() throws {
        let a = record(id: 101, author: alice, kind: "poi", ago: 100, media: [backendMedia(700)])
        let b = record(id: 201, author: bob, kind: "reel", ago: 20)
        let initial = groups(records: [a, b])
        var session = try #require(FriendStorySession(groups: initial, authorID: alice))
        let originalPage = session.currentPage?.id
        let originalAuthors = session.groups.map(\.id)
        let newA = record(id: 202, author: alice, kind: "reel", ago: 1)
        let c = record(id: 203, author: uuid(3), kind: "reel", ago: 2)
        let loaded = visit(id: 101, author: alice, ago: 100, media: [media(700)])
        let refreshed = groups(places: [place(id: 500, visits: [loaded])], records: [a, b, newA, c])
        session.reconcile(with: refreshed, now: now)
        #expect(session.groups.map(\.id) == originalAuthors)
        #expect(session.groups.flatMap(\.pages).count == 2)
        #expect(session.currentPage?.id == originalPage)
        #expect(session.currentPage?.isMediaReady == true)
        let navigationResult11 = !session.selectAuthor(id: uuid(3))
        #expect(navigationResult11)
    }

    @Test
    func deletingCurrentPageChoosesNextSameAuthorThenPrevious() throws {
        let originals = [reel(id: 201, author: alice, ago: 100), reel(id: 202, author: alice, ago: 70),
                         reel(id: 203, author: alice, ago: 20), reel(id: 204, author: bob, ago: 10)]
        var session = try #require(FriendStorySession(groups: groups(reals: originals), authorID: alice))
        let navigationResult12 = session.movePage(by: 1)
        #expect(navigationResult12)
        session.invalidate(memoryIDs: [uuid(202)])
        #expect(session.currentPage?.memoryID == uuid(203))
        session.invalidate(memoryIDs: [uuid(203)])
        #expect(session.currentPage?.memoryID == uuid(201))
        #expect(session.selectedAuthorID == alice)
        session.invalidate(memoryIDs: [uuid(201)])
        #expect(session.isEnded)
        #expect(session.currentPage == nil)
        #expect(session.groups.isEmpty)
        let navigationResult13 = !session.selectAuthor(id: bob)
        #expect(navigationResult13)
    }

    @Test
    func authoritativeRevocationCannotBeOverriddenByStaleRefreshedPayload() throws {
        let originals = [reel(id: 201, author: alice, ago: 100), reel(id: 202, author: alice, ago: 70)]
        let initial = groups(reals: originals)
        var session = try #require(FriendStorySession(groups: initial, authorID: alice))
        session.reconcile(with: initial, now: now, validMemoryIDs: [uuid(202)])
        #expect(session.currentPage?.memoryID == uuid(202))
        #expect(session.currentGroup?.pages.count == 1)
        session.reconcile(with: initial, now: now, validMemoryIDs: [uuid(201), uuid(202)])
        #expect(session.currentGroup?.pages.map(\.memoryID) == [uuid(202)])
    }

    @Test
    func naturalExpiryRetentionRequiresExplicitStillVisibleRecordAndOnlyKeepsCurrent() throws {
        let original = reel(id: 201, author: alice, ago: StoryReadKeys.freshWindow - 1)
        let next = reel(id: 202, author: alice, ago: 20)
        let initial = groups(reals: [original, next])
        var retained = try #require(FriendStorySession(groups: initial, authorID: alice))
        let future = now.addingTimeInterval(2)
        let fresh = FriendStoryFeed.groups(reals: [next], ratedPOIs: [], userProvider: { _ in nil }, now: future)
        retained.reconcile(with: fresh, now: future, retainCurrentExpiredPage: true,
            validMemoryIDs: [original.id, next.id])
        #expect(retained.currentPage?.memoryID == original.id)
        let navigationResult14 = retained.movePage(by: 1)
        #expect(navigationResult14)
        retained.reconcile(with: fresh, now: future, retainCurrentExpiredPage: true,
            validMemoryIDs: [original.id, next.id])
        #expect(retained.currentGroup?.pages.map(\.memoryID) == [next.id])
        var unknownAccess = try #require(FriendStorySession(groups: initial, authorID: alice))
        unknownAccess.reconcile(with: fresh, now: future, retainCurrentExpiredPage: true)
        #expect(unknownAccess.currentPage?.memoryID == next.id)
    }

    @Test
    func expiredLastPageDoesNotAutomaticallyAdvanceToAnotherAuthor() throws {
        let a = reel(id: 201, author: alice, ago: StoryReadKeys.freshWindow - 1)
        let b = reel(id: 202, author: bob, ago: 20)
        var session = try #require(FriendStorySession(groups: groups(reals: [a, b]), authorID: alice))
        session.reconcile(with: groups(reals: [b]), now: now.addingTimeInterval(2))
        #expect(session.isEnded)
        #expect(session.selectedAuthorID == nil)
    }

    @Test
    func deletedSavedPositionIsNotResurrectedWhenReturningToAuthor() throws {
        let originals = [reel(id: 201, author: alice, ago: 100), reel(id: 202, author: alice, ago: 50),
                         reel(id: 203, author: bob, ago: 20)]
        var session = try #require(FriendStorySession(groups: groups(reals: originals), authorID: alice))
        let navigationResult15 = session.movePage(by: 1)
        #expect(navigationResult15)
        let navigationResult16 = session.selectAuthor(id: bob)
        #expect(navigationResult16)
        session.invalidate(memoryIDs: [uuid(202)])
        let navigationResult17 = session.selectAuthor(id: alice)
        #expect(navigationResult17)
        #expect(session.currentPage?.memoryID == uuid(201))
    }

    @Test
    func sessionEndClearsSnapshotsAndCannotBeRevivedByReconciliation() throws {
        let original = groups(reals: [reel(id: 201, author: alice, ago: 100)])
        var session = try #require(FriendStorySession(groups: original, authorID: alice))
        session.end()
        session.reconcile(with: original, now: now)
        #expect(session.isEnded)
        #expect(session.groups.isEmpty)
        #expect(session.resumePageIDs.isEmpty)
        let navigationResult18 = !session.moveAuthor(by: 0)
        #expect(navigationResult18)
        #expect(FriendStorySession(groups: [], authorID: alice) == nil)
    }

    private var photoURL: URL { URL(fileURLWithPath: "/tmp/friend-story-fixture.jpg") }

    private func uuid(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!
    }

    private func media(_ number: Int) -> RatedPOI.Media { .init(id: uuid(number), kind: .photo(photoURL)) }

    private func visit(id: Int, author: UUID, ago: TimeInterval, media: [RatedPOI.Media]? = nil) -> RatedPOI.CheckIn {
        .init(id: uuid(id), userId: author, createdAt: now.addingTimeInterval(-ago),
            media: media ?? [self.media(id + 10_000)])
    }

    private func place(id: Int, visits: [RatedPOI.CheckIn]) -> RatedPOI {
        .init(poi: .init(id: uuid(id), name: "Shared place", coordinate: .init(latitude: 47.6, longitude: -122.3),
            category: .coffee), highlight: nil, secondary: nil, media: visits.flatMap(\.media), checkIns: visits,
            comments: [], endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0), tags: [],
            isFavoritedByCurrentUser: false, favoritesCount: 0)
    }

    private func reel(id: Int, author: UUID, ago: TimeInterval) -> RealPost {
        let time = now.addingTimeInterval(-ago)
        return .init(id: uuid(id), userId: author, center: .init(latitude: 47.6, longitude: -122.3),
            radiusMeters: 220, message: "caption", attachments: [], likes: [], comments: [],
            visibility: .publicAll, createdAt: time, expiresAt: time.addingTimeInterval(StoryReadKeys.freshWindow))
    }

    private func backendMedia(_ id: Int, video: Bool = false) -> BackendMedia {
        .init(id: uuid(id), mimeType: video ? "video/mp4" : "image/jpeg", byteCount: 100,
            path: "/v1/media/\(uuid(id).uuidString)")
    }

    private func record(id: Int, author: UUID, kind: String, ago: TimeInterval,
                        media: [BackendMedia] = []) -> BackendMemory {
        let time = now.addingTimeInterval(-ago)
        return .init(id: uuid(id), ownerId: author, owner: .init(id: author, handle: "person"), kind: kind,
            visibility: "public", location: .init(latitude: 47.61, longitude: -122.31), caption: "caption",
            place: kind == "poi" ? .init(id: uuid(500), sourceId: nil, name: "Shared place", category: "coffee",
                coordinate: .init(latitude: 47.6, longitude: -122.3)) : nil,
            media: media, createdAt: time.addingTimeInterval(-100), publishedAt: time,
            expiresAt: time.addingTimeInterval(StoryReadKeys.freshWindow), moderationStatus: "approved")
    }

    private func recordCopy(_ value: BackendMemory, visibility: String? = nil,
                            moderation: String? = nil) -> BackendMemory {
        .init(id: value.id, ownerId: value.ownerId, owner: value.owner, kind: value.kind,
            visibility: visibility ?? value.visibility, location: value.location, caption: value.caption,
            place: value.place, media: value.media, createdAt: value.createdAt, publishedAt: value.publishedAt,
            expiresAt: value.expiresAt, moderationStatus: moderation ?? value.moderationStatus)
    }

    private func groups(reals: [RealPost] = [], places: [RatedPOI] = [], records: [BackendMemory]? = nil,
                        viewed: Set<String> = []) -> [FriendStoryGroup] {
        FriendStoryFeed.groups(reals: reals, ratedPOIs: places, backendRecords: records, viewedKeys: viewed,
            userProvider: { User(id: $0, handle: $0 == alice ? "Alice" : "Bob", avatarURL: nil) }, now: now)
    }
}
