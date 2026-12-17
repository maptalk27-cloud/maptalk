import XCTest

#if targetEnvironment(simulator)
final class MapNotebookCollectionGestureUITests: XCTestCase {
    @MainActor
    func testTappingFolderTitleRenamesOnlyTheCollection() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let marker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 10))
        marker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)).tap()
        let heading = app.buttons["maptalk.post-folder.title"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        let members = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maptalk.post-folder.post."))
        let labels = Set(members.allElementsBoundByAccessibilityElement.map(\.label))
        XCTAssertEqual(labels, Set(["Boardwalk", "Trail"]))

        heading.tap()
        let input = app.textFields["maptalk.post-folder.title"]
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "Weekend")
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Weekend".count) + "Road trip\n")
        let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Road trip"), object: heading)
        XCTAssertEqual(XCTWaiter.wait(for: [renamed], timeout: 4), .completed)
        XCTAssertEqual(Set(members.allElementsBoundByAccessibilityElement.map(\.label)), labels)
    }

    @MainActor
    func testHoldingFolderAndTileEntersMapEditingInPlace() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let done = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 4))
        let marker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 4))
        let heading = app.buttons["maptalk.post-folder.title"]
        let picture = CGVector(dx: 0.5, dy: 0.38)
        marker.coordinate(withNormalizedOffset: picture).press(forDuration: 0.85)
        XCTAssertTrue(done.waitForExistence(timeout: 4))
        XCTAssertFalse(heading.exists || app.keyboards.firstMatch.exists)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 4))
        marker.coordinate(withNormalizedOffset: picture).tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "maptalk.post-folder.post.")).firstMatch
        tile.press(forDuration: 0.7)
        XCTAssertTrue(done.waitForExistence(timeout: 4))
        XCTAssertTrue(heading.exists, "Organizing keeps the folder open")
    }

    @MainActor
    func testDropIntoCollectionHandsOffToTheCommittedMosaic() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "--preview-notebook-merge", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let single = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Coffee stop")).firstMatch
        let folder = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.mock-post.marker.", "Weekend")).firstMatch
        XCTAssertTrue(single.waitForExistence(timeout: 10) && folder.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["maptalk.editable-post.finish-map-edit"].waitForExistence(timeout: 4))
        XCTAssertEqual(folder.value as? String, "2 entries")
        let picture = CGVector(dx: 0.5, dy: 0.38)
        // Land off-center: a precise bullseye would also pass with the old 15pt trigger.
        let landing = folder.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: picture.dy))
        single.coordinate(withNormalizedOffset: picture).press(forDuration: 0.2,
            thenDragTo: landing, withVelocity: .slow, thenHoldForDuration: 0.12)
        let landed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "3 entries"), object: folder)
        XCTAssertEqual(XCTWaiter.wait(for: [landed], timeout: 5), .completed)
        XCTAssertFalse(single.exists)
        folder.coordinate(withNormalizedOffset: picture).tap()
        let inside = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
            "maptalk.post-folder.post.", "Coffee stop")).firstMatch
        XCTAssertTrue(inside.waitForExistence(timeout: 4))
    }

    @MainActor
    func testCollectionDismissesOnMapTapReopensAtMarkerAndKeepsAnInsideDrop() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--map-recommendation-preview", "--map-inline-post-preview",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        // Use the demo collection already framed by the launch preview; never
        // create entries, erase fixtures, or assume the user's example has a particular title.
        let groups = app.buttons.matching(NSPredicate(format:
            "identifier BEGINSWITH %@ AND value ENDSWITH %@", "maptalk.mock-post.marker.", " entries"))
        // MapKit exposes a visible SwiftUI annotation through its map accessibility
        // proxy. XCTest's isHittable can be false even when a physical tap works.
        let withinMap = { (el: XCUIElement) -> Bool in
            let rect = el.frame
            return rect.width > 0 && rect.height > 0 && app.frame.contains(CGPoint(x: rect.midX, y: rect.midY))
        }
        let visible = NSPredicate { _, _ in groups.allElementsBoundByAccessibilityElement.contains(where: withinMap) }
        let ready = XCTNSPredicateExpectation(predicate: visible, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed)
        let firstGroup = try XCTUnwrap(groups.allElementsBoundByAccessibilityElement.first(where: withinMap))
        let marker = app.buttons[firstGroup.identifier]
        let originalCount = try XCTUnwrap(marker.value as? String)
        let originalFrame = marker.frame
        func assertMarkerRestored(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(marker.waitForExistence(timeout: 4), file: file, line: line)
            XCTAssertEqual(marker.value as? String, originalCount, file: file, line: line)
            XCTAssertEqual(marker.frame.midX, originalFrame.midX, accuracy: 3, file: file, line: line)
            XCTAssertEqual(marker.frame.midY, originalFrame.midY, accuracy: 3, file: file, line: line)
        }
        let title = app.buttons["maptalk.post-folder.title"]
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                     "maptalk.post-folder.post."))
        let center = CGVector(dx: 0.5, dy: 0.45)
        marker.coordinate(withNormalizedOffset: center).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(marker.waitForNonExistence(timeout: 4),
                      "Opening a folder replaces its map pin; there must not be a second tappable copy.")
        XCTAssertFalse(app.buttons["maptalk.post-folder.add"].exists)
        XCTAssertFalse(app.buttons["maptalk.post-folder.close"].exists)
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 4))
        let firstCoverLeading = tiles.firstMatch.frame.minX + (78 - 60) / 2
        XCTAssertEqual(title.frame.minX, firstCoverLeading, accuracy: 3, "Align the title with the first cover")
        XCTAssertLessThanOrEqual(title.frame.maxY, tiles.firstMatch.frame.minY, "The title is above the icons")

        // Use the map gutter outside the entire grid, not one of its empty cells.
        let controls = try app.snapshot().children.flatMap(buttonRects)
        let candidates = [0.60, 0.67, 0.52].flatMap { y in
            [0.08, 0.92].map { x in app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        }
        let blank = try XCTUnwrap(candidates.first { point in
            !controls.contains { $0.contains(point.screenPoint) }
        }, "No unobstructed map edge was available")
        blank.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
        assertMarkerRestored()

        marker.coordinate(withNormalizedOffset: center).tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        let tile = tiles.firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 4))
        let originalTile = app.buttons[tile.identifier]
        // Cross the drag threshold, but keep both ends strictly inside the
        // same tile. Release must cancel extraction, not split the collection.
        let rect = originalTile.frame
        XCTAssertGreaterThan(rect.width, 20)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: rect.minX - app.frame.minX + rect.width * 0.28,
                                               dy: rect.minY - app.frame.minY + rect.height * 0.42))
        let end = origin.withOffset(CGVector(dx: rect.minX - app.frame.minX + rect.width * 0.72,
                                             dy: rect.minY - app.frame.minY + rect.height * 0.42))
        start.press(forDuration: 0.65, thenDragTo: end)
        XCTAssertTrue(app.buttons["maptalk.editable-post.finish-map-edit"].waitForExistence(timeout: 4),
                      "A real lift must have entered organize mode")
        XCTAssertTrue(title.exists)
        XCTAssertTrue(originalTile.exists)
        XCTAssertFalse(marker.exists, "Dropping back into the grid must not reveal a duplicate source icon")
        blank.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
        assertMarkerRestored()
        let organizing = app.buttons["maptalk.editable-post.finish-map-edit"]
        XCTAssertTrue(organizing.exists, "Closing the folder leaves the map in organize mode")
        blank.tap()
        XCTAssertTrue(organizing.waitForNonExistence(timeout: 4),
                      "A second empty-map tap finishes organizing")

        // A stationary hold enters editing without moving or opening the group.
        marker.coordinate(withNormalizedOffset: center).press(forDuration: 0.65)
        XCTAssertTrue(organizing.waitForExistence(timeout: 4))
        XCTAssertFalse(title.exists)
        organizing.tap()
        XCTAssertTrue(organizing.waitForNonExistence(timeout: 4))
        assertMarkerRestored()
    }

    private func buttonRects(_ snapshot: any XCUIElementSnapshot) -> [CGRect] {
        (snapshot.elementType == .button ? [snapshot.frame.insetBy(dx: -5, dy: -5)] : [])
            + snapshot.children.flatMap(buttonRects)
    }
}
#endif
