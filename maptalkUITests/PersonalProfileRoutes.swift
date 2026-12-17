import XCTest

/// Drive the same profile transitions as a person; no launch flags or test-only navigation.
@MainActor
extension XCUIApplication {
    // Component tests for the retained archive (highlights, selection, legacy
    // card gestures). This is not a route offered by the three-tab product.
    func launchArchiveComponentHarness() {
        launchArguments.append("--archive-component-harness")
        launch()
    }

    func enterArchiveComponentHarness(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(launchArguments.contains("--archive-component-harness"), file: file, line: line)
        let tab = tabBars.buttons["Me"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10), file: file, line: line)
        tab.tap()
    }

    func openPersonalProfile(file: StaticString = #filePath, line: UInt = #line) {
        let me = tabBars.buttons["Me"]
        XCTAssertTrue(me.waitForExistence(timeout: 12), file: file, line: line)
        me.tap()
        XCTAssertTrue(buttons["profile-b.open-map"].waitForExistence(timeout: 6), file: file, line: line)
    }

    func openPersonalPosts(file: StaticString = #filePath, line: UInt = #line) {
        openPersonalProfile(file: file, line: line)
        let posts = buttons["profile-b.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 5), file: file, line: line)
        posts.tap()
    }

    func openPersonalMap(file: StaticString = #filePath, line: UInt = #line) {
        openPersonalProfile(file: file, line: line)
        buttons["profile-b.open-map"].tap()
        XCTAssertTrue(buttons["profile-a.return-list"].waitForExistence(timeout: 6), file: file, line: line)
    }

    /// The organizer opens in drag mode. Done returns to the profile map, not to a legacy list.
    func openPersonalMapOrganizer(file: StaticString = #filePath, line: UInt = #line) {
        let tools = buttons["profile-a.map-tools"]
        XCTAssertTrue(tools.waitForExistence(timeout: 5), file: file, line: line)
        tools.tap()
        let organize = buttons["profile-b.organize"]
        XCTAssertTrue(organize.waitForExistence(timeout: 5), file: file, line: line)
        organize.tap()
        XCTAssertTrue(buttons["mymap.organizer.done"].waitForExistence(timeout: 6), file: file, line: line)
    }

    func revealPersonalPost(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let post = buttons["profile-b.row.post:" + id]
        for _ in 0..<10 where !post.isHittable { swipeUp() }
        XCTAssertTrue(post.isHittable, "Expected to find the Post in the personal grid", file: file, line: line)
        return post
    }
}
