import XCTest

#if DEBUG && targetEnvironment(simulator)
final class PostStateDesignMatrixUITests: XCTestCase {
    @MainActor
    func testFDragOnlyPhotoToRemoveAndUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix", "--post-studio-album",
                               "--studio-photos", "1", "--studio-text", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let first = app.descendants(matching: .any)["post-matrix.gallery.photo.0"].firstMatch
        let bubble = app.buttons["Open Bubble, 2 places"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8) && first.isHittable)
        XCTAssertTrue(bubble.isHittable)
        let original = first.value as? String
        let bin = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.midX, dy: bubble.frame.midY))
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.30, thenDragTo: bin, withVelocity: .default, thenHoldForDuration: 0)
        let undo = app.buttons["post-matrix.gallery.undo-remove"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        XCTAssertFalse(first.exists)
        undo.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        XCTAssertEqual(first.value as? String, original)
        XCTAssertFalse(app.descendants(matching: .any)["post-matrix.gallery.remove-target"].firstMatch.exists)
    }

    @MainActor
    func testFShortHoldReordersWithoutOpeningViewer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix", "--post-studio-album",
                               "--studio-photos", "3", "--studio-text", "1"]
        app.launch()
        defer { app.terminate() }
        let all = app.descendants(matching: .any)
        let first = all["post-matrix.gallery.photo.0"].firstMatch
        let last = all["post-matrix.gallery.photo.2"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 8))
        let original = last.value as? String
        last.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.30, thenDragTo: first.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertEqual(first.value as? String, original)
        XCTAssertFalse(app.buttons["post-matrix.viewer.close"].exists)
        first.tap()
        XCTAssertTrue(app.buttons["post-matrix.viewer.close"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testInlineAlbumOpensPickerFromNextGridSlot() {
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix", "--post-studio-album",
                               "--studio-text", "1", "--studio-photos", "2",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let add = app.buttons["post-matrix.gallery.add"]
        let lastPhoto = app.descendants(matching: .any).matching(identifier: "post-matrix.gallery.photo.1").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8) && lastPhoto.isHittable)
        XCTAssertTrue(add.frame.minY >= lastPhoto.frame.maxY - 1 ||
                      (abs(add.frame.midY - lastPhoto.frame.midY) <= 2 && add.frame.minX >= lastPhoto.frame.maxX - 1))
        add.tap()
        XCTAssertTrue(app.navigationBars["Photos"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testGalleryDraftPhotoReorderAndRemoval() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        func tile(_ index: Int) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "post-matrix.gallery.photo.\(index)").firstMatch
        }
        let first = tile(0)
        XCTAssertTrue(first.waitForExistence(timeout: 8) && first.isHittable)
        XCTAssertEqual(first.value as? String, "falls")
        XCTAssertEqual(tile(2).value as? String, "flowers")
        tile(2).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.65,
                   thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)),
                   withVelocity: .slow, thenHoldForDuration: 0.25)
        let reordered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "flowers"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [reordered], timeout: 4), .completed,
                       "Dragging the third thumbnail to the first position must reorder this draft.")
        XCTAssertEqual(tile(1).value as? String, "falls")

        first.press(forDuration: 0.85)
        let replace = app.buttons["Replace photo"].firstMatch
        let remove = app.buttons["Remove photo"].firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 4))
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        XCTAssertTrue(replace.waitForNonExistence(timeout: 4))
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        remove.tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "falls"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 4), .completed)
        XCTAssertTrue(first.label.contains("of 4"))
        XCTAssertFalse(tile(4).exists)

        let publication = app.buttons["post-matrix.publication"].firstMatch
        publication.tap()
        XCTAssertEqual(publication.label, "Published")
        first.press(forDuration: 0.85)
        XCTAssertFalse(replace.exists || remove.exists, "Published thumbnails must be read-only.")
        XCTAssertFalse(app.buttons["post-matrix.gallery.add"].exists)
    }

    @MainActor
    func testGalleryBubbleStaysPutAcrossPublicationAndWithdrawal() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let bubble = app.buttons["Open Bubble, 2 places"].firstMatch
        let edit = app.buttons["Edit Bubble"].firstMatch
        let like = app.buttons["Like"].firstMatch
        let comments = app.buttons["Comments"].firstMatch
        let publication = app.buttons["post-matrix.publication"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 8) && bubble.isHittable)
        XCTAssertEqual(publication.label, "Publish")
        XCTAssertTrue(edit.isHittable)
        XCTAssertFalse(like.exists || comments.exists)
        let original = bubble.frame

        func checkBubble(_ state: String) {
            XCTAssertTrue(bubble.isHittable, state)
            let frame = bubble.frame
            XCTAssertEqual(frame.minX, original.minX, accuracy: 1, state)
            XCTAssertEqual(frame.minY, original.minY, accuracy: 1, state)
            XCTAssertEqual(frame.width, original.width, accuracy: 1, state)
            XCTAssertEqual(frame.height, original.height, accuracy: 1, state)
        }

        publication.tap()
        XCTAssertTrue(like.waitForExistence(timeout: 4) && like.isHittable)
        XCTAssertTrue(comments.isHittable)
        XCTAssertFalse(edit.exists)
        checkBubble("Published")

        publication.tap()
        app.buttons["Unpublish"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 4) && edit.isHittable)
        XCTAssertFalse(like.exists || comments.exists)
        checkBubble("Withdrawn")
    }

    @MainActor
    func testDesignSwitchKeepsPostAndPublicationState() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix", "--post-studio-waterfront",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        func publication(_ state: String) -> XCUIElement {
            app.buttons.matching(identifier: "post-matrix.publication")
                .matching(NSPredicate(format: "label == %@", state)).firstMatch
        }
        let title = "Last light on the water"
        let visibleTitle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR value == %@", title, title)).firstMatch

        func capture(_ label: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = label
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let page = app.buttons["A · Page"]
        XCTAssertTrue(page.waitForExistence(timeout: 8))
        XCTAssertTrue(page.isSelected)
        XCTAssertTrue(publication("Publish").waitForExistence(timeout: 4))
        capture("A · Page — private")
        let roll = app.buttons["B · Roll"]
        roll.tap()
        XCTAssertTrue(publication("Publish").waitForExistence(timeout: 4))
        XCTAssertTrue(roll.isSelected)
        capture("B · Roll — private")
        publication("Publish").tap()
        XCTAssertTrue(publication("Published").waitForExistence(timeout: 4))
        let dispatch = app.buttons["C · Dispatch"]
        dispatch.tap()
        XCTAssertTrue(dispatch.isSelected)
        XCTAssertTrue(visibleTitle.waitForExistence(timeout: 4))
        XCTAssertTrue(publication("Published").isHittable)
        capture("C · Dispatch — published")

        publication("Published").tap()
        app.buttons["Unpublish"].firstMatch.tap()
        XCTAssertTrue(publication("Publish").waitForExistence(timeout: 4))
        capture("C · Dispatch — private compose dock")
        page.tap()
        XCTAssertTrue(publication("Publish").waitForExistence(timeout: 4))
        XCTAssertTrue(visibleTitle.waitForExistence(timeout: 4))
    }
    @MainActor
    func testGalleryOpensSystemPickerDirectlyAndKeepsPhotosWhenPublished() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--post-state-design-matrix",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let gallery = app.buttons["D · Gallery"]
        let addPhoto = app.buttons["post-matrix.gallery.add"]
        let tiles = app.descendants(matching: .any)
        let firstPhoto = tiles["post-matrix.gallery.photo.0"].firstMatch
        let secondPhoto = tiles["post-matrix.gallery.photo.1"].firstMatch
        let thirdPhoto = tiles["post-matrix.gallery.photo.2"].firstMatch
        let fourthPhoto = tiles["post-matrix.gallery.photo.3"].firstMatch
        let titleInput = app.descendants(matching: .any)["post-matrix.gallery.title.input"].firstMatch
        let bodyPreview = app.buttons["post-matrix.gallery.body.preview"].firstMatch
        let bodyInput = app.descendants(matching: .any)["post-matrix.gallery.body.input"].firstMatch
        func publication(_ state: String) -> XCUIElement {
            app.buttons.matching(identifier: "post-matrix.publication")
                .matching(NSPredicate(format: "label == %@", state)).firstMatch
        }

        XCTAssertTrue(gallery.waitForExistence(timeout: 8) && gallery.isSelected)
        XCTAssertTrue(firstPhoto.waitForExistence(timeout: 5))
        XCTAssertTrue(firstPhoto.label.contains("of 5"))
        XCTAssertFalse(app.staticTexts["5 photos"].exists)
        XCTAssertTrue(titleInput.isHittable && bodyPreview.isHittable)
        XCTAssertFalse(bodyInput.exists)
        XCTAssertTrue(addPhoto.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "D · Gallery — five photos before publication"
        shot.lifetime = .keepAlways
        add(shot)
        addPhoto.tap()

        // One tap must present the system picker, not an app-level source menu.
        // Wait for the remote picker to report screen (not service-local) frames
        // before tapping Cancel. This doesn't require photos or library access.
        let photos = app.navigationBars["Photos"]
        let cancel = photos.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
        var last = CGRect.null
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard photos.exists, cancel.exists else { return false }
            let frame = cancel.frame, bar = photos.frame
            guard frame.height > 0, bar.minY >= frame.height, bar.contains(frame) else { return false }
            defer { last = frame }
            return last == frame
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        cancel.tap()
        XCTAssertTrue(photos.waitForNonExistence(timeout: 5))

        let compactTile = firstPhoto.frame
        let compactHeaderY = publication("Publish").frame.midY
        XCTAssertGreaterThan(compactHeaderY, app.frame.midY - 35)
        XCTAssertLessThan(compactHeaderY, app.frame.midY + 100)
        XCTAssertGreaterThanOrEqual(compactTile.width, app.frame.width * 0.25)
        XCTAssertEqual(compactTile.height, compactTile.width, accuracy: 2)
        XCTAssertEqual(secondPhoto.frame.minY, compactTile.minY, accuracy: 2)
        XCTAssertGreaterThanOrEqual(secondPhoto.frame.minX, compactTile.maxX - 1)
        XCTAssertEqual(thirdPhoto.frame.minY, compactTile.minY, accuracy: 2)
        XCTAssertGreaterThanOrEqual(thirdPhoto.frame.minX, secondPhoto.frame.maxX - 1)
        XCTAssertEqual(thirdPhoto.frame.width, compactTile.width, accuracy: 2)
        XCTAssertEqual(fourthPhoto.frame.minX, compactTile.minX, accuracy: 2)
        XCTAssertGreaterThanOrEqual(fourthPhoto.frame.minY, compactTile.maxY - 1)
        publication("Publish").tap()
        XCTAssertTrue(publication("Published").waitForExistence(timeout: 4))
        XCTAssertFalse(addPhoto.exists)
        XCTAssertTrue(firstPhoto.label.contains("of 5"))
        XCTAssertFalse(titleInput.exists || bodyPreview.exists || bodyInput.exists)
        XCTAssertEqual(firstPhoto.frame.width, compactTile.width, accuracy: 2)
        XCTAssertEqual(firstPhoto.frame.height, compactTile.height, accuracy: 2)
        let title = app.staticTexts["post-matrix.title"].firstMatch
        XCTAssertEqual(title.label, "A weekend outside")
        let body = app.staticTexts["post-matrix.gallery.body"].firstMatch
        XCTAssertTrue(body.exists && body.label.contains("We took the long way home"))
        XCTAssertLessThanOrEqual(title.frame.maxY, body.frame.minY + 1)
        XCTAssertLessThanOrEqual(body.frame.maxY, firstPhoto.frame.minY + 1,
                                 "Publishing must retain the title and body above the gallery.")
        firstPhoto.tap()
        let viewerClose = app.buttons["post-matrix.viewer.close"].firstMatch
        XCTAssertTrue(viewerClose.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Remove photo"].exists)
        viewerClose.tap()
        publication("Published").tap()
        app.buttons["Unpublish"].firstMatch.tap()
        XCTAssertTrue(addPhoto.waitForExistence(timeout: 4) && addPhoto.isHittable)
        XCTAssertTrue(firstPhoto.label.contains("of 5"))
        XCTAssertTrue(titleInput.isHittable && bodyPreview.isHittable)
        XCTAssertLessThanOrEqual(bodyPreview.frame.maxY, firstPhoto.frame.minY + 1)
        bodyPreview.tap()
        let largeHeaderLimit = app.frame.minY + app.frame.height * 0.24
        let largeHeader = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            titleInput.isHittable && titleInput.frame.midY < largeHeaderLimit
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [largeHeader], timeout: 5), .completed)
        XCTAssertTrue(bodyInput.waitForExistence(timeout: 4))
        // No second tap: the compact preview must expand *and* focus the real
        // inline field. typeText will fail if it doesn't own keyboard focus.
        bodyInput.typeText("!")
        XCTAssertFalse(app.navigationBars["Edit note"].exists)
        XCTAssertTrue(publication("Publish").isHittable, "Typing shouldn't replace the card with an editor.")
        publication("Publish").tap()
        XCTAssertTrue(publication("Published").waitForExistence(timeout: 4))
        XCTAssertTrue(body.label.contains("!"), "Publishing must retain the inline change.")
    }
}
#endif
