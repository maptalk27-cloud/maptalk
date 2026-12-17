import XCTest

/// Demo-only acceptance: no real account, publishing or physical device access.
final class PlaceDirectionsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor
    func testExpandedPOIDirectionsOpenAppleMapsInOneTapAndPreserveStoryAndPaging() throws {
        let app = launchDemo()
        defer { app.terminate() }
        let author = app.buttons["friend-story.author.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEE1"]
        XCTAssertTrue(author.waitForExistence(timeout: 8))
        author.tap()
        XCTAssertTrue(page(app).waitForExistence(timeout: 5))

        // Find an existing media visit through the real pager, not a test route.
        for _ in 0..<12 {
            if page(app).identifier.hasPrefix("friend-story.page.poi:"), poiMedia(app).exists { break }
            swipeNext(app)
        }
        XCTAssertTrue(page(app).identifier.hasPrefix("friend-story.page.poi:"))
        XCTAssertTrue(poiMedia(app).exists)
        let originalMedia = poiMedia(app).identifier
        let card = element("friend-story.card", app)
        let directions = app.buttons["place.directions"].firstMatch
        assertDirectionsTarget(directions, app: app)
        XCTAssertTrue(directions.label.hasPrefix("Directions to "))

        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(grabber.waitForExistence(timeout: 3))
        grabber.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).press(forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.12)))
        waitUntil { card.value as? String == "Expanded" }
        assertDirectionsTarget(directions, app: app)
        evidence(app, "POI expanded directions stays inside original media")
        let originalDestination = directions.label
        openAppleDirectionsAndReturn(directions, app: app)
        XCTAssertTrue(directions.waitForExistence(timeout: 5))
        XCTAssertEqual(directions.label, originalDestination)
        XCTAssertEqual(card.value as? String, "Expanded")
        XCTAssertTrue(directions.isHittable)
        swipeNext(app)
        if page(app).identifier.hasPrefix("friend-story.page.poi:"), poiMedia(app).exists {
            XCTAssertNotEqual(poiMedia(app).identifier, originalMedia,
                              "Returning from maps must not leave the pager locked")
        }
        evidence(app, "POI story remains interactive after returning from Apple Maps")
    }

    @MainActor
    func testCompactPOIDirectionsOpenPreferredMapsWithoutChooser() throws {
        let app = launchDemo()
        defer { app.terminate() }
        let author = app.buttons["friend-story.author.AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEE1"]
        XCTAssertTrue(author.waitForExistence(timeout: 8))
        author.tap()
        XCTAssertTrue(page(app).waitForExistence(timeout: 5))
        let openMaps = app.buttons["place.directions"].firstMatch
        for _ in 0..<12 {
            if openMaps.exists { break }
            swipeNext(app)
        }
        XCTAssertTrue(openMaps.isHittable)
        let originalDestination = openMaps.label
        let card = element("friend-story.card", app)
        let originalSize = card.value as? String
        let originalMedia = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "friend-story.poi.media.")).firstMatch.identifier
        openAppleDirectionsAndReturn(openMaps, app: app)
        XCTAssertTrue(openMaps.waitForExistence(timeout: 5))
        XCTAssertEqual(openMaps.label, originalDestination)
        XCTAssertEqual(card.value as? String, originalSize)
        XCTAssertTrue(app.buttons[originalMedia].exists)
        XCTAssertTrue(openMaps.isHittable)
    }

    @MainActor
    func testReelHasNoDirectionsAndPreservesVideoPreviewAndBubble() throws {
        let app = launchDemo(archiveComponent: true)
        defer { app.terminate() }
        app.enterArchiveComponentHarness()
        if app.buttons["Show list"].exists { app.buttons["Show list"].tap() }
        let id = "00000000-0000-0000-0000-000000009118"
        let record = app.buttons["mymap.list-record.\(id)"]
        XCTAssertTrue(record.waitForExistence(timeout: 5))
        record.tap()
        let pager = app.collectionViews["mymap.compact-capsule"].firstMatch
        XCTAssertTrue(pager.waitForExistence(timeout: 5))
        assertNoReelDirections(app)
        evidence(app, "Reel compact video without directions")

        pager.coordinate(withNormalizedOffset: .init(dx: 0.75, dy: 0.45)).tap()
        let video = element("experience.real.video.\(id)", app)
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        assertNoReelDirections(app)
        XCTAssertFalse(app.buttons["experience.media-lightbox.close"].exists)
        evidence(app, "Reel full video and original Bubble without directions")
        video.coordinate(withNormalizedOffset: .init(dx: 0.7, dy: 0.45)).tap()
        let close = app.buttons["experience.media-lightbox.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(video.waitForExistence(timeout: 5))
        let bubble = app.buttons["Journey memories"].firstMatch
        XCTAssertTrue(bubble.isHittable, "The original Bubble control must remain interactive")
        assertNoReelDirections(app)
    }

    @MainActor private func assertNoReelDirections(_ app: XCUIApplication) {
        XCTAssertFalse(app.buttons["place.directions"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "experience.real.directions.")).firstMatch.exists)
    }

    @MainActor private func launchDemo(archiveComponent: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-mapflick.directions.provider", "appleMaps"]
        if archiveComponent { app.launchArchiveComponentHarness() } else { app.launch() }
        return app
    }

    @MainActor private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor private func page(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "friend-story.page.")).firstMatch
    }

    @MainActor private func poiMedia(_ app: XCUIApplication) -> XCUIElement {
        let id = page(app).identifier.split(separator: ":").last.map(String.init) ?? ""
        return app.buttons.matching(NSPredicate(format: "identifier IN %@", [
            "friend-story.poi.media.\(id)", "experience.poi.featured-media.\(id)"
        ])).firstMatch
    }

    @MainActor private func swipeNext(_ app: XCUIApplication) {
        let old = page(app).identifier
        let card = element("friend-story.card", app)
        let media = poiMedia(app)
        let target = media.exists && media.isHittable ? media : card
        let visible = target.frame.intersection(card.frame).intersection(app.frame)
        let y = target == card ? CGFloat(0.15) : (visible.midY - target.frame.minY) / target.frame.height
        target.coordinate(withNormalizedOffset: .init(dx: 0.84, dy: y)).press(forDuration: 0.05,
            thenDragTo: target.coordinate(withNormalizedOffset: .init(dx: 0.16, dy: y)))
        waitUntil { self.page(app).identifier != old }
    }

    @MainActor private func assertDirectionsTarget(_ button: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertTrue(button.isHittable)
        // A native compact sheet can uniformly scale the authored 44-point target.
        XCTAssertGreaterThanOrEqual(button.frame.width, 42)
        XCTAssertGreaterThanOrEqual(button.frame.height, 42)
        XCTAssertGreaterThanOrEqual(button.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX)
        XCTAssertLessThanOrEqual(button.frame.maxY, app.frame.maxY)
    }

    @MainActor private func openAppleDirectionsAndReturn(_ directions: XCUIElement, app: XCUIApplication) {
        directions.tap()
        let maps = XCUIApplication(bundleIdentifier: "com.apple.Maps")
        // MapDirectionsDestinationTests verify the selected coordinates and route parameters.
        // External permission prompts and route availability depend on the OS and simulator GPS.
        XCTAssertTrue(maps.wait(for: .runningForeground, timeout: 10),
                      "Tapping the POI action alone must hand off to the preferred maps app.")
        app.activate()
    }

    @MainActor private func waitUntil(_ condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed)
    }

    @MainActor private func evidence(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
