import XCTest

#if targetEnvironment(simulator)
final class MapNotebookOrganizerDeleteUITests: XCTestCase {
    @MainActor
    func testMapMinusTakesTouchWithoutLiftingAndCollectionsHaveNoBulkDelete() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.organizer.delete.", "Delete Coffee stop")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Delete Trail"].exists)
        XCTAssertFalse(app.buttons["Delete Boardwalk"].exists)
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let alert = app.alerts["Delete this Post?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        let coffee = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Coffee stop")).firstMatch
        let weekend = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@",
            "maptalk.mock-post.marker.", "2 entries")).firstMatch
        XCTAssertTrue(coffee.exists)
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Delete Post"].tap()
        XCTAssertTrue(coffee.waitForNonExistence(timeout: 5))
        XCTAssertTrue(weekend.exists)
        XCTAssertEqual(weekend.value as? String, "2 entries")
    }
}
#endif
