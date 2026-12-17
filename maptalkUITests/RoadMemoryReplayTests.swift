import XCTest

@MainActor
final class RoadMemoryReplayTests: XCTestCase {
    private let id = "86AC2E66-562B-4E11-8B49-000000000001"

    func testPersonStorySwipesIntoAndOutOfRecordedRoad() {
        continueAfterFailure = false
        let app = launchDemo()
        let rail = element("maptalk.friend-story.rail", app)
        XCTAssertTrue(rail.waitForExistence(timeout: 10))
        let aurora = app.buttons["friend-story.author.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEE2"]
        for _ in 0..<15 {
            if aurora.isHittable { break }
            rail.swipeLeft()
        }
        XCTAssertTrue(aurora.isHittable)
        aurora.tap()

        let progress = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "friend-story.page.")
        ).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        // The demo road is recent. Jump to this person's most recent stop,
        // then use actual horizontal swipes, rather than opening a direct route.
        progress.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        let roadPage = "friend-story.page.poi:\(id):\(id)"
        for _ in 0..<12 {
            if progress.identifier == roadPage { break }
            swipe(next: false, app: app, progress: progress)
        }
        XCTAssertEqual(progress.identifier, roadPage)

        // Even when the last stop is the road itself, verify real swipe entry.
        swipe(next: false, app: app, progress: progress)
        let ordinaryPage = progress.identifier
        XCTAssertNotEqual(ordinaryPage, roadPage)
        swipe(next: true, app: app, progress: progress)
        XCTAssertEqual(progress.identifier, roadPage)
        XCTAssertEqual(progress.value as? String, "aurora.wave")
        let card = element("friend-story.card", app)
        XCTAssertTrue(card.staticTexts["On the road"].waitForExistence(timeout: 3))
        XCTAssertTrue(card.buttons["Like photo or video"].isHittable)
        XCTAssertTrue(card.buttons["Message aurora.wave"].isHittable)
        XCTAssertFalse(card.buttons["place.directions"].exists)
        XCTAssertFalse(card.buttons.matching(
            NSPredicate(format: "label IN %@", ["Save place", "Unsave place"])
        ).firstMatch.exists)
        let authorBar = element("friend-story.navigation", app)
        XCTAssertTrue(authorBar.exists)
        XCTAssertFalse(authorBar.descendants(matching: .any)["friend-story.visit-count"].firstMatch.exists)
        let movie = element("road-memory.playing." + id, app)
        XCTAssertTrue(movie.waitForExistence(timeout: 4))
        XCTAssertFalse(element("road-memory.line." + id, app).exists)
        assertPlaying(movie, description: "The actual AVPlayer advances on this person's selected road")
        XCTAssertFalse(element("road-memory.highlight." + id, app).exists,
                       "Selecting a road highlights the whole stretch, not a moving position dot")
        XCTAssertFalse(element("road-memory.card", app).exists, "This is the existing story, not a second player")
        swipe(next: false, app: app, progress: progress)
        XCTAssertEqual(progress.identifier, ordinaryPage)
        expectAbsent(movie)
    }

    func testTappingBareRoadLinePlaysTheSeededClipAndRemainsReplayableAfterClose() throws {
        continueAfterFailure = false
        let app = launchDemo()
        let oldStartMarker = element("road-memory.line." + id, app)
        XCTAssertFalse(oldStartMarker.exists)
        try tapLine(in: app)
        let card = element("friend-story.card", app)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.value as? String, "Compact")
        XCTAssertTrue(card.staticTexts["On the road"].waitForExistence(timeout: 3))
        XCTAssertTrue(card.buttons["Like photo or video"].isHittable)
        XCTAssertTrue(card.buttons["Message aurora.wave"].isHittable)
        XCTAssertFalse(card.buttons["place.directions"].exists)
        XCTAssertFalse(element("road-memory.card", app).exists, "Do not stack a second video card on the map")
        let movie = element("road-memory.playing." + id, app)
        XCTAssertTrue(movie.waitForExistence(timeout: 4))
        XCTAssertFalse(oldStartMarker.exists)
        assertPlaying(movie, description: "A tap directly on the road plays the clip, not a static cover")
        XCTAssertFalse(element("road-memory.highlight." + id, app).exists)
        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(grabber.waitForExistence(timeout: 4))
        grabber.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.98)),
            withVelocity: .fast, thenHoldForDuration: 0)
        expectAbsent(card)
        expectAbsent(movie)
        XCTAssertFalse(oldStartMarker.exists)
        try tapLine(in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 5), "Closing playback leaves the same line tappable")
        XCTAssertTrue(movie.waitForExistence(timeout: 4), "Reopen the exact road, not another feed item")
    }

    /// The test-only probe reports geometry. Tap the screen itself so only
    /// the real map gesture can open playback (never activate an annotation).
    private func tapLine(in app: XCUIApplication) throws {
        let probe = element("road-memory.probe." + id, app)
        XCTAssertTrue(probe.waitForExistence(timeout: 10))
        var lastCenter: CGPoint?
        var point: CGPoint?
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard probe.exists else { lastCenter = nil; return false }
            let frame = probe.frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard !frame.isEmpty, app.frame.contains(center) else { lastCenter = nil; return false }
            defer { lastCenter = center }
            guard let previous = lastCenter, abs(center.x - previous.x) < 1,
                  abs(center.y - previous.y) < 1 else { return false }
            point = center
            return true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        let hit = try XCTUnwrap(point)
        let origin = app.frame.origin
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: hit.x - origin.x, dy: hit.y - origin.y)).tap()
    }

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--road-memory-demo", "--road-memory-uitest", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func swipe(next: Bool, app: XCUIApplication, progress: XCUIElement) {
        let previous = progress.identifier
        let card = element("friend-story.card", app)
        card.coordinate(withNormalizedOffset: CGVector(dx: next ? 0.82 : 0.18, dy: 0.5))
            .press(forDuration: 0.06, thenDragTo:
                card.coordinate(withNormalizedOffset: CGVector(dx: next ? 0.18 : 0.82, dy: 0.5)))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "identifier != %@", previous), object: progress)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 4), .completed)
    }

    private func expectAbsent(_ element: XCUIElement) {
        let absent = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [absent], timeout: 4), .completed)
    }

    private func assertPlaying(_ element: XCUIElement, description: String) {
        let first = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ENDSWITH %@", "%"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [first], timeout: 4), .completed, description)
        let value = element.value as? String ?? ""
        let next = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value ENDSWITH %@ AND value != %@", "%", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 7), .completed, description)
    }
}
