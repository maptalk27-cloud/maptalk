import Combine
import CoreLocation
import XCTest
@testable import maptalk

final class PersonalProfilePlaceRemovalTests: XCTestCase {
    @MainActor
    func testExistingOwnerRoadsJoinCheckInsByDateNotPublicProfileOrPlaceHistory() async throws {
        let owner = BackendUser(id: UUID(), handle: "owner")
        let other = BackendUser(id: UUID(), handle: "other")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("owner-road-archive-\(UUID())")
        let store = BackendStore(user: owner.user, api: BackendAPI(baseURL: URL(string: "https://roads.invalid")!),
                                 storageDirectory: directory, automaticallySync: false, observesConnectivity: false)
        defer {
            store.clearLocalMedia()
            try? FileManager.default.removeItem(at: directory)
        }
        let now = Date()
        func road(_ owner: BackendUser, _ age: TimeInterval, isPrivate: Bool, id: UUID = UUID(),
                  pending: Bool = false) -> BackendMemory {
            let date = now.addingTimeInterval(-age)
            let points = [BackendCoordinate(latitude: 47.60, longitude: -122.33),
                          BackendCoordinate(latitude: 47.61, longitude: -122.34)]
            return BackendMemory(id: id, ownerId: owner.id, owner: owner, kind: "road",
                visibility: isPrivate ? "private" : "public", location: points[0], caption: "", place: nil,
                media: [.init(id: UUID(), mimeType: "video/mp4", byteCount: 20, path: "/video")],
                createdAt: date, publishedAt: isPrivate ? nil : date, expiresAt: date.addingTimeInterval(86400),
                moderationStatus: pending ? "local_pending" : "approved", roadTrace: points)
        }
        let recent = road(owner, 1000, isPrivate: true, pending: true)
        let old = road(owner, 86400 * 6, isPrivate: false)
        let foreign = road(other, 1, isPrivate: true)
        // Persisted source snapshot predates profile creation — no republish/new event.
        store.roadRecords.send([old, foreign, recent])
        let source = ProfileArchiveSource(environment: .connected(to: store))
        XCTAssertEqual(source.entries.compactMap { $0.recordedRoad?.id }, [recent.id, old.id])
        let row = try XCTUnwrap(source.entries.first { $0.recordedRoad?.id == recent.id })
        XCTAssertEqual(row.kind, .visit)
        XCTAssertEqual(row.date, recent.createdAt)
        XCTAssertNil(row.placeID)
        XCTAssertNil(row.checkIn)
        XCTAssertTrue(row.isPrivate && row.isPendingRoad)
        XCTAssertTrue(source.guestEntries.isEmpty)
        XCTAssertTrue(source.ownerPostGrid.isEmpty)

        var synced = recent
        synced.moderationStatus = "approved"
        store.roadRecords.send([synced, old])
        XCTAssertEqual(source.entries.compactMap { $0.recordedRoad?.id }, [recent.id, old.id])
        XCTAssertFalse(try XCTUnwrap(source.entries.first { $0.id == row.id }).isPendingRoad)
        store.roadRecords.send([old])
        XCTAssertFalse(source.entries.contains { $0.id == row.id })
    }

    @MainActor
    func testMixedVisitsUseOneSequenceAndKeepRoadsOutOfPlaceHistory() async throws {
        let env = Fixture().environment
        let owner = env.myMapArchive.currentUserID
        let visits = ProfileArchiveSource(environment: env).entries.filter { $0.checkIn?.userId == owner }
        let first = try XCTUnwrap(visits.first)
        let second = try XCTUnwrap(visits.dropFirst().first)
        let road = RecordedRoad(id: UUID(), ownerID: owner, title: "Drive", createdAt: .now,
            coordinates: [.init(latitude: 47, longitude: -122), .init(latitude: 47.3, longitude: -122.4)], videoURL: nil)
        let row = try XCTUnwrap(ProfileArchiveSource.roadRow(road, owner: owner))
        let entries = [first, row, second]
        let index = ProfileMapIndex(entries: entries, roadOwnerID: owner)
        let ids = entries.compactMap { $0.checkIn?.id ?? $0.recordedRoad?.id }
        for (offset, entry) in entries.enumerated() {
            let seq = try XCTUnwrap(ProfileVisitSequence(starting: entry, queue: entries, index: index,
                environment: env, isGuestPreview: false))
            XCTAssertEqual(seq.first, ids[offset])
            XCTAssertEqual(seq.pager.items.map(\.id), ids)
            XCTAssertNil(index.pin(for: row.id))
        }
        XCTAssertNil(ProfileVisitSequence(starting: row, queue: entries, index: index, environment: env, isGuestPreview: true))
    }

    @MainActor
    func testDeletingOneVisitKeepsSameDaySiblingsAndBookmarkWithoutAdoptingFriendsVisits() async throws {
        let fixture = Fixture()
        let archive = fixture.environment.myMapArchive
        var place = try XCTUnwrap(archive.privatePOIs.first { $0.id == fixture.placeID })
        let owner = archive.currentUserID
        let morning = RatedPOI.CheckIn(userId: owner, visitDay: "2026-11-21")
        let evening = RatedPOI.CheckIn(userId: owner, visitDay: "2026-11-21")
        let yesterday = RatedPOI.CheckIn(userId: owner, visitDay: "2026-11-20")
        let friend = RatedPOI.CheckIn(userId: UUID(), visitDay: "2026-11-19")
        place.checkIns = [morning, evening, yesterday, friend]
        archive.savePOI(place, publicVersion: place, audience: .livePublic)
        let source = ProfileArchiveSource(environment: fixture.environment)
        func row(_ visit: RatedPOI.CheckIn) throws -> ProfileEntry {
            try XCTUnwrap(source.entries.first { $0.checkIn?.id == visit.id })
        }
        func visibleVisits() -> Set<UUID> {
            Set(source.entries.filter { $0.placeID == fixture.placeID.uuidString }.compactMap { $0.checkIn?.id })
        }
        XCTAssertEqual(visibleVisits(), [morning.id, evening.id, yesterday.id])
        try await source.removePlaceRow(try row(morning))
        XCTAssertEqual(visibleVisits(), [evening.id, yesterday.id])
        try await source.removePlaceRow(try row(evening))
        XCTAssertEqual(visibleVisits(), [yesterday.id])
        try await source.removePlaceRow(try row(yesterday))
        XCTAssertTrue(visibleVisits().isEmpty)
        XCTAssertTrue(source.entries.contains { $0.kind == .saved && $0.placeID == fixture.placeID.uuidString })
    }

    @MainActor
    func testDeleteCheckInRemovesOnlyThatVisitAndKeepsBookmark() async throws {
        let fixture = Fixture()
        let source = ProfileArchiveSource(environment: fixture.environment)
        let row = try XCTUnwrap(source.entries.first { $0.checkIn?.id == fixture.first.id })
        try await source.removePlaceRow(row)
        // A stale row action must not fall back to deleting the whole POI.
        try await source.removePlaceRow(row)

        let archive = fixture.environment.myMapArchive
        let remaining = Set([fixture.second.id, fixture.other.id])
        XCTAssertEqual(Set(try XCTUnwrap(archive.privatePOIs.first { $0.id == fixture.placeID }).checkIns.map(\.id)), remaining)
        XCTAssertEqual(Set(try XCTUnwrap(archive.publicPOIOverlays.first { $0.id == fixture.placeID }).checkIns.map(\.id)), remaining)
        XCTAssertFalse(source.guestEntries.contains { $0.checkIn?.id == fixture.first.id })
        XCTAssertTrue(source.guestEntries.contains { $0.checkIn?.id == fixture.second.id })
        XCTAssertTrue(source.entries.contains { $0.kind == .saved && $0.placeID == fixture.placeID.uuidString })
    }

    @MainActor
    func testPlaceRemovalRefusesPostRows() async throws {
        let source = ProfileArchiveSource(environment: Fixture().environment)
        let post = try XCTUnwrap(source.entries.first { $0.kind == .post })
        let originalIDs = Set(source.entries.map(\.id))
        do {
            try await source.removePlaceRow(post)
            XCTFail("A place-list action must not remove a Post")
        } catch {
            XCTAssertEqual(Set(source.entries.map(\.id)), originalIDs)
        }
    }

    @MainActor
    func testUnsaveRemovesOnlyBookmarkEvenAfterReopeningProfile() async throws {
        let fixture = Fixture()
        let source = ProfileArchiveSource(environment: fixture.environment)
        let row = try XCTUnwrap(source.entries.first { $0.kind == .saved && $0.placeID == fixture.placeID.uuidString })
        try await source.removePlaceRow(row)

        let reopened = ProfileArchiveSource(environment: fixture.environment)
        for profile in [source, reopened] {
            XCTAssertFalse(profile.entries.contains { $0.id == row.id })
            XCTAssertEqual(Set(profile.entries.filter { $0.placeID == row.placeID }.compactMap { $0.checkIn?.id }),
                           Set([fixture.first.id, fixture.second.id]))
            XCTAssertTrue(profile.guestEntries.contains { $0.checkIn?.id == fixture.first.id })
        }
    }

    @MainActor
    private struct Fixture {
        let environment: AppEnvironment
        let placeID = UUID()
        let first: RatedPOI.CheckIn
        let second: RatedPOI.CheckIn
        let other: RatedPOI.CheckIn

        init() {
            environment = AppEnvironment.bootstrap()
            let owner = environment.myMapArchive.currentUserID
            first = .init(userId: owner)
            second = .init(userId: owner)
            other = .init(userId: UUID())
            let place = RatedPOI(
                poi: .init(id: placeID, name: "Fixture cafe", coordinate: .init(latitude: 47, longitude: -122), category: .other),
                highlight: nil, secondary: nil, media: [], checkIns: [first, second, other], comments: [],
                endorsements: .init(hype: 0, solid: 0, meh: 0, questionable: 0), tags: [],
                isFavoritedByCurrentUser: true, favoritesCount: 1)
            environment.myMapArchive.savePOI(place, publicVersion: place, audience: .livePublic)
        }
    }
}
