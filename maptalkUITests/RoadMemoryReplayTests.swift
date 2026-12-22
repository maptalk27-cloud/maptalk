import XCTest

@MainActor
final class RoadMemoryReplayTests: XCTestCase {
    private let id = "86AC2E66-562B-4E11-8B49-000000000001"

    func testVisitsReplayWhenSwipingBackToRoad() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--road-memory-demo", "--road-memory-uitest",
                               "--profile-b-trial", "--road-visit-replay", "-AppleLanguages", "(en)"]
        app.launch()
        let visits = app.buttons["profile-c.tab.visit"]
        XCTAssertTrue(visits.waitForExistence(timeout: 10))
        visits.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.road:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        let movie = element("road-memory.playing." + row.identifier.components(separatedBy: ":").last!, app)
        row.tap()
        XCTAssertTrue(movie.waitForExistence(timeout: 6))
        assertPlaying(movie, description: "Visits opens the selected video")
        let left = app.coordinate(withNormalizedOffset: .init(dx: 0.18, dy: 0.84))
        let right = app.coordinate(withNormalizedOffset: .init(dx: 0.82, dy: 0.84))
        right.press(forDuration: 0.06, thenDragTo: left)
        expectAbsent(movie)
        left.press(forDuration: 0.06, thenDragTo: right)
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
        assertPlaying(movie, description: "A swipe back restores the selected video")
    }

    func testPersonStorySwipesIntoAndOutOfRecordedRoad() {
        continueAfterFailure = false
        let app = launchDemo()
        let probe = element("road-memory.probe." + id, app)
        let rail = element("maptalk.friend-story.rail", app)
        XCTAssertTrue(rail.waitForExistence(timeout: 10))
        XCTAssertFalse(probe.exists)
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
        XCTAssertTrue(probe.waitForExistence(timeout: 5))
        XCTAssertFalse(element("road-memory.card", app).exists, "This is the existing story, not a second player")
        swipe(next: false, app: app, progress: progress)
        XCTAssertEqual(progress.identifier, ordinaryPage)
        expectAbsent(movie)
        expectAbsent(probe)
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
