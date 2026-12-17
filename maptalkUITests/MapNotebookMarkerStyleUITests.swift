import XCTest

#if targetEnvironment(simulator)
final class MapNotebookMarkerStyleUITests: XCTestCase {
    @MainActor
    func testLegacyStyleDefaultsDoNotExposeControlsOrChangeTheGrid() throws {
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
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        // The Original cover is 58×62 pt. The retired Tile is 78×80 pt.
        XCTAssertEqual(group.frame.width, 58, accuracy: 3)
        XCTAssertEqual(group.frame.height, 62, accuracy: 3)
        group.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(app.buttons["maptalk.post-folder.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["maptalk.post-folder.close"].exists)
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maptalk.post-folder.post."))
        XCTAssertEqual(Set(items.allElementsBoundByAccessibilityElement.map(\.identifier)).count, 2)
    }

    @MainActor
    func testPrivatePostHasNoCloseDoneOrAudienceAndSwipesBackToItsCollection() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let finishMapEditing = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(finishMapEditing.waitForExistence(timeout: 10))
        finishMapEditing.tap()
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
        group.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.post-folder.post.", "Trail")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        let tileID = tile.identifier
        tile.tap()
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
        XCTAssertTrue(app.buttons["maptalk.post-folder.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[tileID].exists)
    }
}
#endif
