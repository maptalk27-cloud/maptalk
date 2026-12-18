import XCTest

@MainActor
final class ProfileMapInPlaceTests: XCTestCase {
    func testOwnerCanTypeAndDiscardInPlace() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--mymap-layout-comparison", "--compare-fullscreen",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.post:")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let postID = String(row.identifier.dropFirst("profile-b.row.post:".count))
        row.tap()
        let options = app.buttons["Post options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let edit = app.buttons.matching(NSPredicate(format: "label == 'Edit' AND identifier != 'profile-c.map.edit'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        edit.tap()
        let save = app.buttons["Save changes"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        let caption = app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 4))
        let expanded = NSPredicate { _, _ in save.frame.midY < app.frame.height * 0.25 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expanded, object: save)], timeout: 4), .completed)
        let original = try XCTUnwrap(caption.value as? String)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        caption.typeText("xyz")
        XCTAssertTrue((caption.value as? String)?.contains("xyz") == true)
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        title.tap()
        title.typeText("Trip note")
        XCTAssertTrue((title.value as? String)?.contains("Trip note") == true)
        caption.tap()
        caption.typeText("abc")
        XCTAssertTrue((caption.value as? String)?.contains("abc") == true)
        let grip = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: save.frame.minY + 2))
        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.45)))
        let discard = app.buttons["Discard Changes"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 4))
        discard.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 4))
        XCTAssertFalse(caption.exists)
        let text = app.descendants(matching: .any)["experience.real.caption." + postID].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 3))
        XCTAssertEqual(text.label, original)
    }

    func testOwnerPostListFollowsGridAcrossPrivateAndSharedPosts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--mymap-layout-comparison", "--compare-fullscreen",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let prefix = "profile-b.row.post:"
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 8))
        let ids = (0..<3).map { String(rows.element(boundBy: $0).identifier.dropFirst(prefix.count)) }
        let start = rows.element(boundBy: 1)
        start.tap()
        let back = app.buttons["profile-a.return-list"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["profile-c.map.edit"].exists)
        func check(_ i: Int) {
            let timestamp = app.descendants(matching: .any)["experience.real.timestamp." + ids[i]].firstMatch
            XCTAssertTrue(timestamp.waitForExistence(timeout: 4), "Expected grid Post \(i)")
            XCTAssertFalse(app.descendants(matching: .any)["post.place.position"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["maptalk.editable-post.page-control"].firstMatch.exists)
        }
        func swipe(left: Bool) {
            let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.79))
            let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.79))
            (left ? a : b).press(forDuration: 0.05, thenDragTo: left ? b : a)
        }
        check(1)
        swipe(left: false)
        check(0)
        // The first demo Post is a standalone pin. Check its ID, not a title from the old comparison gallery.
        let pin = app.buttons["maptalk.mock-post.marker." + ids[0]]
        XCTAssertTrue(pin.waitForExistence(timeout: 4))
        let centered = NSPredicate { _, _ in abs(pin.frame.midX - app.frame.midX) < 25 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: centered, object: pin)], timeout: 5), .completed)
        swipe(left: true)
        check(1)
        swipe(left: true)
        check(2)
        back.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        XCTAssertEqual(start.identifier, prefix + ids[1])
    }

    func testOwnerMapPostIsNotANewDestination() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--mymap-layout-comparison", "--compare-map", "--compare-fullscreen",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func capture(_ title: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = title
            image.lifetime = .keepAlways
            add(image)
        }
        let single = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "湖边的清晨")).firstMatch
        let edit = app.buttons["profile-c.map.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        XCTAssertTrue(single.waitForExistence(timeout: 5))
        let originalFrame = single.frame
        capture("map")
        single.tap()
        let card = app.descendants(matching: .any)["maptalk.editable-post.card"].firstMatch
        let dots = app.descendants(matching: .any)["maptalk.editable-post.page-control"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertFalse(dots.exists)
        XCTAssertFalse(app.staticTexts["Post unavailable"].exists)
        capture("post")
        XCTAssertEqual(single.frame.midX, originalFrame.midX, accuracy: 1)
        XCTAssertEqual(single.frame.midY, originalFrame.midY, accuracy: 1)
        XCTAssertTrue(edit.exists)
        XCTAssertFalse(app.buttons["profile-a.focused-map.back"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.24)).tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 4))
        edit.tap()
        XCTAssertFalse(app.buttons["profile-c.map.cancel"].exists)
        single.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertFalse(dots.exists)
        edit.tap()
        XCTAssertTrue(card.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.24)).tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 4))
        let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value ENDSWITH %@",
            "maptalk.mock-post.marker.", " entries")).firstMatch
        group.tap()
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maptalk.post-folder.post."))
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 4))
        tiles.firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        XCTAssertTrue(tiles.firstMatch.exists)
        XCTAssertTrue(dots.waitForExistence(timeout: 3))
        XCTAssertTrue(edit.exists)
        capture("grid")
        app.buttons["profile-a.return-list"].tap()
        XCTAssertTrue(app.buttons["profile-b.open-map"].waitForExistence(timeout: 4))
        capture("back")
        app.buttons["profile-b.open-map"].tap()
        XCTAssertTrue(single.waitForExistence(timeout: 5))
        single.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 4))
        app.buttons["profile-a.return-list"].tap()
        XCTAssertTrue(app.buttons["profile-b.open-map"].waitForExistence(timeout: 4))
    }
}
