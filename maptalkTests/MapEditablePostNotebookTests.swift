#if DEBUG && targetEnvironment(simulator)
import Combine
import CoreLocation
import Foundation
import PhotosUI
import SwiftUI
import Testing
@testable import maptalk

@MainActor
struct MapEditablePostNotebookTests {
    private let account = UUID()
    private let point = CLLocationCoordinate2D(latitude: 47.61, longitude: -122.33)

    @Test
    func editingAloneDoesNotPreventNativeDismissal() {
        #expect(!PostExit.free.preventsDismissal)
        #expect(!PostExit.editing.preventsDismissal)
        #expect(PostExit.unsaved(UUID()).preventsDismissal)
        #expect(PostExit.blocked.preventsDismissal)
    }

    @Test
    func privatePhotoViewerRetainsPageIdentityAcrossSyncButDoesNotRetainDeletedPhotos() throws {
        let local = URL(fileURLWithPath: "/tmp/retained-photo.jpg")
        let first = MapEditablePostPhoto(url: local)
        let other = MapEditablePostPhoto(url: URL(string: "mapflick-media://other")!)
        var post = legacyRecord(UUID(), time: 1, caption: "Two photos")
        post.photos = [first, other]
        let viewing = try #require(MapNotebookPhotoSession(record: post, opening: other.id))

        let hydrated = URL(fileURLWithPath: "/tmp/hydrated-other.jpg")
        post.photos = [.init(id: other.id, url: hydrated), .init(id: UUID(), url: local)]
        let pages = viewing.pages(in: post)
        #expect(pages.map(\.id) == [first.id, other.id])
        #expect(pages.map(\.url) == [local, hydrated])
        #expect(viewing.opening == other.id)
        var movedAway = post
        movedAway.id = UUID()
        #expect(viewing.pages(in: movedAway).isEmpty)
        movedAway = post
        movedAway.audience = .publicAll
        #expect(viewing.pages(in: movedAway).isEmpty)
        post.photos.removeLast()
        #expect(viewing.pages(in: post).isEmpty)
        #expect(viewing.pages(in: nil).isEmpty)
    }

    @Test(arguments: [false, true])
    func privateReaderScrollsOnlyExpandedOverflow(longPost: Bool) async throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var note = try #require(store.selectedRecord)
        note.title = "Private note"
        note.caption = String(repeating: "A quiet afternoon.\n", count: longPost ? 60 : 1)
        let photo = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: photo) }
        try UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }.write(to: photo)
        note.photos = [.init(url: photo)]
        store.update(note)
        _ = try #require(store.openSampleSibling())
        var sibling = try #require(store.selectedRecord)
        sibling.caption = "Another saved Post"
        store.update(sibling)
        store.select(note.id)

        func card(expanded: Bool) -> some View {
            PostSheet(detent: .constant(expanded ? .large : .fraction(ProfileCardPagingLayout.postFraction))) { sheet in
                MapEditablePostCard(store: store, sheet: sheet, onClose: {})
                    .appEnvironment(.detachedReaderPreview)
            }
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 405))
        let host = UIHostingController(rootView: card(expanded: false))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        for expanded in [false, true, false] {
            window.frame.size.height = expanded ? 760 : 405
            host.rootView = card(expanded: expanded)
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(180))
            host.view.layoutIfNeeded()
            // Inspect the currently visible Post, not its sibling or the handoff probe.
            let scrolls = descendants(host.view).compactMap { $0 as? UIScrollView }
            let horizontal = try #require(scrolls.first { $0.contentSize.width > $0.bounds.width * 1.5 && $0.bounds.width > 300 })
            let page = try #require(scrolls.first { scroll in
                scroll !== horizontal && scroll.isDescendant(of: horizontal) &&
                    abs(scroll.bounds.width - horizontal.bounds.width) < 2 &&
                    scroll.convert(scroll.bounds, to: host.view).contains(CGPoint(x: host.view.bounds.midX, y: host.view.bounds.midY))
            })
            #expect(horizontal.isScrollEnabled)
            let overflows = page.contentSize.height + page.adjustedContentInset.top
                + page.adjustedContentInset.bottom > page.bounds.height + 1
            #expect(overflows == (longPost && expanded))
            #expect(page.isScrollEnabled == (longPost && expanded))
            #expect(store.selectedID == note.id)
        }
    }

    @Test
    func openingAPrivateProfilePostPreservesSamePlaceIdentityLocalEditsAndDeletion() throws {
        let environment = AppEnvironment.bootstrap()
        let owner = environment.currentUser.id
        let fixture = NotebookFixture(owner)
        defer { fixture.clean() }
        let location = UUID()
        func post(_ time: TimeInterval, _ caption: String) -> RealPost {
            legacyRecord(location, time: time, caption: caption).mapPost(ownerID: owner)
        }
        let selected = post(1, "Older private entry"), latest = post(2, "Latest private entry")
        var published = post(3, "Published at the same place")
        published.visibility = .publicAll
        let rows = [published, latest, selected]
        environment.myMapArchive.replaceServerRecords(pois: [], reels: rows)

        let history = MapTalkPostLocationLibrary(ownPosts: rows.filter { $0.visibility == .privateOnly },
                                                visitedPlaces: [], currentUserID: owner)
        let choice = try #require(history.choices.first)
        #expect(fixture.store.importHistory(choice) != nil)
        fixture.store.select(selected.id)
        var edited = try #require(fixture.store.selectedRecord)
        #expect(edited.id == selected.id && edited.locationID == location)
        #expect(Set(fixture.store.recordsAtSelectedPlace.map(\.id)) == [selected.id, latest.id])
        edited.caption = "A local edit"
        fixture.store.update(edited)
        fixture.store.close()
        let reopened = fixture.reopen()
        reopened.select(selected.id)
        #expect(reopened.selectedRecord?.caption == edited.caption)
        reopened.select(published.id)
        #expect(reopened.selectedID == selected.id)
        #expect(reopened.deleteNotebookEntry(selected.id))
        _ = reopened.importHistory(choice)
        reopened.select(selected.id)
        #expect(reopened.selectedID != selected.id)
        #expect(!reopened.records.contains { $0.id == selected.id })
    }

    @Test
    func singleAndGroupedPinsStayTheSameSize() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var note = try #require(store.selectedRecord)
        note.title = "A long notebook title that shouldn't widen a map pin"
        store.update(note)
        let marker = UIHostingController(rootView: PostPlaceMapMarker(
            post: note.mapPost(ownerID: account), count: 1, isSelected: true))
        let group = UIHostingController(rootView: PostPlaceMapMarker(
            post: note.mapPost(ownerID: account), count: 2, isSelected: false))
        let roomy = CGSize(width: 360, height: 240)
        #expect(marker.sizeThatFits(in: roomy) == PostPlaceMapMarker.markerSize)
        #expect(group.sizeThatFits(in: roomy) == PostPlaceMapMarker.markerSize)
    }

    @Test
    func optionalIndependentTitlesAndLastWriteSurviveBrowsingAndRelaunch() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var first = try #require(store.selectedRecord)
        first.placeName = "Original archive place"
        first.title = "First visit"
        store.update(first)
        #expect(store.isNotebookEntry(first.id))
        let secondID = try #require(store.openSampleSibling())
        var second = try #require(store.selectedRecord)
        #expect(second.id == secondID && second.title == nil)
        second.caption = "Text without a title"
        store.update(second)
        _ = try #require(store.openSampleSibling())
        var third = try #require(store.selectedRecord)
        third.photos = [.init(url: URL(string: "https://example.invalid/demo.jpg")!)]
        store.update(third)
        store.select(first.id)
        first.title = "Edited first visit"
        store.update(first)
        store.select(second.id)
        store.update(second) // No-op binding change is not a write.
        store.close()
        let reopened = fixture.reopen()
        reopened.select(first.id)
        #expect(reopened.selectedID == first.id)
        #expect(reopened.selectedRecord?.title == "Edited first visit")
        #expect(reopened.records.allSatisfy { $0.placeName == "Original archive place" })
        #expect(reopened.records.first { $0.id == secondID }?.title == nil)
        #expect(reopened.records.first { $0.id == secondID }?.caption == second.caption)
        #expect(reopened.records.first { $0.id == third.id }?.photos == third.photos)
        #expect(reopened.records.first { $0.id == first.id }?.createdAt == first.createdAt)
    }

    @Test
    func emptyOrWhitespacePinsNeverPersist() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        let emptyID = try #require(store.selectedID)
        #expect(!store.isNotebookEntry(emptyID))
        #expect(store.recordsAtSelectedPlace.map(\.id) == [emptyID])
        store.close()
        #expect(fixture.reopen().records.isEmpty)
        store.openNew(at: point)
        var first = try #require(store.selectedRecord)
        first.title = "Title only"
        store.update(first)
        _ = try #require(store.openSampleSibling())
        var next = try #require(store.selectedRecord)
        next.caption = "Second"
        store.update(next)
        store.openNew(at: point)
        let thirdID = try #require(store.selectedID)
        #expect(store.selectedID == thirdID && thirdID != next.id)
        var blank = try #require(store.selectedRecord)
        blank.title = "  "
        blank.caption = "\n"
        store.update(blank)
        #expect(!store.isNotebookEntry(thirdID))
        store.close()
        let again = fixture.reopen()
        #expect(Set(again.records.map(\.id)) == [first.id, next.id])
        again.select(first.id)
        #expect(again.selectedID == first.id)
    }

    @Test
    func pagingStopsAtNewestAndReopensTheTappedPost() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var older = try #require(store.selectedRecord)
        older.caption = "First"
        store.update(older)
        _ = try #require(store.openSampleSibling())
        var newer = try #require(store.selectedRecord)
        newer.title = "Second"
        store.update(newer)
        store.select(older.id)
        older.title = "Continued the first"
        store.update(older)
        store.select(newer.id)
        store.commitPendingEdits()
        #expect(!store.selectNeighbor(in: store.recordsAtSelectedPlace, offset: -1))
        #expect(store.selectedID == newer.id)
        #expect(store.recordsAtSelectedPlace.map(\.id) == [newer.id, older.id])
        #expect(store.isNotebookEntry(newer))
        #expect(store.mapObservation.snapshot.recordIDs == [older.id, newer.id])
        #expect(store.mapObservation.snapshot.selectedID == newer.id)
        #expect(fixture.reopen().records.count == 2)
        store.close()
        let next = fixture.reopen()
        next.select(newer.id)
        #expect(next.selectedID == newer.id && next.records.count == 2)
    }

    @Test
    func clearingAnExistingEntryIsNotASilentDeletion() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var entry = try #require(store.selectedRecord)
        entry.title = "Title-only note"
        store.update(entry)
        store.close()
        let reopened = fixture.reopen()
        reopened.select(entry.id)
        entry.title = nil
        reopened.update(entry)
        reopened.close()
        let cleared = fixture.reopen()
        #expect(cleared.records.count == 1)
        #expect(cleared.isNotebookEntry(entry.id))
        #expect(cleared.deleteNotebookEntry(entry.id))
        #expect(fixture.reopen().records.isEmpty)
    }

    @Test
    func legacyHistoryHasNoFictitiousTitleAndDeletedCopiesCannotReappear() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        let place = UUID()
        let older = legacyRecord(place, time: 1, caption: "Old")
        let recent = legacyRecord(place, time: 2, caption: "Recent")
        let empty = legacyRecord(place, time: 3, caption: "")
        let source = [older, recent, empty].map { $0.mapPost(ownerID: account) }
        let history = MapTalkPostLocationChoice(id: "demo-place",
            selection: .init(coordinate: point, title: "History", locationID: place),
            distanceMeters: 0, category: nil, previousPosts: source)
        #expect(!String(decoding: try JSONEncoder().encode(recent), as: UTF8.self).contains("\"title\""))
        let imported = try #require(store.importHistory(history))
        #expect(imported == empty.id)
        store.select(recent.id)
        #expect(store.selectedID == recent.id && store.selectedRecord?.title == nil)
        #expect(store.deleteNotebookEntry(recent.id))
        #expect(store.selectedID == older.id)
        #expect(store.deleteNotebookEntry(empty.id))
        #expect(store.selectedID == older.id)
        #expect(store.deleteNotebookEntry(older.id))
        #expect(store.selectedID == nil && store.records.isEmpty)
        let reopened = fixture.reopen()
        #expect(reopened.mapObservation.snapshot.suppressedNotebookSourceIDs == Set(source.map(\.id)))
        #expect(reopened.importHistory(history) == nil)
        #expect(reopened.records.isEmpty && history.previousPosts.count == 3)
        #expect(!reopened.deleteNotebookEntry(recent.id))
        reopened.configure(accountID: UUID())
        #expect(!reopened.isDeletedNotebookEntry(recent.id))
        #expect(reopened.mapObservation.snapshot.suppressedNotebookSourceIDs.isEmpty)
    }

    @Test
    func firstRunSeedDoesNotResurrectAfterExplicitDelete() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        fixture.store.seedDemoIfNeeded(at: point, name: "Demo")
        let seeded = try #require(fixture.store.selectedID)
        #expect(fixture.store.deleteNotebookEntry(seeded))
        let again = fixture.reopen()
        again.seedDemoIfNeeded(at: point, name: "Demo")
        #expect(again.records.isEmpty && again.selectedID == nil)
    }

    @Test
    func eachMarkerUsesItsOwnPostsMedia() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        let group = UUID()
        var older = legacyRecord(group, time: 1, caption: "Older")
        var first = legacyRecord(group, time: 2, caption: "First tile")
        let photos = Array(MapPostStore.samplePhotos.prefix(3))
        older.photos = [photos[2]]
        first.photos = Array(photos.prefix(2))
        _ = try #require(store.importHistory(.init(id: "cover", selection:
            .init(coordinate: point, title: "Notebook", locationID: group),
            distanceMeters: 0, category: nil, previousPosts: [older, first].map { $0.mapPost(ownerID: account) })))
        store.select(older.id)
        #expect(store.mapObservation.snapshot.selectedID == older.id)
        let front = try #require(store.mapObservation.snapshot.records.first { $0.id == first.id })
        let original = front.mapPost(ownerID: account)
        #expect(PostMediaCover(attachments: original.attachments, side: 40, firstOnly: true).attachments.map(\.id) == [photos[0].id])
        #expect(PostMediaCover(attachments: original.attachments, side: 40).attachments.count == 2)

        var textOnly = front
        textOnly.photos = []
        store.update(textOnly)
        let textFront = try #require(store.mapObservation.snapshot.records.first { $0.id == first.id })
        #expect(textFront.id == first.id && textFront.photos.isEmpty)
        #expect(store.deleteNotebookEntry(first.id))
        #expect(store.mapObservation.snapshot.records.first?.id == older.id)
    }

    @Test
    func samePlaceRecordsSurviveReopenAndStayAccountScoped() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        let group = UUID()
        let members = (0..<12).map { legacyRecord(group, time: TimeInterval($0 + 1), caption: "Entry \($0)") }
        let sources = members.map { $0.mapPost(ownerID: account) }
        let history = MapTalkPostLocationChoice(id: "demo-group", selection:
            .init(coordinate: point, title: "Legacy label", locationID: group),
            distanceMeters: 0, category: nil, previousPosts: sources)
        _ = try #require(store.importHistory(history))
        store.openNew(at: point)
        store.select(members[11].id)
        #expect(store.mapObservation.snapshot.recordIDs == Set(members.map(\.id)))
        let draft = try #require(store.openSampleSibling())
        #expect(store.selectedRecord?.locationID == group)
        var saved = try #require(store.selectedRecord)
        saved.title = "Personal entry"
        store.update(saved)
        store.close()
        let restored = fixture.reopen()
        #expect(restored.mapObservation.snapshot.records.count == 13)
        #expect(restored.records.first { $0.id == draft }?.title == "Personal entry")
        #expect(restored.records.allSatisfy { $0.placeName == "Legacy place" })
        restored.configure(accountID: UUID())
        #expect(restored.mapObservation.snapshot.records.isEmpty)
        restored.select(members[11].id)
        #expect(restored.selectedID == nil)
    }

    @Test
    func coincidentPinsStaySeparateAndLiftingOnePostKeepsTitles() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var first = try #require(store.selectedRecord)
        first.title = "In the morning"
        store.update(first)
        _ = try #require(store.openSampleSibling())
        var second = try #require(store.selectedRecord)
        second.title = "After dark"
        store.update(second)
        store.openNew(at: .init(latitude: 47.62, longitude: -122.34))
        var other = try #require(store.selectedRecord)
        other.caption = "A different day"
        store.update(other)
        store.movePost(first.id, to: other.coordinate)
        #expect(store.mapObservation.snapshot.recordIDs == [first.id, second.id, other.id])
        #expect(store.records.first { $0.id == second.id }?.locationID == second.locationID)
        #expect(store.records.first { $0.id == second.id }?.latitude == point.latitude)
        #expect(store.records.first { $0.id == second.id }?.title == second.title)
        #expect(store.records.first { $0.id == first.id }?.title == first.title)
        #expect(store.records.first { $0.id == other.id }?.title == nil)
    }

    @Test
    func selectionStaysOnTheTappedPostThroughSplit() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var left = try #require(store.selectedRecord)
        left.caption = "First written"
        store.update(left)
        _ = try #require(store.openSampleSibling())
        var right = try #require(store.selectedRecord)
        right.caption = "Second written"
        store.update(right)
        store.select(left.id)
        left.title = "Last actual write"
        store.update(left)
        store.select(right.id)
        #expect(store.selectedID == right.id)
        store.movePost(left.id, to: .init(latitude: 47.62, longitude: -122.34))
        #expect(store.selectedID == right.id)
        store.select(left.id)
        #expect(store.selectedID == left.id && store.selectedRecord?.title == left.title)
    }

    @Test
    func slowPickerCompletionDoesNotStealTheLaterAuthorsBookmark() {
        let first = UUID(), second = UUID(), third = UUID()
        var writes = MapNotebookWriteHistory(ids: [first])
        let slow = writes.reserveIntent()
        #expect(writes.ids == [first]) // A failed or abandoned picker is never a write.
        let fast = writes.reserveIntent()
        writes.recordWrite(second, intent: fast)
        writes.recordWrite(first)
        writes.recordWrite(third, intent: slow)
        #expect(writes.ids == [first, second, third])
        writes.recordWrite(second, intent: slow)
        #expect(writes.ids == [first, second, third])
        writes.forget(first)
        #expect(writes.ids == [second, third])
    }

    @Test
    func importTargetCannotBeDeletedButExplicitSiblingDeletionKeepsItAlive() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var entry = try #require(store.selectedRecord)
        entry.caption = "Existing"
        store.update(entry)
        let target = try #require(store.openSampleSibling())
        store.importMedia([.init(itemIdentifier: UUID().uuidString)], recordID: target)
        #expect(store.importingRecordIDs.contains(target))
        #expect(!store.deleteNotebookEntry(target))
        store.select(entry.id)
        #expect(store.deleteNotebookEntry(entry.id))
        #expect(store.selectedID == target && store.records.contains { $0.id == target })
        #expect(fixture.reopen().records.isEmpty)
        // Cancel before yielding the main actor so no Photos lookup runs.
        store.configure(accountID: UUID())
        #expect(store.importingRecordIDs.isEmpty)
    }

    @Test
    func notebookMarkerUpdatesAtCommitNotOnEveryKeystroke() throws {
        let fixture = NotebookFixture(account)
        defer { fixture.clean() }
        let store = fixture.store
        store.openNew(at: point)
        var entry = try #require(store.selectedRecord)
        var changes = 0
        let observation = store.mapObservation.$snapshot.dropFirst().sink { _ in changes += 1 }
        defer { observation.cancel() }
        for text in ["A", "A title"] { entry.title = text; store.update(entry) }
        #expect(changes == 0)
        store.commitPendingEdits()
        #expect(store.mapObservation.snapshot.records.first?.title == "A title")
        let afterCommit = changes
        entry.caption = "New text"
        store.update(entry)
        #expect(changes == afterCommit)
        store.close()
        #expect(store.mapObservation.snapshot.records.first?.caption == "New text")
    }

    @Test
    func realTitleIsLocalFirstWithoutGrantingDemoNotebookCommands() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let backend = BackendStore(user: .init(id: account, handle: "isolated", avatarURL: nil),
            api: .init(baseURL: URL(string: "https://notebook-tests.invalid")!),
            storageDirectory: directory.appendingPathComponent("backend"), automaticallySync: false, observesConnectivity: false)
        let store = MapPostStore(privateStorageContainer: directory, observesConnectivity: false)
        #expect(!store.supportsNotebookEditing)
        store.configure(backend: backend)
        #expect(!store.supportsNotebookEditing)
        store.openNew(at: point)
        var entry = try #require(store.selectedRecord)
        entry.title = "A private title while offline"
        store.update(entry)
        #expect(store.selectedRecord?.title == entry.title && store.selectedRecord?.placeName.isEmpty == true)
        #expect(!store.deleteNotebookEntry(entry.id))
        #expect(store.recordsAtSelectedPlace.map(\.id) == [entry.id])
        store.close()
        #expect(store.records.count == 1 && store.records[0].title == entry.title)
        store.configure(accountID: UUID()) // Cancel any asynchronous transport before cleanup.
    }

    private func legacyRecord(_ location: UUID, time: TimeInterval, caption: String) -> MapEditablePostRecord {
        .init(id: UUID(), locationID: location, latitude: point.latitude, longitude: point.longitude,
            placeName: "Legacy place", caption: caption, photos: [], audience: .privateOnly,
            createdAt: Date(timeIntervalSince1970: time))
    }
}

@MainActor
private struct NotebookFixture {
    let suite = "MapEditablePostNotebookTests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let store: MapPostStore
    let account: UUID

    init(_ account: UUID) {
        self.account = account
        defaults = UserDefaults(suiteName: suite)!
        store = MapPostStore(defaults: defaults)
        store.configure(accountID: account)
    }

    func reopen() -> MapPostStore {
        let new = MapPostStore(defaults: defaults)
        new.configure(accountID: account)
        return new
    }

    func clean() { defaults.removePersistentDomain(forName: suite) }
}
#endif
