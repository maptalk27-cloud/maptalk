import XCTest

#if targetEnvironment(simulator)
final class MapNotebookFolderPagingUITests: XCTestCase {
    @MainActor
    func testSingleSwipeFromPhotoAndNativePageDotsNavigateTheCollection() throws {
        try checkPaging(organizing: false)
    }

    @MainActor
    func testOrganizingCanPageFromAPhotoWithoutExtractingIt() throws {
        try checkPaging(organizing: true)
    }

    @MainActor
    private func checkPaging(organizing: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-notebook-pages",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        if !organizing { done.tap() }
        let marker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        XCTAssertEqual(marker.value as? String, "20 entries")
        marker.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        func tile(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                             "maptalk.post-folder.post.", name)).firstMatch
        }
        func waitUntilTouchable(_ element: XCUIElement, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, line: line)
        }
        let right = tile("Moment 18"), left = tile("Moment 20"), dots = app.pageIndicators["maptalk.post-folder.pages"]
        waitUntilTouchable(right)
        XCTAssertTrue(dots.waitForExistence(timeout: 4))
        let touch = right.coordinate(withNormalizedOffset: .init(dx: 0.80, dy: 0.42))
        let finish = left.coordinate(withNormalizedOffset: .init(dx: 0.12, dy: 0.42))
        // Begin directly on a cover, not the gutter. One continuous, short
        // press/drag should flip one page without selecting or lifting the Post.
        touch.press(forDuration: 0.02, thenDragTo: finish, withVelocity: .fast, thenHoldForDuration: 0)
        waitUntilTouchable(tile("Moment 11"))
        dots.coordinate(withNormalizedOffset: .init(dx: 0.20, dy: 0.5)).tap()
        waitUntilTouchable(left)
        // The return trip should still show the same collection, not a lifted Post.
        XCTAssertTrue(dots.exists)
    }
}
#endif
