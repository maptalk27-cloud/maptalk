import XCTest

#if targetEnvironment(simulator)
final class MapNotebookEntryPagingUITests: XCTestCase {
    @MainActor
    func testDoneReturnsToSamePrivatePreviewWithPublishStillAvailable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "--preview-notebook-edit-hit-grid", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let edit = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        let done = app.buttons["maptalk.editable-post.done-editing"].firstMatch
        let publish = app.buttons.matching(identifier: "maptalk.editable-post.publication")
            .matching(NSPredicate(format: "label == %@", "Publish")).firstMatch
        let reader = app.buttons["maptalk.editable-post.read-title"].firstMatch
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        let photos = app.buttons.matching(NSPredicate(format: "label == 'View photo'"))
        let grabber = app.buttons["Sheet Grabber"].firstMatch

        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertEqual(reader.label, "Coffee stop")
        XCTAssertTrue(publish.isHittable)
        XCTAssertEqual(photos.count, 3)
        // Start expanded so keyboard avoidance cannot change the baseline detent.
        photos.firstMatch.tap()
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"), object: grabber)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
        let actionX = edit.frame.midX, publishX = publish.frame.midX
        edit.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 4) && done.isHittable)
        XCTAssertEqual(done.frame.midX, actionX, accuracy: 4)
        XCTAssertTrue(publish.isHittable)
        XCTAssertEqual(publish.frame.midX, publishX, accuracy: 4)
        title.tap()
        title.typeText("!")
        let changed = try XCTUnwrap(title.value as? String)
        XCTAssertTrue(changed.contains("!"))

        done.tap()
        XCTAssertTrue(reader.waitForExistence(timeout: 4))
        XCTAssertEqual(reader.label, changed)
        XCTAssertTrue(edit.isHittable && publish.isHittable)
        XCTAssertFalse(done.exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(grabber.value as? String, "Expanded")
        XCTAssertEqual(photos.count, 3)

        edit.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertEqual(title.value as? String, changed)
        XCTAssertTrue(done.isHittable && publish.isHittable)
    }

    @MainActor
    func testPhysicalEditTapWithPortraitGridInCompactCard() {
        assertEditTapHitsThePrivatePost(expanded: false, grid: true)
    }

    @MainActor
    func testPhysicalEditTapWithPortraitGridInExpandedCard() {
        assertEditTapHitsThePrivatePost(expanded: true, grid: true)
    }

    @MainActor
    func testPhysicalEditTapWithSinglePhotoInExpandedCard() {
        assertEditTapHitsThePrivatePost(expanded: true, grid: false)
    }

    @MainActor
    private func assertEditTapHitsThePrivatePost(expanded: Bool, grid: Bool,
                                                 file: StaticString = #filePath, line: UInt = #line) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments.append(grid ? "--preview-notebook-edit-hit-grid" : "--preview-notebook-edit-hit-single")
        app.launch()
        defer { app.terminate() }
        let edit = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        let readerPhotos = app.buttons.matching(NSPredicate(format: "label == 'View photo'"))
        XCTAssertTrue(edit.waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertEqual(readerPhotos.count, grid ? 3 : 1, "Wrong media fixture", file: file, line: line)
        let compact = grabber.value as? String
        XCTAssertNotNil(compact, file: file, line: line)
        XCTAssertNotEqual(compact, "Expanded", file: file, line: line)
        if expanded {
            readerPhotos.element(boundBy: 0).tap()
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"),
                                                    object: grabber)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 5), .completed, file: file, line: line)
        }

        // Send a screen-space touch, not XCUIElement.tap(): XCTest mustn't choose an
        // unobscured activation point when a cropped tile leaks over the label.
        let rect = edit.frame
        let x = rect.midX
        let y = grid && !expanded ? rect.maxY - 6 : rect.midY
        XCTAssertTrue(app.frame.contains(CGPoint(x: x, y: y)), file: file, line: line)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(.init(dx: x - app.frame.minX, dy: y - app.frame.minY)).tap()

        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 4), "Edit opened media or the wrong page", file: file, line: line)
        XCTAssertTrue(title.isHittable, "A photo or picker covers the composer", file: file, line: line)
        XCTAssertEqual(title.value as? String, "Coffee stop", file: file, line: line)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Replace photo'")).count, grid ? 3 : 1,
                       file: file, line: line)
        XCTAssertFalse(app.buttons["experience.media-lightbox.close"].exists, file: file, line: line)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Edit mustn't activate the neighboring title field",
                       file: file, line: line)
        if grid && !expanded {
            // The same oversized thumbnails are now Replace buttons. Tapping the
            // visible title must focus it, not present the system photo picker.
            let fieldPoint = CGPoint(x: title.frame.minX + 12, y: title.frame.midY)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(.init(dx: fieldPoint.x - app.frame.minX, dy: fieldPoint.y - app.frame.minY)).tap()
            title.typeText("!")
            XCTAssertTrue((title.value as? String)?.contains("!") == true, file: file, line: line)
        }
    }

    /// Opt in on a disposable simulator seeded with at least two sample photos.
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
        let edit = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let single = XCTAttachment(screenshot: app.screenshot())
        single.name = "Private post — single photo and caption"
        single.lifetime = .keepAlways
        add(single)
        edit.tap()
        app.buttons["maptalk.editable-post.add-photos"].firstMatch.tap()
        let photos = app.images.matching(NSPredicate(format: "label CONTAINS[c] 'Photo' AND NOT label CONTAINS[c] 'Video'"))
        XCTAssertTrue(photos.element(boundBy: 1).waitForExistence(timeout: 10), "Seed two photos into the test simulator.")
        for index in 0..<2 {
            let frame = photos.element(boundBy: index).frame
            app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: frame.midX, dy: frame.midY)).tap()
        }
        let accept = app.buttons.matching(NSPredicate(
            format: "identifier != %@ AND (label == 'Done' OR label == 'Add' OR label BEGINSWITH 'Add (')",
            "maptalk.editable-post.done-editing")).firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 4))
        accept.tap()
        let tiles = app.buttons.matching(NSPredicate(format: "label == 'Replace photo'"))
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
        // Picking up a title briefly and releasing inside the card isn't Organize Map.
        let title = app.buttons["maptalk.editable-post.read-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.press(forDuration: 0.65)
        let field = app.textFields["maptalk.editable-post.title"].firstMatch
        // If iOS delivered the title button's tap on release, we're already
        // editing. Otherwise the reader must still offer Edit, not Organize Map.
        if !field.exists {
            XCTAssertTrue(edit.waitForExistence(timeout: 3) && edit.isHittable)
            edit.tap()
        }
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

        let title = app.buttons["maptalk.editable-post.read-title"].firstMatch
        let photo = app.buttons["View photo"].firstMatch
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        let publish = app.buttons.matching(identifier: "maptalk.editable-post.publication")
            .matching(NSPredicate(format: "label == %@", "Publish")).firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 8))
        XCTAssertTrue(title.isHittable && grabber.exists && photo.isHittable)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let originalTitle = title.label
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
            XCTAssertEqual(title.label, originalTitle)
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
    func testSwipeToAddAndBackKeepsTheKeyboardClosedAndTheSavedPostInReadingMode() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let reader = app.buttons["maptalk.editable-post.read-title"].firstMatch
        let draft = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 8))
        let title = reader.label
        let y = app.buttons["View photo"].firstMatch.frame.midY - app.frame.minY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let left = origin.withOffset(.init(dx: app.frame.width * 0.16, dy: y))
        let right = origin.withOffset(.init(dx: app.frame.width * 0.84, dy: y))
        left.press(forDuration: 0.05, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.05)
        XCTAssertTrue(draft.waitForExistence(timeout: 4))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        right.press(forDuration: 0.05, thenDragTo: left, withVelocity: .slow, thenHoldForDuration: 0.05)
        XCTAssertTrue(reader.waitForExistence(timeout: 4))
        XCTAssertEqual(reader.label, title)
        XCTAssertFalse(draft.exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    @MainActor
    func testPrivatePhotoExpandsThenOpensLightboxWithoutChangingPost() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "--preview-post-publication",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let title = app.buttons["maptalk.editable-post.read-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        let originalTitle = title.label
        let photo = app.buttons["View photo"].firstMatch
        let close = app.buttons["experience.media-lightbox.close"].firstMatch
        XCTAssertTrue(photo.isHittable)
        photo.tap()
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"), object: grabber)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
        XCTAssertFalse(close.exists)
        photo.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["1 / 1"].exists)
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.36))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.53, dy: 0.76))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, originalTitle)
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
        // The private tile must actually play, not just enlarge the same poster.
        let video = app.buttons["View video"].firstMatch
        XCTAssertTrue(video.isHittable)
        video.tap()
        let closeVideo = app.buttons["Close video"].firstMatch
        XCTAssertTrue(closeVideo.waitForExistence(timeout: 4))
        closeVideo.tap()
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        publish.tap()
        XCTAssertTrue(app.buttons["Publish Publicly"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Publish to Friends"].exists)
        let menu = XCTAttachment(screenshot: app.screenshot())
        menu.name = "Publishing sample — audience menu"
        menu.lifetime = .keepAlways
        add(menu)
        app.buttons["Publish Publicly"].tap()
        let displayCaption = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "experience.real.caption.", "Friday with friends")).firstMatch
        XCTAssertTrue(displayCaption.waitForExistence(timeout: 5))
        let videoPost = XCTAttachment(screenshot: app.screenshot())
        videoPost.name = "Published sample — standard video Post"
        videoPost.lifetime = .keepAlways
        add(videoPost)
        let audience = app.buttons.matching(identifier: "maptalk.editable-post.publication")
            .matching(NSPredicate(format: "label == %@", "Public")).firstMatch
        XCTAssertTrue(audience.isHittable)
        audience.tap()
        app.buttons["Publish to Friends"].tap()
        let friends = app.buttons.matching(identifier: "maptalk.editable-post.publication")
            .matching(NSPredicate(format: "label == %@", "Friends")).firstMatch
        XCTAssertTrue(friends.waitForExistence(timeout: 4))
        friends.tap()
        app.buttons["Unpublish"].tap()
        XCTAssertTrue(publish.waitForExistence(timeout: 4))
    }

    @MainActor
    func testPublicationPreviewSelectsAudienceAndReturnsTheSamePostToEditing() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "--preview-post-publication",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let edit = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        let publication = app.buttons.matching(identifier: "maptalk.editable-post.publication")
        func control(_ label: String) -> XCUIElement {
            publication.matching(NSPredicate(format: "label == %@", label)).firstMatch
        }
        func choose(_ label: String, from status: String) {
            let trigger = control(status)
            XCTAssertTrue(trigger.waitForExistence(timeout: 8))
            trigger.tap()
            let action = app.buttons[label].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 4))
            action.tap()
        }
        func component(_ prefix: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }

        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        let title = app.descendants(matching: .any).matching(identifier: "maptalk.editable-post.read-title").firstMatch
        let caption = app.buttons["maptalk.editable-post.read-caption"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertTrue(caption.waitForExistence(timeout: 4))
        let originalTitle = title.label
        let originalCaption = caption.label
        let privateAuthor = component("maptalk.editable-post.author")
        let privatePhoto = app.buttons["View photo"].firstMatch
        XCTAssertTrue(privateAuthor.waitForExistence(timeout: 4))
        XCTAssertTrue(privatePhoto.isHittable)
        XCTAssertFalse(component("experience.real.toggle-like.").exists)
        XCTAssertFalse(component("experience.real.comments.").exists)
        let handle = privateAuthor.label.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        XCTAssertFalse(handle.isEmpty)
        let authorX = privateAuthor.frame.minX, captionX = caption.frame.minX, photoX = privatePhoto.frame.minX
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        let detent = try XCTUnwrap(grabber.value as? String)
        XCTAssertNotEqual(detent, "Expanded")
        capture("01 Private — same photo Post")
        var firstPublishedCaptionID: String?
        for _ in 0..<2 {
            choose("Publish Publicly", from: "Publish")
            XCTAssertTrue(control("Public").waitForExistence(timeout: 4))
            // This is the actual reader's own accessibility ID, not a preview wrapper or a disabled edit field.
            let displayedCaption = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "experience.real.caption.", originalCaption
            )).firstMatch
            XCTAssertTrue(displayedCaption.waitForExistence(timeout: 4), "The standard Post must show the saved caption.")
            if let firstPublishedCaptionID {
                XCTAssertEqual(displayedCaption.identifier, firstPublishedCaptionID, "Republishing must keep the same Post ID.")
            } else {
                firstPublishedCaptionID = displayedCaption.identifier
                let author = component("experience.real.author.")
                let photo = component("experience.real.photo.")
                XCTAssertTrue(author.waitForExistence(timeout: 4) && photo.isHittable)
                capture("02 Published — same photo Post")
                XCTAssertEqual(grabber.value as? String, detent)
                XCTAssertEqual(author.label.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")), handle)
                // Allow native sheet rounding and the extra owner's actions, but not
                // a jump by a whole avatar gutter during publication.
                XCTAssertEqual(displayedCaption.frame.minX, captionX, accuracy: 5)
                XCTAssertEqual(photo.frame.minX, photoX, accuracy: 5)
                XCTAssertEqual(author.frame.minX, authorX, accuracy: 5)
            }
            XCTAssertFalse(edit.exists, "A shared entry must be read-only.")
            XCTAssertFalse(caption.exists, "The notebook must not remain underneath as the active card.")
            choose("Unpublish", from: "Public")
            XCTAssertTrue(control("Publish").waitForExistence(timeout: 4))
            XCTAssertTrue(edit.waitForExistence(timeout: 4))
            XCTAssertFalse(displayedCaption.exists)
            XCTAssertEqual(title.label, originalTitle, "Unpublishing should leave the original card open.")
            XCTAssertEqual(caption.label, originalCaption)
        }

        // Verify the UI doesn't merely *look* editable after withdrawal. Use a
        // physical tap and send keys to the app (not element.typeText's autofocus).
        edit.tap()
        let body = app.textViews["maptalk.editable-post.caption"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 4))
        body.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.6)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        app.typeText(" sunset")
        let altered = try XCTUnwrap(body.value as? String)
        XCTAssertTrue(altered.contains(" sunset"))
        let done = app.buttons["maptalk.editable-post.done-editing"].firstMatch
        done.tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 4))
        XCTAssertEqual(caption.label, altered)
        XCTAssertEqual(title.label, originalTitle)
        XCTAssertTrue(control("Publish").exists, "Editing after withdrawal doesn't share the Post.")
        edit.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 4))
        XCTAssertEqual(body.value as? String, altered)
    }

    @MainActor
    func testRestingOnPublishedPhotoBeforePullingDownStillClosesCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
            "--preview-notebook-merge", "--preview-post-publication", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let menu = app.buttons["maptalk.editable-post.publication"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        menu.tap()
        app.buttons["Publish Publicly"].firstMatch.tap()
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
        let left = marker("Coffee stop"), right = marker("Weekend")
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
    func testPageDotsReachTheDraftAndReturnToTheSameSavedEntry() throws {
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
        let saved = app.buttons.matching(identifier: "maptalk.editable-post.read-title")
            .matching(NSPredicate(format: "label == %@", "Coffee stop")).firstMatch
        let dots = app.descendants(matching: .any).matching(identifier: "maptalk.editable-post.page-control").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(dots.waitForExistence(timeout: 4), app.debugDescription)
        dots.coordinate(withNormalizedOffset: .init(dx: 0.26, dy: 0.5)).tap()
        XCTAssertTrue(app.textFields["maptalk.editable-post.title"].firstMatch.waitForExistence(timeout: 4))
        dots.coordinate(withNormalizedOffset: .init(dx: 0.74, dy: 0.5)).tap()
        XCTAssertTrue(saved.waitForExistence(timeout: 4))
        // The selected draft exposes its editor only after the scrub settles;
        // merely moving the visible scroll position is not enough.
        let current = dots.coordinate(withNormalizedOffset: .init(dx: 0.76, dy: 0.5))
        let draft = dots.coordinate(withNormalizedOffset: .init(dx: 0.19, dy: 0.5))
        current.press(forDuration: 0.55, thenDragTo: draft, withVelocity: .slow, thenHoldForDuration: 0.12)
        XCTAssertTrue(app.textFields["maptalk.editable-post.title"].firstMatch.waitForExistence(timeout: 4))
    }
}
#endif
