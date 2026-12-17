#if DEBUG && targetEnvironment(simulator)
import Combine
import CoreLocation
import XCTest
@testable import maptalk

final class ProfileAGuestProjectionTests: XCTestCase {
    @MainActor
    func testProfileLayoutRestoresOnlyMovedPostsAndNeverCreatesDrafts() async throws {
        let owner = UUID()
        func post(_ latitude: Double) -> RealPost {
            RealPost(id: UUID(), userId: owner, center: .init(latitude: latitude, longitude: -122),
                radiusMeters: 120, message: "Private text", attachments: [], likes: [], comments: [],
                visibility: .privateOnly, createdAt: .now, expiresAt: .distantFuture, locationID: UUID())
        }
        let a = post(47), b = post(48), c = post(49)
        let destination = try XCTUnwrap(b.locationID)
        let records = [a, b, c].flatMap {
            MapEditablePostPreviewStore.layoutRecords([$0], at: $0.locationID ?? $0.id, owner: owner)
        }
        let store = MapEditablePostPreviewStore.layoutSession(owner: owner, records: records, names: [:])
        XCTAssertEqual(store.records, records)
        let initial = store.mapObservation.snapshot
        store.select(a.id)
        XCTAssertNil(store.ensureLeadingNotebookDraft())
        XCTAssertEqual(store.recordsAtSelectedPlace.map(\.id), [a.id])
        store.movePost(a.id, to: b.center, joining: destination)
        XCTAssertTrue(store.renameNotebookCollection(destination, to: "Trip"))
        XCTAssertEqual(Set(store.recordsAtSelectedPlace.map(\.id)), [a.id, b.id])
        var layout = ProfilePostLayout()
        layout.accept(store.mapObservation.snapshot, replacing: initial)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try layout.save(to: file)
        let restored = try ProfilePostLayout.load(from: file)
        let rows = [a, b, c].map { p in
            ProfileATrialEntry(id: "post:" + p.id.uuidString, kind: .post, title: "", subtitle: "",
                date: .now, coordinate: p.center, placeID: nil, thumbnailURL: nil, isPrivate: true, post: p)
        }
        let visible = restored.applying(to: rows)
        XCTAssertEqual(visible[0].post?.locationID, destination)
        XCTAssertEqual(visible[0].coordinate?.latitude, 48)
        XCTAssertEqual(rows[0].post?.center.latitude, 47)
        XCTAssertEqual(visible[2].post?.locationID, c.locationID)
        let index = ProfileATrialMapIndex(entries: visible)
        let timeline = index.ownerPostTimeline([rows[2], rows[0], rows[1]], owner: owner)
        XCTAssertEqual(timeline.map(\.id), [rows[2].id, rows[0].id, rows[1].id])
        XCTAssertEqual(timeline[1].coordinate?.latitude, 48)
        XCTAssertEqual(index.pin(for: timeline[1].id)?.id, index.pin(for: timeline[2].id)?.id)
        XCTAssertNotEqual(index.pin(for: timeline[0].id)?.id, index.pin(for: timeline[1].id)?.id)
        XCTAssertEqual(index.ownerPostTimeline([rows[1], rows[0]], owner: owner).map(\.id), [rows[1].id, rows[0].id])
        XCTAssertTrue(index.ownerPostTimeline(rows, owner: UUID()).isEmpty)
        XCTAssertEqual(restored.names[destination], "Trip")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Private text"))
    }

    @MainActor
    func testOwnMixedMapReadsOnlySelectedPrivatePostsBubbleWithoutGrantingGuestAccess() async throws {
        let env = AppEnvironment.bootstrap()
        let owner = env.currentUser.id, rider = UUID(), café = UUID()
        let parent = UUID(), peer = UUID()
        func post(_ id: UUID, author: UUID, visibility: RealPost.Visibility) -> RealPost {
            .init(id: id, userId: author, center: .init(latitude: 47, longitude: -122),
                  radiusMeters: 100, message: "Title\nBefore", attachments: [], likes: [], comments: [],
                  visibility: visibility, createdAt: .now, expiresAt: .distantFuture,
                  inlineBubbles: [.init(offset: 6, memberIds: [rider]), .init(offset: 6, memberIds: [café])],
                  inlineBubbleBody: "Before")
        }
        func entry(_ p: RealPost, guest: Bool = false, isPrivate: Bool = true) -> ProfileATrialEntry {
            .init(id: "post:" + p.id.uuidString, kind: .post, title: "Title", subtitle: "", date: .now,
                  coordinate: p.center, placeID: nil, thumbnailURL: nil, isPrivate: isPrivate,
                  post: p, isGuestProjection: guest)
        }
        let own = post(parent, author: owner, visibility: .privateOnly)
        let read = try XCTUnwrap(OwnerMapPostBubbleRead(entry: entry(own), guestView: false, in: env))
        let doc = try XCTUnwrap(read.document(for: own, in: env))
        XCTAssertEqual(doc.plainCaption, "Before")
        XCTAssertEqual(doc.groups, [[rider], [café]])
        XCTAssertNil(read.document(for: post(UUID(), author: owner, visibility: .privateOnly), in: env), "Preloaded sibling cards cannot reuse this selection.")
        XCTAssertNil(read.document(for: post(parent, author: peer, visibility: .privateOnly), in: env))
        XCTAssertNil(read.document(for: post(parent, author: owner, visibility: .friendsOnly), in: env))
        XCTAssertNil(OwnerMapPostBubbleRead(entry: entry(own), guestView: true, in: env))
        XCTAssertNil(OwnerMapPostBubbleRead(entry: entry(own, guest: true), guestView: false, in: env))
        XCTAssertNil(OwnerMapPostBubbleRead(entry: entry(own, isPrivate: false), guestView: false, in: env))
        XCTAssertNil(OwnerMapPostBubbleRead(entry: entry(post(parent, author: peer, visibility: .privateOnly)), guestView: false, in: env))
    }

    @MainActor
    func testMapPinHistoryKeepsOnlyMyVisibleVisitsToThisPlaceNewestFirst() throws {
        let me = UUID(), other = UUID()
        let landmark = POI(id: UUID(), name: "Gym", coordinate: .init(latitude: 47, longitude: -122), category: .other)
        let hiddenPhoto = RatedPOI.Media(kind: .photo(URL(fileURLWithPath: "/other.jpg")))
        let photo = RatedPOI.Media(kind: .photo(URL(fileURLWithPath: "/own.jpg")))
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let newest = RatedPOI.CheckIn(userId: me, createdAt: at, endorsement: .hype, media: [photo],
                                      comment: "Private note", ownerOnly: true)
        let earlier = RatedPOI.CheckIn(userId: me, createdAt: at.addingTimeInterval(-86400),
                                       endorsement: .solid, ownerOnly: false)
        let foreign = RatedPOI.CheckIn(userId: other, createdAt: at.addingTimeInterval(10), media: [hiddenPhoto])
        let notInCurrentFilter = RatedPOI.CheckIn(userId: me, createdAt: at.addingTimeInterval(20))
        let shared = RatedPOI(poi: landmark, highlight: "Public highlight", secondary: "Public subtitle",
            media: [hiddenPhoto], checkIns: [foreign, notInCurrentFilter],
            comments: [.init(userId: other, content: .text("Public conversation"))],
            endorsements: .init(hype: 99, solid: 88, meh: 77, questionable: 66), tags: [.init(tag: .explore, count: 44)],
            isFavoritedByCurrentUser: true, favoritesCount: 33)
        func entry(_ visit: RatedPOI.CheckIn?, kind: ProfileATrialKind = .visit, guest: Bool = false) -> ProfileATrialEntry {
            .init(id: UUID().uuidString, kind: kind, title: landmark.name, subtitle: "", date: visit?.activityDate ?? at,
                  coordinate: landmark.coordinate, placeID: landmark.id.uuidString, thumbnailURL: nil,
                  isPrivate: visit?.ownerOnly == true, checkIn: visit, poi: shared, isGuestProjection: guest)
        }
        let saved = entry(nil, kind: .saved)
        let rejected = [saved, entry(foreign), entry(notInCurrentFilter, guest: true)]
        let pin = try XCTUnwrap(ProfileATrialMapIndex(entries: rejected + [entry(earlier), entry(newest), entry(earlier)]).pin(for: saved.id))
        let history = try XCTUnwrap(pin.ownerVisitHistory(ownerID: me))
        XCTAssertEqual(history.id, landmark.id)
        XCTAssertEqual(history.checkIns, [newest, earlier], "Use only the distinct visit rows on this pin, not sibling data embedded in a shared POI.")
        XCTAssertEqual(history.media, [photo])
        XCTAssertTrue(history.comments.isEmpty)
        XCTAssertTrue(history.tags.isEmpty)
        XCTAssertNil(history.highlight)
        XCTAssertNil(history.secondary)
        XCTAssertEqual(history.favoritesCount, 0)
        XCTAssertEqual(history.endorsements, .init(hype: 1, solid: 0, meh: 0, questionable: 0))
        let noOwnerVisits = try XCTUnwrap(ProfileATrialMapIndex(entries: rejected).pin(for: saved.id))
        XCTAssertNil(noOwnerVisits.ownerVisitHistory(ownerID: me), "A bookmark or guest projection alone must not create an owner-history page.")
    }

    @MainActor
    func testOwnerRoadIsOnePlayableLineAndCannotBecomeAGuestPlaceMarker() throws {
        let me = UUID()
        let trace = [CLLocationCoordinate2D(latitude: 47, longitude: -122),
                     CLLocationCoordinate2D(latitude: 47.001, longitude: -122)]
        func line(owner: UUID) -> ProfileATrialEntry {
            let id = UUID()
            var entry = ProfileATrialEntry(id: "road:" + id.uuidString, kind: .visit, title: "On the road",
                subtitle: "", date: .now, coordinate: trace[1], placeID: nil, thumbnailURL: nil, isPrivate: true)
            entry.recordedRoad = .init(id: id, ownerID: owner, title: "On the road", createdAt: entry.date,
                                       coordinates: trace, videoURL: nil)
            return entry
        }
        let mine = line(owner: me), theirs = line(owner: UUID())
        let rows = [mine, theirs, mine]
        let archive = ProfileATrialMapIndex(entries: rows, roadOwnerID: me)
        let id = try XCTUnwrap(mine.recordedRoad?.id)
        XCTAssertEqual(archive.roads.map(\.id), [id])
        XCTAssertEqual(archive.roadEntries[id]?.id, mine.id)
        XCTAssertTrue(archive.pins.isEmpty)
        let guest = ProfileATrialMapIndex(entries: rows)
        XCTAssertTrue(guest.roads.isEmpty)
        XCTAssertTrue(guest.pins.isEmpty)
    }

    @MainActor
    func testPostGridFillsBothColumnsAcrossDaysAndMonthBoundaries() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        func entry(_ month: Int, _ day: Int) -> ProfileATrialEntry {
            let date = cal.date(from: DateComponents(year: 2026, month: month, day: day))!
            return .init(id: "\(month)-\(day)", kind: .post, title: "", subtitle: "",
                         date: date, coordinate: nil, placeID: nil, thumbnailURL: nil, isPrivate: true)
        }
        let entries = [entry(12, 3), entry(12, 2), entry(12, 1), entry(11, 30), entry(11, 29)]
        XCTAssertEqual(ProfileArchiveLayout.postMonthRanges(entries, calendar: cal), [0..<4, 4..<5])
        XCTAssertEqual(ProfileArchiveLayout.postMonthRanges(Array(entries[2...3]), calendar: cal), [0..<2])
        XCTAssertEqual(ProfileArchiveLayout.postMonthRanges([], calendar: cal), [])
    }

    @MainActor
    func testOwnerMapPrivateBadgeDescribesVisitsNotBookmarksOrAFilteredSubset() throws {
        let place = UUID(), owner = UUID()
        func row(_ kind: ProfileATrialKind, privacy: Bool?, guest: Bool = false) -> ProfileATrialEntry {
            var visit = RatedPOI.CheckIn(userId: owner)
            visit.ownerOnly = privacy
            return .init(id: UUID().uuidString, kind: kind, title: "Gym", subtitle: "", date: .now,
                         coordinate: .init(latitude: 47, longitude: -122), placeID: place.uuidString, thumbnailURL: nil,
                         isPrivate: privacy == true, checkIn: kind == .visit ? visit : nil, isGuestProjection: guest)
        }
        func badge(_ rows: [ProfileATrialEntry], ownerArchiveConfirmsPrivateOnly: Bool = true) throws -> Bool {
            let places: Set<UUID> = ownerArchiveConfirmsPrivateOnly ? [place] : []
            return try XCTUnwrap(ProfileATrialMapIndex(entries: rows, privateOnlyOwnerPlaceIDs: places).pins.first).showsPrivateCheckInBadge
        }
        let mine = row(.visit, privacy: true), saved = row(.saved, privacy: true)
        XCTAssertTrue(try badge([mine, saved]))
        XCTAssertFalse(try badge([saved]))
        XCTAssertFalse(try badge([mine, row(.visit, privacy: false)]))
        XCTAssertFalse(try badge([mine, row(.visit, privacy: nil)]))
        XCTAssertFalse(try badge([row(.visit, privacy: true, guest: true)]))
        XCTAssertFalse(try badge([mine], ownerArchiveConfirmsPrivateOnly: false))
    }

    @MainActor
    func testOwnerPinGlowUsesOnlyTheActualPublishedVisitAndExpiresAfterOneDay() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let place = UUID().uuidString, owner = UUID()
        func row(_ kind: ProfileATrialKind, privateOnly: Bool, visitAt: Date? = nil, guest: Bool = false) -> ProfileATrialEntry {
            .init(id: UUID().uuidString, kind: kind, title: "Cafe", subtitle: "", date: now,
                  coordinate: .init(latitude: 47, longitude: -122), placeID: place, thumbnailURL: nil,
                  isPrivate: privateOnly, checkIn: visitAt.map { .init(userId: owner, createdAt: .distantPast, publishedAt: $0) },
                  isGuestProjection: guest)
        }
        let expired = row(.visit, privateOnly: false, visitAt: now.addingTimeInterval(-StoryReadKeys.freshWindow))
        let saved = row(.saved, privateOnly: true)
        let personal = row(.visit, privateOnly: true, visitAt: now)
        let guest = row(.visit, privateOnly: false, visitAt: now, guest: true)
        let shared = row(.visit, privateOnly: false, visitAt: now.addingTimeInterval(-60))
        func glowing(_ rows: [ProfileATrialEntry], at check: Date? = nil) throws -> Bool {
            let pin = try XCTUnwrap(ProfileATrialMapIndex(entries: rows).pins.first)
            return pin.hasRecentOwnerSharedVisit(asOf: check ?? now)
        }
        XCTAssertFalse(try glowing([saved]))
        XCTAssertFalse(try glowing([expired, personal, saved]))
        XCTAssertFalse(try glowing([guest]))
        XCTAssertTrue(try glowing([shared, expired, personal, saved]))
        XCTAssertFalse(try glowing([shared], at: now.addingTimeInterval(StoryReadKeys.freshWindow)))
    }

    @MainActor
    func testPrivateCompletionSurvivesRelaunchWithoutSharing() async throws {
        let environment = AppEnvironment.bootstrap()
        let domain = "OwnerAutosave." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        environment.mapPostNotebook = MapEditablePostPreviewStore(defaults: defaults, observesConnectivity: false)
        try await assertOwnerAutosave(in: environment)
        let savedID = try XCTUnwrap(environment.mapPostNotebook.selectedID)
        let reopened = AppEnvironment.bootstrap()
        reopened.mapPostNotebook = MapEditablePostPreviewStore(defaults: defaults, observesConnectivity: false)
        let profile = ProfileATrialSource(environment: reopened)
        let saved = try XCTUnwrap(profile.ownerPostGrid.first { $0.post?.id == savedID })
        XCTAssertFalse(saved.isPublishedPost)
        XCTAssertEqual(profile.ownerPostGrid.map(\.date), profile.ownerPostGrid.map(\.date).sorted(by: >),
                       "Relaunching must retain the note in its original chronological position.")
        XCTAssertFalse(profile.guestEntries.contains { $0.post?.id == savedID })
    }

    @MainActor
    func testSharingChangesTheStampAndCountButNotTheOwnerGridPosition() async throws {
        let environment = AppEnvironment.bootstrap()
        let source = ProfileATrialSource(environment: environment)
        let archive = environment.myMapArchive
        let t = Date(timeIntervalSince1970: 1_700_000_000)
        var first = RealPost(id: UUID(), userId: archive.currentUserID,
                             center: .init(latitude: 47, longitude: -122), radiusMeters: 100,
                             message: "Yesterday", attachments: [], likes: [], comments: [],
                             visibility: .publicAll, createdAt: t, expiresAt: .distantFuture)
        let next = RealPost(id: UUID(), userId: archive.currentUserID, center: first.center, radiusMeters: 100,
                            message: "Today", attachments: [], likes: [], comments: [], visibility: .privateOnly,
                            createdAt: t.addingTimeInterval(100), expiresAt: .distantFuture)
        let previousCount = source.publishedPostCount
        archive.saveReel(first, audience: .privateMyMap)
        archive.saveReel(next, audience: .privateMyMap)
        try archive.updateDemoPost(next.id) { $0.visibility = .privateOnly }
        XCTAssertFalse(try XCTUnwrap(source.ownerPostGrid.first { $0.post?.id == first.id }).isPublishedPost,
                       "A requested public audience alone isn't a confirmed publication.")
        XCTAssertEqual(source.publishedPostCount, previousCount)

        first.publishedAt = t.addingTimeInterval(200)
        archive.saveReel(first, audience: .livePublic)
        let ids = Set([first.id, next.id])
        let mine = source.ownerPostGrid.filter { $0.post.map { ids.contains($0.id) } == true }
        XCTAssertEqual(mine.compactMap { $0.post?.id }, [next.id, first.id])
        XCTAssertEqual(mine.map(\.date), [next.createdAt, first.createdAt])
        XCTAssertEqual(mine.map(\.isPublishedPost), [false, true])
        XCTAssertEqual(source.publishedPostCount, previousCount + 1)
        XCTAssertEqual(source.guestEntries.first { $0.post?.id == first.id }?.date, first.publishedAt)
        XCTAssertFalse(source.guestEntries.contains { $0.post?.id == next.id })
    }

    @MainActor
    func testConnectedPrivateTitleAndBodyMatchTheMapEditorInOwnPosts() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let environment = AppEnvironment.connected(to: context.backend)
        environment.mapPostNotebook = context.editor
        let profile = ProfileATrialSource(environment: environment)
        context.editor.openNew(at: .init(latitude: 47.6, longitude: -122.3))
        var draft = try XCTUnwrap(context.editor.selectedRecord)
        draft.placeName = "Trip diary"
        draft.caption = "A long afternoon by the water."
        context.editor.update(draft)
        XCTAssertFalse(profile.ownerPostGrid.contains { $0.post?.id == draft.id })
        try await context.editor.setPostAudience(.privateOnly, id: draft.id, current: .privateOnly, fromProfile: false, in: environment)
        context.editor.close()
        let row = try XCTUnwrap(profile.ownerPostGrid.first { $0.post?.id == draft.id })
        XCTAssertEqual(row.title, "Trip diary")
        XCTAssertEqual(row.post?.message, draft.caption)
        XCTAssertFalse(row.isPublishedPost)
        XCTAssertFalse(profile.guestEntries.contains { $0.post?.id == draft.id })
    }

    @MainActor
    func testHomeCannotMovePublishedContentOrGuestPosition() async throws {
        let context = PrivateEditorContext()
        defer { context.finish() }
        let original = context.fixture.record()
        let published = BackendMemory(id: UUID(), ownerId: original.ownerId, owner: original.owner, kind: "reel",
            visibility: "public", location: original.location, caption: "Shared original", media: [],
            createdAt: original.createdAt, publishedAt: original.createdAt, expiresAt: .distantFuture,
            locationName: "Shared spot", locationId: original.locationId)
        try await context.seed([original, published], projectedPublic: [published])
        let environment = AppEnvironment.connected(to: context.backend)
        environment.mapPostNotebook = context.editor
        let profile = ProfileATrialSource(environment: environment)
        let before = try XCTUnwrap(profile.guestEntries.first { $0.post?.id == published.id }?.post)
        let moved = CLLocationCoordinate2D(latitude: 47.62, longitude: -122.34)
        context.editor.movePost(published.id, to: moved)
        let local = try XCTUnwrap(profile.ownerPostGrid.first { $0.post?.id == published.id })
        let post = try XCTUnwrap(local.post)
        XCTAssertTrue(local.isPublishedPost)
        XCTAssertEqual(local.coordinate?.latitude, before.center.latitude)
        XCTAssertEqual(post.center.longitude, before.center.longitude)
        XCTAssertEqual(post.locationID, before.locationID)
        XCTAssertEqual(post.message, before.message)
        XCTAssertEqual(post.activityDate, before.activityDate)
        XCTAssertFalse(context.editor.openProfilePost(post, environment: environment))
        XCTAssertEqual(profile.guestEntries.first { $0.post?.id == published.id }?.coordinate?.latitude,
                       before.center.latitude, "Local placement must not rewrite what a friend sees.")
    }

    @MainActor
    func testConnectedOwnerFinishesPrivateBeforeSyncAcknowledgement() async throws {
        let context = PrivateEditorContext()
        defer { context.fixture.releaseHeld(); context.finish() }
        context.fixture.holdNext = true
        let environment = AppEnvironment.connected(to: context.backend)
        environment.mapPostNotebook = context.editor
        try await assertOwnerAutosave(in: environment)
        XCTAssertTrue(context.fixture.records.isEmpty, "No server acknowledgement should be necessary.")
    }

    @MainActor
    private func assertOwnerAutosave(in environment: AppEnvironment) async throws {
        let notebook = environment.mapPostNotebook
        let profile = ProfileATrialSource(environment: environment)
        notebook.openNew(at: .init(latitude: 47, longitude: -122))
        var record = try XCTUnwrap(notebook.selectedRecord)
        let id = record.id
        XCTAssertFalse(profile.entries.contains { $0.post?.id == id })
        record.caption = "My private text-only note"
        notebook.update(record)
        notebook.commitPendingEdits()
        XCTAssertFalse(profile.entries.contains { $0.post?.id == id })
        XCTAssertTrue(notebook.mapObservation.snapshot.recordIDs.contains(id))
        try await notebook.setPostAudience(.privateOnly, id: id, current: .privateOnly, fromProfile: false, in: environment)
        let rows = profile.entries.filter { $0.post?.id == id }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.title, record.caption)
        XCTAssertEqual(rows.first?.isPrivate, true)
        XCTAssertEqual(notebook.selectedID, id)
        XCTAssertFalse(notebook.mapObservation.snapshot.recordIDs.contains(id))
        XCTAssertFalse(profile.guestEntries.contains { $0.post?.id == id })
    }

    @MainActor
    func testOwnerGridReadsCommittedNotebookByIDWithoutChangingPublishedOrGuestRows() async throws {
        let environment = AppEnvironment.bootstrap()
        let domain = "ProfileAGuestProjectionTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let notebook = MapEditablePostPreviewStore(defaults: defaults, observesConnectivity: false)
        environment.mapPostNotebook = notebook
        let archive = environment.myMapArchive
        let privateID = UUID()
        let base = RealPost(id: privateID, userId: archive.currentUserID,
                            center: .init(latitude: 47, longitude: -122), radiusMeters: 100, message: "Before",
                            attachments: [], likes: [], comments: [], visibility: .privateOnly,
                            createdAt: .now, expiresAt: .distantFuture, locationName: "Test place", locationID: UUID())
        archive.saveReel(base, audience: .privateMyMap)
        let published = RealPost(id: UUID(), userId: archive.currentUserID,
                                 center: base.center, radiusMeters: 100, message: "Already published",
                                 attachments: [], likes: [], comments: [], visibility: .publicAll,
                                 createdAt: .now, expiresAt: .distantFuture, locationName: "Shared place", locationID: UUID())
        archive.saveReel(published, audience: .livePublic)
        let source = ProfileATrialSource(environment: environment)
        let guestIDs = Set(source.guestEntries.map(\.id))
        XCTAssertTrue(notebook.openProfilePost(base, environment: environment))
        var edit = try XCTUnwrap(notebook.selectedRecord)
        edit.title = "Owner title"
        edit.caption = "Owner caption"
        edit.photos = [.init(url: URL(fileURLWithPath: "/tmp/mapflick-owner-preview.jpg"))]
        notebook.update(edit)
        try await notebook.setPostAudience(.privateOnly, id: privateID, current: .privateOnly, fromProfile: false, in: environment)
        notebook.close()
        let rows = source.entries.filter { $0.post?.id == privateID }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.title, edit.title)
        let reader = try XCTUnwrap(rows.first?.post)
        XCTAssertEqual(reader.message, "Owner title\nOwner caption", "The read card includes the separately authored title once.")
        XCTAssertEqual(rows.first?.thumbnailURL, edit.photos.first?.url)
        XCTAssertEqual(rows.first?.date, base.activityDate)
        XCTAssertTrue(notebook.openProfilePost(reader, environment: environment))
        XCTAssertEqual(notebook.selectedRecord?.title, "Owner title")
        XCTAssertEqual(notebook.selectedRecord?.caption, "Owner caption", "Opening the reader for editing must not write its title into the body.")
        notebook.close()

        notebook.openNew(at: base.center)
        var offline = try XCTUnwrap(notebook.selectedRecord)
        XCTAssertFalse(source.entries.contains { $0.post?.id == offline.id }, "An empty editor isn't a Post.")
        offline.caption = "Only on this device"
        notebook.update(offline)
        notebook.close()
        XCTAssertFalse(source.entries.contains { $0.post?.id == offline.id })
        XCTAssertTrue(notebook.mapObservation.snapshot.recordIDs.contains(offline.id))
        XCTAssertFalse(archive.privateReels.contains { $0.id == offline.id })

        let group = try XCTUnwrap(MapTalkPostLocationLibrary(ownPosts: [published], visitedPlaces: [],
                                                            currentUserID: archive.currentUserID).choices.first)
        XCTAssertNotNil(notebook.importHistory(group))
        var copy = try XCTUnwrap(notebook.records.first { $0.id == published.id })
        copy.caption = "Do not replace a published original"
        notebook.update(copy)
        notebook.commitPendingEdits()
        let sharedRows = source.entries.filter { $0.post?.id == published.id }
        XCTAssertEqual(sharedRows.count, 1)
        XCTAssertEqual(sharedRows.first?.post?.message, published.message)
        XCTAssertNotEqual(source.guestEntries.first(where: { $0.post?.id == published.id })?.post?.message, copy.caption)
        XCTAssertEqual(Set(source.guestEntries.map(\.id)), guestIDs)
        XCTAssertTrue(notebook.deleteNotebookEntry(privateID))
        XCTAssertFalse(source.entries.contains { $0.post?.id == privateID })
        XCTAssertTrue(archive.privateReels.contains { $0.id == privateID })
    }

    @MainActor
    func testPrivateCheckInsNeverReachGuestPinsOrCityBadges() async throws {
        let environment = AppEnvironment.bootstrap()
        let source = ProfileATrialSource(environment: environment)
        let ownerMap = ProfileATrialMapIndex(entries: source.entries)
        let guestMap = ProfileATrialMapIndex(entries: source.guestEntries)
        let privateVisit = "visit:00000000-0000-0000-0000-000000009202"
        XCTAssertNotNil(ownerMap.pin(for: privateVisit))
        XCTAssertNil(guestMap.pin(for: privateVisit))
        XCTAssertFalse(source.guestEntries.contains { $0.kind == .saved || $0.isPrivate })

        let profile = PreviewData.chengsiPublishedProfile
        let places = PreviewData.profileRatedPOIs(for: profile.user, customPOIs: profile.pois)
        let shared = places.flatMap { $0.checkIns }.filter { $0.userId == profile.user.id }
        XCTAssertFalse(shared.isEmpty)
        XCTAssertEqual(Set(source.guestEntries.compactMap { $0.checkIn?.id }), Set(shared.map(\.id)))
        let cities = Set(places.filter { place in place.checkIns.contains { $0.userId == profile.user.id } }
            .compactMap { PreviewData.locationLabel(for: $0.poi.id) }.compactMap { UserMapCity.city(from: $0) })
        XCTAssertEqual(source.featuredGuestCities, ["Bangkok", "Los Angeles"])
        XCTAssertTrue(Set(source.featuredGuestCities).isSubset(of: cities))

        // A subsequent private check-in at an already shared place must not
        // turn into another visible visit or replace the public card's content.
        let sharedEntry = try XCTUnwrap(source.guestEntries.first { $0.kind == .visit })
        var place = try XCTUnwrap(environment.myMapArchive.privateSnapshots.value.pois
            .first { $0.poi.id == sharedEntry.poi?.poi.id })
        let added = RatedPOI.CheckIn(userId: profile.user.id, comment: "private fixture")
        place.checkIns.append(added)
        environment.myMapArchive.savePOI(place, publicVersion:nil, audience:.privateMyMap)
        XCTAssertTrue(source.entries.contains { $0.checkIn?.id == added.id })
        XCTAssertEqual(source.entries.first { $0.checkIn?.id == added.id }?.checkIn?.ownerOnly, true)
        XCTAssertEqual(source.entries.first { $0.id == sharedEntry.id }?.checkIn?.ownerOnly, false)
        XCTAssertEqual(sharedEntry.checkIn?.ownerOnly, false)
        XCTAssertFalse(source.guestEntries.contains { $0.checkIn?.id == added.id })
        XCTAssertTrue(source.guestEntries.contains { $0.id == sharedEntry.id })
    }
}
#endif
