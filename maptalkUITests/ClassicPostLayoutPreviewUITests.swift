import XCTest

#if DEBUG && targetEnvironment(simulator)
final class ClassicPostLayoutPreviewUITests: XCTestCase {
    @MainActor
    func testCompactDraftClosesFromAlbum() { checkCompactPull(offset: 125) }

    @MainActor
    func testCompactDraftClosesFromTitle() { checkCompactPull(offset: 0) }

    @MainActor
    func testTypedTitleCanCollapseThenDismiss() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--preview-empty-map"]
        app.launch()
        defer { app.terminate() }
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        title.typeText(" Morning")
        XCTAssertTrue((title.value as? String)?.contains("Morning") == true)
        XCTAssertLessThan(title.frame.midY, app.frame.height * 0.4)
        func pull() {
            let grip = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: app.frame.midX, dy: title.frame.minY - 8))
            grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(.init(dx: 0, dy: min(app.frame.height * 0.55, app.frame.maxY - grip.screenPoint.y - 22))),
                       withVelocity: .fast, thenHoldForDuration: 0)
        }
        pull()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertGreaterThan(title.frame.midY, app.frame.height * 0.4)
        pull()
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
    }

    @MainActor
    func testGrabberClosesAfterCancelledCardLift() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--preview-empty-map"]
        app.launch()
        defer { app.terminate() }
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let header = origin.withOffset(.init(dx: app.frame.midX, dy: title.frame.midY))
        let grip = origin.withOffset(.init(dx: app.frame.midX, dy: title.frame.minY - 15))
        header.press(forDuration: 0.55, thenDragTo: header.withOffset(.init(dx: 0, dy: 55)))
        XCTAssertTrue(title.exists)
        grip.press(forDuration: 0.06, thenDragTo: grip.withOffset(.init(dx: 0, dy: app.frame.maxY - grip.screenPoint.y - 20)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
    }

    @MainActor
    private func checkCompactPull(offset: CGFloat) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--compare-f-three", "--nine-photos"]
        app.launch()
        defer { app.terminate() }
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: app.frame.midX, dy: title.frame.midY + offset))
        // A short pull may rebound on a native sheet. It must never block the next pull.
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(.init(dx: 0, dy: 150)), withVelocity: .default, thenHoldForDuration: 0)
        if title.waitForNonExistence(timeout: 1) { return }
        let bottom = start.withOffset(.init(dx: 0, dy: app.frame.maxY - start.screenPoint.y - 20))
        start.press(forDuration: 0.06, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(title.waitForNonExistence(timeout: 3))
    }

    @MainActor
    func testCheckInsStaysAtEditorBottom() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--preview-empty-map"]
        app.launch()
        defer { app.terminate() }
        let add = app.buttons["maptalk.editable-post.add-bubble"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        let resting = add.frame.midY
        XCTAssertGreaterThan(resting, app.frame.maxY - 100)
        app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
        app.typeText(" One more line")
        XCTAssertTrue(add.isHittable)
        // XCTest's keyboard frame can exclude the QuickType row.
        let gap = keyboard.frame.minY - add.frame.maxY
        XCTAssertTrue((-2...50).contains(gap))
        let typing = add.frame.midY
        app.typeText("\nAnother line")
        XCTAssertEqual(add.frame.midY, typing, accuracy: 2)
        let title = app.textFields["maptalk.editable-post.title"].firstMatch
        func pullDown(from y: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: app.frame.midX, dy: y))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(.init(dx: 0, dy: min(app.frame.height * 0.55, app.frame.maxY - y - 22))), withVelocity: .fast, thenHoldForDuration: 0)
        }
        pullDown(from: title.frame.minY - 8)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
        XCTAssertGreaterThan(title.frame.midY, app.frame.height * 0.4)
        XCTAssertEqual(add.frame.midY, resting, accuracy: 16)
        XCTAssertFalse(app.buttons["Discard Changes"].exists)
        pullDown(from: title.frame.midY + 36)
        XCTAssertTrue(add.waitForNonExistence(timeout: 4), "Pulling from the caption should dismiss the compact draft")
        XCTAssertFalse(title.exists)
    }

    @MainActor
    func testLongPressCanRemoveMapWithoutRemovingPost() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let capsule = app.buttons["maptalk.editable-post.read-bubble"].firstMatch
        XCTAssertTrue(capsule.waitForExistence(timeout: 10))
        capsule.press(forDuration: 0.8)
        app.buttons["Remove Map"].firstMatch.tap()
        app.alerts.buttons["Cancel"].tap()
        capsule.press(forDuration: 0.8)
        app.buttons["Remove Map"].firstMatch.tap()
        app.alerts.buttons["Remove Map"].tap()
        XCTAssertTrue(app.buttons["maptalk.editable-post.add-bubble"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOptionalMapStartsEmptyAndCanReturnToEmpty() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--preview-empty-map",
                               "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let add = app.buttons["maptalk.editable-post.add-bubble"].firstMatch
        let back = app.buttons["map-journey-exit"].firstMatch
        let confirm = app.buttons["inline-bubble.confirm"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        XCTAssertFalse(back.exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                                  "inline-bubble.member.", "Select ")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        let id = row.identifier
        row.tap()
        confirm.tap()
        app.buttons["maptalk.editable-post.read-bubble"].firstMatch.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        let pin = app.descendants(matching: .any)["post-map.check-in." + String(id.dropFirst("inline-bubble.member.".count))].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.press(forDuration: 0.8)
        app.buttons["Remove Place (1 check-in)"].firstMatch.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    @MainActor
    func testBubblePickerUsesArchiveToolsAndKeepsSelectionAcrossSearch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        let pencil = app.buttons["maptalk.editable-post.read-bubble"].firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 12))
        pencil.tap()
        app.buttons["post-map.import"].tap()
        let search = app.textFields["inline-bubble.search"].firstMatch
        let filters = app.buttons["inline-bubble.filters"].firstMatch
        XCTAssertTrue(search.exists && filters.isHittable)
        XCTAssertFalse(app.buttons["inline-bubble.member.00000000-0000-0000-0000-000000009122"].exists, "Posts are not new candidates.")
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "inline-bubble.member.", "Select ")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let id = String(first.identifier.dropFirst("inline-bubble.member.".count))
        let selected = app.buttons["inline-bubble.member." + id].firstMatch
        selected.tap()
        XCTAssertEqual(selected.value as? String, "3")
        let appearance = XCTAttachment(screenshot: app.screenshot())
        appearance.name = "Bubble picker – archive search and selection"
        appearance.lifetime = .keepAlways
        add(appearance)
        search.tap()
        search.typeText("no-match-uuid\n")
        XCTAssertTrue(app.staticTexts["No matching memories"].firstMatch.waitForExistence(timeout: 4))
        app.buttons["inline-bubble.confirm"].tap()
        XCTAssertTrue(app.buttons["inline-bubble.confirm"].waitForNonExistence(timeout: 5))
        app.buttons["post-map.import"].tap()
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertEqual(selected.value as? String, "3")
        filters.tap()
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show '")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.tap()
        XCTAssertEqual(selected.value as? String, "3")
    }

    @MainActor
    func testThumbnailPreviewsInlineWithoutSelectingAndEmptyVisitsDoNotExpand() {
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--preview-empty-map", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        app.buttons["maptalk.editable-post.add-bubble"].firstMatch.tap()
        let base = "00000000-0000-0000-0000-00000000"
        let empty = app.buttons["inline-bubble.preview." + base + "9201"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 6))
        XCTAssertFalse(empty.isEnabled)
        let video = app.buttons["inline-bubble.preview." + base + "6013"].firstMatch
        XCTAssertGreaterThan(video.frame.width, app.frame.width * 0.6)
        video.coordinate(withNormalizedOffset: .init(dx: 0.42, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["inline-bubble.confirm"].exists)
        XCTAssertFalse(app.buttons["inline-bubble.confirm"].isEnabled)
        XCTAssertFalse(app.buttons["map-journey-exit"].exists)
        let content = app.descendants(matching: .any)["inline-bubble.media." + base + "6013"].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 5))
        let select = app.buttons["inline-bubble.member." + base + "6013"].firstMatch
        select.tap()
        XCTAssertEqual(select.value as? String, "1")
        XCTAssertTrue(content.exists)
        video.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(content.waitForNonExistence(timeout: 4))
    }

    @MainActor
    func testCurrentCheckInRemovalAndUndoKeepOtherVisitAtSamePlace() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--preview-repeat-visit", "-AppleLanguages", "(en)"]
        app.launch()
        defer { app.terminate() }
        app.buttons["maptalk.editable-post.read-bubble"].firstMatch.tap()
        let remove = app.buttons["post-map.remove-visit"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        remove.tap()
        let undo = app.buttons["post-map.undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        undo.tap()
        app.buttons["post-map.import"].tap()
        let prefix = "inline-bubble.member.00000000-0000-0000-0000-00000000"
        XCTAssertEqual(app.buttons[prefix + "9202"].firstMatch.value as? String, "1")
        XCTAssertEqual(app.buttons[prefix + "9203"].firstMatch.value as? String, "2")
        app.buttons["Cancel"].tap()
        // Reopen on the first visit; remove just that card and inspect the remaining selection.
        app.buttons["map-journey-exit"].tap()
        app.buttons["maptalk.editable-post.read-bubble"].firstMatch.tap()
        remove.tap()
        app.buttons["post-map.import"].tap()
        XCTAssertEqual(app.buttons[prefix + "9202"].firstMatch.value as? String, "")
        XCTAssertEqual(app.buttons[prefix + "9203"].firstMatch.value as? String, "1")
    }

    @MainActor
    func testSamePrivateGridSurvivesExpansionAndCollapse() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "--compare-f-three", "--nine-photos"]
        app.launch()
        defer { app.terminate() }
        let menu = app.buttons["maptalk.editable-post.publication"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        let photo = app.descendants(matching: .any)["post-matrix.gallery.photo.2"].firstMatch
        let grids = app.collectionViews.matching(NSPredicate(format: "identifier BEGINSWITH 'album-grid-instance.'"))
        let grid = grids.containing(.any, identifier: "post-matrix.gallery.photo.2").firstMatch
        let id = grid.identifier
        let initialGrid = grid.frame
        let initial = photo.frame
        let top = menu.frame.minY
        let ninth = app.descendants(matching: .any)["post-matrix.gallery.photo.8"].firstMatch
        XCTAssertFalse(ninth.exists && ninth.isHittable)
        for distance in [-0.35, 0.42] {
            let grip = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: app.frame.midX, dy: menu.frame.minY - 5))
            grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(.init(dx: 0, dy: distance * app.frame.height)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertEqual(grid.identifier, id)
            // XCTest reports window coordinates, including the sheet's native scale.
            let scale = grid.frame.width / initialGrid.width
            XCTAssertEqual(photo.frame.width / scale, initial.width, accuracy: 1)
            XCTAssertEqual((photo.frame.minX - grid.frame.minX) / scale, initial.minX - initialGrid.minX, accuracy: 1)
            XCTAssertEqual(ninth.exists && ninth.isHittable, distance < 0)
            if distance < 0 { XCTAssertLessThan(menu.frame.minY, top - 80) }
            else { XCTAssertEqual(photo.frame.minY, initial.minY, accuracy: 2) }
        }
        app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch.tap()
        app.typeText("hello")
        XCTAssertTrue((app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch.value as? String)?.contains("hello") == true)
    }

    /// Compare the production multi-page sheet to F before touching either caption.
    @MainActor
    func testCompactThreePhotoGeometryMatchesFBeforeFocus() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let common = ["--mock-data", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        defer { app.terminate() }
        func frames(_ args: [String], ready: String) -> [CGRect] {
            app.launchArguments = common + args
            app.launch()
            XCTAssertTrue(app.buttons[ready].firstMatch.waitForExistence(timeout: 15))
            return (0..<3).map { index in
                let cell = app.descendants(matching: .any)["post-matrix.gallery.photo.\(index)"].firstMatch
                XCTAssertTrue(cell.waitForExistence(timeout: 5))
                return cell.frame
            }
        }
        let matrix = frames(["--post-state-design-matrix", "--post-studio-album", "--studio-text", "2",
                             "--studio-photos", "3"], ready: "post-matrix.publication")
        app.terminate()
        let notebook = frames(["--classic-post-layout-preview", "--compare-f-three"],
                              ready: "maptalk.editable-post.publication")
        XCTAssertTrue(app.descendants(matching: .any)["maptalk.editable-post.page-control"].firstMatch.exists)
        for (a, b) in zip(matrix, notebook) {
            XCTAssertGreaterThan(a.width, 1)
            XCTAssertEqual(a.width, b.width, accuracy: 1)
            XCTAssertEqual(a.height, b.height, accuracy: 1)
            XCTAssertEqual(a.minX, b.minX, accuracy: 1)
            XCTAssertEqual(a.minY, b.minY, accuracy: 1)
        }
    }

    /// Real editor/reader and their menus; only the store and the two photos are fixtures.
    @MainActor
    func testDraftKeepsBubbleAfterCancellingShareAndDelete() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--classic-post-layout-preview", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func button(_ key: String) -> XCUIElement {
            app.buttons["maptalk.editable-post." + key].firstMatch
        }
        let menu = button("publication")
        let read = button("read-bubble")
        let pencil = button("edit-bubble")
        XCTAssertTrue(menu.waitForExistence(timeout: 12))
        XCTAssertTrue(read.isHittable && !pencil.exists, "The map is the single entry point.")
        XCTAssertFalse(app.buttons["Save changes"].exists)
        XCTAssertTrue(button("add-photos").isHittable)
        menu.tap()
        app.buttons["Friends"].firstMatch.tap()
        app.alerts.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(read.waitForExistence(timeout: 5))
        XCTAssertTrue(read.label.contains("2 memories"))
        XCTAssertTrue(!pencil.exists && button("add-photos").isHittable)
        app.buttons["Post options"].firstMatch.tap()
        app.buttons["Delete"].firstMatch.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        cancel.tap()
        XCTAssertTrue(read.isHittable)
    }
}
#endif
