import XCTest

#if targetEnvironment(simulator)
final class MapNotebookExtractToMapUITests: XCTestCase {
    @MainActor
    func testAlreadyOrganizingDragOneEntryStraightOutOfSinglePageFolder() throws {
        try extract(multiPage: false)
    }

    @MainActor
    func testAlreadyOrganizingDragOneEntryStraightOutOfPagedFolder() throws {
        try extract(multiPage: true)
    }

    @MainActor
    func testShortHoldExtractsOnePostFromBrowsingFolder() throws {
        try extract(multiPage: false, alreadyOrganizing: false)
    }

    @MainActor
    func testHoldAndPullUpFromBrowsingFolder() throws {
        try extract(multiPage: false, alreadyOrganizing: false, upward: true)
    }

    @MainActor
    private func extract(multiPage: Bool, alreadyOrganizing: Bool = true, upward: Bool = false) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if multiPage { app.launchArguments += ["--preview-notebook-pages"] }
        app.launch()
        defer { app.terminate() }
        func button(_ prefix: String, _ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", prefix, label)).firstMatch
        }
        let markerPrefix = "maptalk.mock-post.marker."
        let group = button(markerPrefix, "Weekend")
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        if !alreadyOrganizing {
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 4))
        }
        XCTAssertTrue(group.waitForExistence(timeout: 4))
        let originalID = group.identifier
        let sourceRect = group.frame
        XCTAssertEqual(group.value as? String, multiPage ? "20 entries" : "2 entries")
        group.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        let title = multiPage ? "Moment 20" : "Trail"
        let tile = button("maptalk.post-folder.post.", title)
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: tile)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed)
        if !alreadyOrganizing { XCTAssertFalse(done.exists, "Opening the folder must not start organizing") }

        // Both seed pins sit across the middle of a 1.65km map, well within
        // the fixture's visited 5km area. Drag vertically from this first-row
        // cover past the glass to exposed map, clear of both pins and tab bar.
        let start = tile.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.36))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(
            dx: start.screenPoint.x - app.frame.minX, dy: app.frame.height * (upward ? 0.22 : 0.77)))
        start.press(forDuration: alreadyOrganizing ? 0.04 : 0.33, thenDragTo: end,
                    withVelocity: .fast, thenHoldForDuration: 0.1)

        let separate = button(markerPrefix, title)
        XCTAssertTrue(separate.waitForExistence(timeout: 5), "The drag must commit a separate, tappable map marker.")
        XCTAssertNotEqual(separate.identifier, originalID)
        XCTAssertTrue(app.buttons["maptalk.post-folder.title"].waitForNonExistence(timeout: 3))
        let remaining = app.buttons[originalID]
        XCTAssertTrue(remaining.exists)
        if multiPage { XCTAssertEqual(remaining.value as? String, "19 entries") }
        else { XCTAssertEqual(remaining.label, "Boardwalk") }
        XCTAssertEqual(separate.frame.midX, end.screenPoint.x, accuracy: 15)
        XCTAssertEqual(separate.frame.maxY, end.screenPoint.y, accuracy: 55)
        XCTAssertGreaterThan((separate.frame.midY - sourceRect.midY) * (upward ? -1 : 1), 40)
        XCTAssertTrue(done.exists)
    }
}
#endif
