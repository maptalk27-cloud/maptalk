import XCTest

#if targetEnvironment(simulator)
final class MapNotebookEntryPagingUITests: XCTestCase {
    @MainActor
    func testTapTitleOverGridInCompactCard() { checkTitle(expanded: false, grid: true) }

    @MainActor
    func testTapTitleOverGridInExpandedCard() { checkTitle(expanded: true, grid: true) }

    @MainActor
    func testTapTitleOverSinglePhotoInExpandedCard() { checkTitle(expanded: true, grid: false) }

    @MainActor
    private func checkTitle(expanded: Bool, grid: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments.append(grid ? "--preview-notebook-edit-hit-grid" : "--preview-notebook-edit-hit-single")
        app.launch()
        defer { app.terminate() }
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        let publish = app.buttons["maptalk.editable-post.publication"].firstMatch
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Coffee stop")
        let photos = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'post-matrix.gallery.photo.'"))
        XCTAssertEqual(photos.count, grid ? 3 : 1)
        if expanded { grabber.swipeUp() }
        XCTAssertTrue(publish.isHittable)
        let point = CGPoint(x: title.frame.minX + 12, y: title.frame.midY)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(.init(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        app.typeText("!")
        XCTAssertTrue((title.value as? String)?.contains("!") == true)
        XCTAssertTrue(publish.isHittable)
        XCTAssertEqual(photos.count, grid ? 3 : 1)
        XCTAssertFalse(app.buttons["experience.media-lightbox.close"].exists)
    }

    @MainActor
    func testImportPhotosOnTheMapThenPullDownAndEditAgain() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MAPTALK_SEEDED_MEDIA_TESTS"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        if done.waitForExistence(timeout: 4) { done.tap() }
        let marker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Coffee stop")).firstMatch
        func openPost() {
            XCTAssertTrue(marker.waitForExistence(timeout: 5))
            marker.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        }
        openPost()
        XCTAssertTrue(app.buttons["maptalk.editable-post.add-photos"].firstMatch.waitForExistence(timeout: 5))
        let single = XCTAttachment(screenshot: app.screenshot())
        single.name = "Private post — single photo and caption"
        single.lifetime = .keepAlways
        add(single)
        app.buttons["maptalk.editable-post.add-photos"].firstMatch.tap()
        let photos = app.images.matching(NSPredicate(format: "label CONTAINS[c] 'Photo' AND NOT label CONTAINS[c] 'Video'"))
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 10), "Seed two photos into the test simulator.")
        for index in 0..<2 {
            let frame = photos.element(boundBy: index).frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: frame.midX, dy: frame.midY)).tap()
        }
        let accept = app.buttons.matching(NSPredicate(
            format: "label == 'Done' OR label == 'Add' OR label BEGINSWITH 'Add ('")).firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 4))
        accept.tap()
        let tiles = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'post-matrix.gallery.photo.'"))
        XCTAssertTrue(tiles.element(boundBy: 2).waitForExistence(timeout: 10))
        let imported = XCTAttachment(screenshot: app.screenshot())
        imported.name = "Private post — imported grid"
        imported.lifetime = .keepAlways
        add(imported)
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        let tile = tiles.element(boundBy: 1)
        let touch = tile.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.45))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: touch.screenPoint.x + 6, dy: app.frame.maxY - 12))
        touch.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(grabber.waitForNonExistence(timeout: 5), "A compact editor should close from the grid.")
        openPost()
        let field = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(tiles.element(boundBy: 2).waitForExistence(timeout: 4))
        XCTAssertTrue(field.isHittable)
        field.tap()
        field.typeText("!")
        XCTAssertTrue((field.value as? String)?.contains("!") == true)
    }

    @MainActor
    func testPrivatePostBodyDragSettlesAtBothDetentsWithoutChangingEntry() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        let photo = app.descendants(matching: .any)["post-matrix.gallery.photo.0"].firstMatch
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        let publish = app.buttons.matching(identifier: "maptalk.editable-post.publication")
            .matching(NSPredicate(format: "label == %@", "Publish")).firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 8))
        XCTAssertTrue(title.isHittable && grabber.exists && photo.isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let originalTitle = title.value as? String
        let compact = try XCTUnwrap(grabber.value as? String)
        XCTAssertNotEqual(compact, "Expanded", "The fixture must start on a compact private Post.")
        let compactY = grabber.frame.midY
        let bounds = app.frame

        func dragBody(up: Bool, drift: CGFloat) {
            // Start inside a media tile rather than using the sheet grabber: this is the
            // touch path shared by the notebook's horizontal pager and the sheet.
            XCTAssertTrue(photo.isHittable)
            let start = photo.coordinate(withNormalizedOffset: .init(dx: 0.45, dy: 0.25))
            let startPoint = start.screenPoint
            let endY = min(bounds.maxY - 60, max(bounds.minY + 80,
                startPoint.y + (up ? -1 : 1) * bounds.height * 0.43))
            let end = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(
                dx: startPoint.x - bounds.minX + drift, dy: endY - bounds.minY))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.08)
        }

        func assertSettled(_ value: String) {
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: grabber)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 4), .completed)
            let bounced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", value), object: grabber)
            bounced.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [bounced], timeout: 0.55), .completed)
            XCTAssertTrue(publish.isHittable && title.isHittable)
            XCTAssertEqual(title.value as? String, originalTitle)
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            if value == compact {
                XCTAssertEqual(grabber.frame.midY, compactY, accuracy: 12)
            } else {
                XCTAssertLessThan(grabber.frame.midY, compactY - bounds.height * 0.20)
            }
        }

        for drift: CGFloat in [0, 28] {
            dragBody(up: true, drift: drift)
            assertSettled("Expanded")
            dragBody(up: false, drift: -drift)
            assertSettled(compact)
        }
    }

    @MainActor
    func testSwipingPastTheFirstDraftKeepsSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let draft = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 8))
        let title = draft.value as? String
        let y = app.descendants(matching: .any)["post-matrix.gallery.photo.0"].firstMatch.frame.midY - app.frame.minY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let left = origin.withOffset(.init(dx: app.frame.width * 0.16, dy: y))
        let right = origin.withOffset(.init(dx: app.frame.width * 0.84, dy: y))
        left.press(forDuration: 0.05, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.05)
        XCTAssertTrue(draft.waitForExistence(timeout: 4))
        XCTAssertEqual(draft.value as? String, title)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    @MainActor
    func testDraftLightboxReturnsToSamePost() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        let originalTitle = title.value as? String
        let photo = app.descendants(matching: .any)["post-matrix.gallery.photo.0"].firstMatch
        let close = app.buttons["experience.media-lightbox.close"].firstMatch
        XCTAssertTrue(photo.isHittable)
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        grabber.swipeUp()
        XCTAssertEqual(grabber.value as? String, "Expanded")
        photo.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["1 / 1"].exists)
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.36))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.53, dy: 0.76))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, originalTitle)
        XCTAssertEqual(grabber.value as? String, "Expanded")

        // The dismissed lightbox must give the next downward stroke back to
        // the same sheet. Drag the photo, not the system grabber, both times.
        func pullCardDown() {
            let from = photo.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.22))
            let to = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(
                dx: from.screenPoint.x + 3 - app.frame.minX, dy: app.frame.height - 16))
            from.press(forDuration: 0.04, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.05)
        }
        pullCardDown()
        let compact = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "Expanded"), object: grabber)
        XCTAssertEqual(XCTWaiter.wait(for: [compact], timeout: 4), .completed)
        XCTAssertTrue(title.isHittable && photo.isHittable)
        pullCardDown()
        XCTAssertTrue(grabber.waitForNonExistence(timeout: 5), "The same Post must dismiss from its compact state.")
    }

    @MainActor
    func testSettingsOpensDisposableSampleOnTheSamePostCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let settings = app.buttons["profile.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let sample = app.buttons["settings.post-publishing-preview"]
        for _ in 0..<3 where !sample.isHittable { app.swipeUp() }
        XCTAssertTrue(sample.isHittable)
        sample.tap()
        let publish = app.buttons.matching(identifier: "maptalk.editable-post.publication")
            .matching(NSPredicate(format: "label == %@", "Publish")).firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 8))
        let card = XCTAttachment(screenshot: app.screenshot())
        card.name = "Publishing sample — private card"
        card.lifetime = .keepAlways
        add(card)
        let video = app.descendants(matching: .any)["post-matrix.gallery.photo.0"].firstMatch
        XCTAssertTrue(video.isHittable)
        video.tap()
        let closeVideo = app.buttons["experience.media-lightbox.close"].firstMatch
        XCTAssertTrue(closeVideo.waitForExistence(timeout: 4))
        closeVideo.tap()
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        publish.tap()
        XCTAssertTrue(app.buttons["Friends"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Private"].exists)
        app.buttons["Friends"].tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(publish.waitForExistence(timeout: 3))
    }

    @MainActor
    func testCancellingShareKeepsDraftEditable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "--preview-post-publication",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        let caption = app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        let originalTitle = try XCTUnwrap(title.value as? String)
        let originalCaption = try XCTUnwrap(caption.value as? String)
        let publish = app.buttons["maptalk.editable-post.publication"].firstMatch
        publish.tap()
        app.buttons["Friends"].firstMatch.tap()
        app.alerts.buttons["Cancel"].firstMatch.tap()
        XCTAssertEqual(title.value as? String, originalTitle)
        XCTAssertEqual(caption.value as? String, originalCaption)
        caption.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        app.typeText(" sunset")
        XCTAssertTrue((caption.value as? String)?.contains(" sunset") == true)
        XCTAssertTrue(publish.isHittable)
    }

    @MainActor
    func testRestingOnPublishedPhotoBeforePullingDownStillClosesCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--mymap-layout-comparison", "--compare-fullscreen",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.post:")).element(boundBy: 1)
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        let photo = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "experience.real.photo.")).firstMatch
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 4) && photo.isHittable)
        XCTAssertNotEqual(grabber.value as? String, "Expanded")
        let start = photo.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(
            dx: start.screenPoint.x - app.frame.minX, dy: app.frame.height - 12))
        // Holding the picture longer than the organizer's 0.4s pickup delay
        // must not convert a reading gesture into a drag onto the map.
        start.press(forDuration: 0.62, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.02)
        XCTAssertTrue(grabber.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testLongPressShowsTitleWithoutADeleteActionWhileComposing() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        func marker(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                "maptalk.mock-post.marker.", title)).firstMatch
        }
        let left = marker("Coffee stop"), right = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND value == %@", "maptalk.mock-post.marker.", "2 entries")).firstMatch
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(right.waitForExistence(timeout: 5))
        // Between these two fixture pins is empty map inside the current viewer's allowed area.
        let midpoint = CGVector(dx: (left.frame.midX + right.frame.midX) / 2 - app.frame.minX,
                                dy: (left.frame.midY + right.frame.midY) / 2 - app.frame.minY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(midpoint).press(forDuration: 0.8)

        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        let delete = app.buttons["maptalk.editable-post.delete-entry"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.placeholderValue, "Title")
        XCTAssertFalse(delete.exists)
        title.tap()
        title.typeText("Afternoon walk")
        XCTAssertEqual(title.value as? String, "Afternoon walk")
        XCTAssertFalse(delete.exists, "Autosaving the first edit should not add a destructive action mid-composition.")
    }

    @MainActor
    func testSinglePostHasNoExtraPageOrDots() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        let single = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Coffee stop")).firstMatch
        single.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.4)).tap()
        let saved = app.textFields["maptalk.editable-post.title"].firstMatch
        let dots = app.descendants(matching: .any).matching(identifier: "maptalk.editable-post.page-control").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.value as? String, "Coffee stop")
        XCTAssertFalse(dots.exists)
    }
}
#endif
