import XCTest

#if targetEnvironment(simulator)
final class MapNotebookMarkerStyleUITests: XCTestCase {
    @MainActor
    func testZoomOutStacksPlacesAndTappingSplitsThemWithoutOpeningACard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        let places = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maptalk.mock-post.marker."))
        XCTAssertTrue(places.element(boundBy: 1).waitForExistence(timeout: 5))
        let stack = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maptalk.posts.cluster.")).firstMatch
        for _ in 0..<3 where !stack.exists {
            app.pinch(withScale: 0.28, velocity: -2)
            if stack.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(stack.exists)
        stack.tap()
        XCTAssertTrue(places.element(boundBy: 1).waitForExistence(timeout: 5))
        let card = app.descendants(matching: .any)["maptalk.editable-post.card"].firstMatch
        XCTAssertFalse(card.exists)
        let multi = places.matching(NSPredicate(format: "value == %@", "2 entries")).firstMatch
        multi.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any)["maptalk.editable-post.page-control"].firstMatch.waitForExistence(timeout: 4))
    }

    @MainActor
    func testLegacyStyleDefaultsStillOpenSamePlacePostsInOneCard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Represent an existing install that chose the two retired alternatives.
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-maptalk.notebook.open-style", "compact",
                               "-maptalk.notebook.map-marker.style", "tile", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        let layers = app.buttons["maptalk.map-layers"]
        let layer = try XCTUnwrap(layers.value as? String)
        layers.tap()
        XCTAssertTrue(app.buttons[layer].waitForExistence(timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["maptalk.post-marker-style"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["maptalk.post-folder-style"].exists)
        app.buttons[layer].tap()
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@",
            "maptalk.mock-post.marker.", "2 entries")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        // The Original cover is 58×62 pt. The retired Tile is 78×80 pt.
        XCTAssertEqual(group.frame.width, 58, accuracy: 3)
        XCTAssertEqual(group.frame.height, 62, accuracy: 3)
        group.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["maptalk.editable-post.card"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["maptalk.editable-post.page-control"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["maptalk.post-folder.title"].exists)
    }

    @MainActor
    func testPrivatePostHasNoCloseDoneOrAudienceAndSwipesBackToTheMap() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let finishMapEditing = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(finishMapEditing.waitForExistence(timeout: 10))
        finishMapEditing.tap()
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@",
            "maptalk.mock-post.marker.", "2 entries")).firstMatch
        group.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        let card = app.descendants(matching: .any)["maptalk.editable-post.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        let edit = app.buttons.matching(identifier: "maptalk.editable-post.edit-toggle")
        XCTAssertTrue(edit.firstMatch.waitForExistence(timeout: 4))
        func assertNoHeaderChrome(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(app.buttons["maptalk.editable-post.close"].exists, file: file, line: line)
            XCTAssertFalse(app.descendants(matching: .any)["maptalk.editable-post.audience"].exists, file: file, line: line)
            XCTAssertFalse(app.buttons["Done"].exists, file: file, line: line)
        }
        assertNoHeaderChrome()
        try XCTUnwrap(edit.allElementsBoundByAccessibilityElement.first(where: \.isHittable)).tap()
        XCTAssertTrue(app.buttons["maptalk.editable-post.add-photos"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["maptalk.editable-post.delete-entry"].firstMatch.exists,
                      "Editing an existing private entry should still offer deletion.")
        assertNoHeaderChrome()
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 4))
        grabber.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.06,
            thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        XCTAssertTrue(group.exists)
        XCTAssertFalse(app.buttons["maptalk.post-folder.title"].exists)
    }
}
#endif
