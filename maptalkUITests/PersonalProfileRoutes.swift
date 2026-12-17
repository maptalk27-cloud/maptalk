import XCTest

/// Drive the same profile transitions as a person; no launch flags or test-only navigation.
@MainActor
extension XCUIApplication {
    func openPersonalProfile(file: StaticString = #filePath, line: UInt = #line) {
        let me = tabBars.buttons["Me"]
        XCTAssertTrue(me.waitForExistence(timeout: 12), file: file, line: line)
        me.tap()
        XCTAssertTrue(buttons["profile-b.open-map"].waitForExistence(timeout: 6), file: file, line: line)
    }

    func openPersonalPosts(file: StaticString = #filePath, line: UInt = #line) {
        openPersonalProfile(file: file, line: line)
        let posts = buttons["profile-c.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 5), file: file, line: line)
        posts.tap()
    }

    func openPersonalMap(file: StaticString = #filePath, line: UInt = #line) {
        openPersonalProfile(file: file, line: line)
        buttons["profile-b.open-map"].tap()
        XCTAssertTrue(buttons["profile-a.return-list"].waitForExistence(timeout: 6), file: file, line: line)
    }

    func openPersonalMapOrganizer(file: StaticString = #filePath, line: UInt = #line) {
        let edit = buttons["profile-c.map.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), file: file, line: line)
        edit.tap()
        XCTAssertTrue(buttons["profile-c.map.filter"].waitForNonExistence(timeout: 4), file: file, line: line)
        XCTAssertEqual(edit.label, "Done", file: file, line: line)
    }

    func revealPersonalPost(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let post = buttons["profile-b.row.post:" + id]
        for _ in 0..<10 where !post.isHittable { swipeUp() }
        XCTAssertTrue(post.isHittable, "Expected to find the Post in the personal grid", file: file, line: line)
        return post
    }
}
