import XCTest

#if targetEnvironment(simulator)
final class MapNotebookOrganizerDeleteUITests: XCTestCase {
    @MainActor
    func testRemoveFromGridCanCancelAndOnlyDeletesTheChosenEntry() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "--preview-notebook-pages", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func button(prefix: String, label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", prefix, label)).firstMatch
        }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        let folder = button(prefix: "maptalk.mock-post.marker.", label: "Weekend")
        let center = CGVector(dx: 0.5, dy: 0.42)
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        XCTAssertEqual(folder.value as? String, "20 entries")
        XCTAssertFalse(app.buttons["Choose a Post to delete"].exists)
        folder.coordinate(withNormalizedOffset: center).tap()
        XCTAssertFalse(app.alerts["Delete this Post?"].exists)
        let victim = button(prefix: "maptalk.post-folder.post.", label: "Moment 20")
        let sibling = button(prefix: "maptalk.post-folder.post.", label: "Moment 19")
        XCTAssertTrue(victim.waitForExistence(timeout: 5))
        XCTAssertTrue(sibling.exists)
        XCTAssertFalse(app.buttons["Delete Coffee stop"].exists, "Only entries inside the open folder offer deletion")
        let suffix = String(victim.identifier.dropFirst("maptalk.post-folder.post.".count))
        let remove = app.buttons["maptalk.organizer.delete." + suffix]
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        remove.tap()
        let alert = app.alerts["Delete this Post?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(victim.exists)
        XCTAssertTrue(sibling.exists)
        remove.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        let confirm = alert.buttons["Delete Post"]
        XCTAssertTrue(confirm.exists)
        confirm.tap()
        XCTAssertTrue(victim.waitForNonExistence(timeout: 5))
        if !sibling.exists {
            XCTAssertEqual(folder.value as? String, "19 entries")
            folder.coordinate(withNormalizedOffset: center).tap()
        }
        XCTAssertTrue(sibling.waitForExistence(timeout: 4))
        XCTAssertFalse(victim.exists)
    }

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
        XCTAssertFalse(app.buttons["Delete Weekend"].exists)
        remove.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let alert = app.alerts["Delete this Post?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        let coffee = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Coffee stop")).firstMatch
        let weekend = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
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
