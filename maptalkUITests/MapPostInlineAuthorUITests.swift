import XCTest

#if targetEnvironment(simulator)
final class MapPostInlineAuthorUITests: XCTestCase {
    @MainActor
    private func openNewEmptyNotebookPost() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-inline-post-preview", "--map-recommendation-preview",
            "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let finish = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        finish.tap()
        func pin(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                "maptalk.mock-post.marker.", label)).firstMatch
        }
        let left = pin("Coffee stop"), right = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND value == %@", "maptalk.mock-post.marker.", "2 entries")).firstMatch
        XCTAssertTrue(left.waitForExistence(timeout: 5) && right.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: .zero).withOffset(.init(
            dx: (left.frame.midX + right.frame.midX) / 2 - app.frame.minX,
            dy: (left.frame.midY + right.frame.midY) / 2 - app.frame.minY)).press(forDuration: 0.8)
        return app
    }

    @MainActor
    func testEmptyNotebookPostAddsBubbleWithoutTypingAndReopensSameSelection() {
        continueAfterFailure = false
        let app = openNewEmptyNotebookPost()
        defer { app.terminate() }
        func keepScreenshot(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            self.add(image)
        }
        let add = app.buttons["maptalk.editable-post.add-bubble"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 6) && add.isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        keepScreenshot("01 - Empty private Post editor - Add Bubble")
        add.tap()
        let members = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inline-bubble.member."))
        let first = members.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let selectedID = first.identifier
        first.tap()
        app.buttons["inline-bubble.confirm"].tap()
        let edit = app.buttons["maptalk.editable-post.read-bubble"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5) && edit.isHittable)
        XCTAssertFalse(add.exists, "With one Bubble, the action must edit that group rather than append another.")
        keepScreenshot("02 - Private Post editor - Selected memory in Bubble")
        edit.tap()
        app.buttons["post-map.import"].tap()
        let nav = app.navigationBars["Import check-ins"]
        XCTAssertTrue(nav.waitForExistence(timeout: 5))
        let chosen = app.buttons[selectedID].firstMatch
        XCTAssertTrue(chosen.exists && (chosen.value as? String) == "1",
                      "The editor must reopen the original selected member, in position one.")
        nav.buttons["Cancel"].tap()
        app.buttons["map-journey-exit"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let preview = app.buttons["maptalk.editable-post.done-editing"].firstMatch
        XCTAssertTrue(preview.isEnabled, "The Bubble is content; a caption is not required.")
        preview.tap()
        let backToEditing = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        XCTAssertTrue(backToEditing.waitForExistence(timeout: 5))
        backToEditing.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    @MainActor
    func testBlankCaptionAcceptsOneTapAndKeepsTextAcrossTitleAndPreview() {
        continueAfterFailure = false
        let app = openNewEmptyNotebookPost()
        defer { app.terminate() }

        let caption = app.textViews["maptalk.editable-post.caption"].firstMatch
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        // Physical tap on the placeholder, not element.typeText (which may choose a focus target).
        caption.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: 25, dy: 13)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "A single tap must open the keyboard.")
        app.typeText("Quiet morning")
        XCTAssertEqual(caption.value as? String, "Quiet morning")
        title.tap()
        app.typeText("Lanai")
        XCTAssertEqual(title.value as? String, "Lanai")
        caption.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.5)).tap()
        app.typeText(" here")
        XCTAssertEqual(caption.value as? String, "Quiet morning here")
        XCTAssertEqual(title.value as? String, "Lanai")

        app.buttons["maptalk.editable-post.done-editing"].firstMatch.tap()
        let edit = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        XCTAssertEqual(caption.value as? String, "Quiet morning here")
    }

    @MainActor
    func testProfilePrivatePostInsertsAnArchiveMemoryIntoTheRealNotebookCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Use the in-memory notebook store, never the developer's simulator notebook.
        app.launchArguments = ["--mock-data", "--profile-b-trial", "--map-inline-post-preview",
            "--map-recommendation-preview", "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let posts = app.buttons["profile-c.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 10))
        posts.tap()
        app.revealPersonalPost("00000000-0000-0000-0000-000000043505").tap()
        let options = app.buttons["Post options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 6))
        options.tap()
        app.buttons.matching(NSPredicate(format: "label == 'Edit' AND identifier != 'profile-c.map.edit'")).firstMatch.tap()
        let insert = app.buttons["maptalk.editable-post.add-bubble"].firstMatch
        XCTAssertTrue(insert.waitForExistence(timeout: 5) && insert.isHittable)
        insert.tap()
        let member = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inline-bubble.member.")).firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5))
        let memberID = String(member.identifier.dropFirst("inline-bubble.member.".count))
        member.tap()
        app.buttons["inline-bubble.confirm"].tap()
        XCTAssertTrue(app.buttons["maptalk.editable-post.read-bubble"].firstMatch.waitForExistence(timeout: 5))
        let done = app.buttons["Save changes"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        let read = app.buttons["maptalk.editable-post.read-bubble"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 5) && read.isHittable)
        read.tap()
        let back = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier IN %@",
            "Back", ["map-journey-exit", "mymap.journey-header"])).firstMatch
        let selectedMemory = app.descendants(matching: .any)["published-bubble.member." + memberID].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertTrue(selectedMemory.waitForExistence(timeout: 6), "Private preview must replay the selected memory on the map.")
        back.tap()
        XCTAssertTrue(read.waitForExistence(timeout: 5) && read.isHittable)
        XCTAssertTrue(options.exists, "Back should restore the same private Post in read mode.")
    }
}
#endif
