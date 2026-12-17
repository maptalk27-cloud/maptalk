#if targetEnvironment(simulator)
import XCTest

final class ProfileBTests: XCTestCase {
    @MainActor
    func testOverviewPOIPinDoesNotMoveMapOnTapOrClose() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "--profile-map-camera-fixture"]
        app.launch()
        let overview = app.buttons["profile-a.return-list"]
        if !overview.waitForExistence(timeout: 2) {
            let map = app.buttons["profile-b.open-map"]
            XCTAssertTrue(map.waitForExistence(timeout: 8))
            map.tap()
        }
        XCTAssertTrue(overview.waitForExistence(timeout: 5))

        let pin = app.buttons["profile-a.pin.poi:00000000-0000-0000-0000-000000007002"]
        let reference = app.buttons["profile-a.pin.poi:00000000-0000-0000-0000-000000007003"]
        let history = app.descendants(matching: .any)["owner-place.history-card"].firstMatch
        func settledPair(file: StaticString = #filePath, line: UInt = #line) throws -> [CGPoint] {
            var previous: [CGPoint]?
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard pin.exists, reference.exists else { previous = nil; return false }
                let frames = [pin.frame, reference.frame]
                guard frames.allSatisfy({ !$0.isEmpty && app.frame.intersects($0) }) else {
                    previous = nil; return false
                }
                let current = frames.map { CGPoint(x: $0.midX, y: $0.midY) }
                defer { previous = current }
                guard let previous else { return false }
                return zip(previous, current).allSatisfy { hypot($0.0.x - $0.1.x, $0.0.y - $0.1.y) < 1.5 }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 7), .completed, file: file, line: line)
            return try XCTUnwrap(previous, file: file, line: line)
        }
        func assertSameFraming(_ lhs: [CGPoint], _ rhs: [CGPoint], file: StaticString = #filePath, line: UInt = #line) {
            for (a, b) in zip(lhs, rhs) {
                XCTAssertEqual(a.x, b.x, accuracy: 3, file: file, line: line)
                XCTAssertEqual(a.y, b.y, accuracy: 3, file: file, line: line)
            }
            // Two distinct screen positions also catch an unintended zoom.
            XCTAssertGreaterThan(hypot(lhs[0].x - lhs[1].x, lhs[0].y - lhs[1].y), 50, file: file, line: line)
        }
        let original = try settledPair()
        pin.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        assertSameFraming(original, try settledPair())

        // Pan the exposed map while reading. Closing must preserve *this*
        // framing, not restore a snapshot from when the pin was tapped.
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.32))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.24))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        let moved = try settledPair()
        XCTAssertGreaterThan(abs(moved[0].y - original[0].y), 15)
        app.buttons["profile-a.focused-map.back"].tap()
        XCTAssertTrue(app.buttons["profile-a.return-list"].waitForExistence(timeout: 5))
        XCTAssertFalse(history.exists)
        assertSameFraming(moved, try settledPair())
    }

    @MainActor
    func testDemoCheckInLongPressOpensSharedEditorAndSavesFeeling() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.visit:"))
        let first = rows.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let row = app.buttons[first.identifier]
        row.press(forDuration: 0.8)
        let edit = app.buttons["Edit check-in"]
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        edit.tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Only me"].exists)
        XCTAssertTrue(app.buttons["Public"].exists)
        let choice = app.buttons["meh"].isSelected ? "solid" : "meh"
        app.buttons[choice].tap()
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 4))
        row.press(forDuration: 0.8)
        edit.tap()
        XCTAssertTrue(app.buttons[choice].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons[choice].isSelected)
    }

    @MainActor
    func testOwnSharedPostsOpenTheirOriginalBrowsingCardWithoutNotebookEdit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let posts = app.buttons["profile-b.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 8))
        posts.tap()
        // Nairobi photo, Kyoto video, stationary same-place video and
        // text-only Post. These all use the same real touch interaction.
        // Being their author does not turn either into a private notebook card.
        for suffix in ["009122", "009118", "043502", "043503"] {
            let id = "00000000-0000-0000-0000-000000" + suffix
            let row = app.revealPersonalPost(id)
            XCTAssertTrue((row.value as? String ?? "").contains("Published"))
            let title = row.label
            row.tap()
            let caption = app.descendants(matching: .any).matching(identifier: "experience.real.caption." + id).firstMatch
            XCTAssertTrue(caption.waitForExistence(timeout: 6), "The selected original Post must open.")
            XCTAssertEqual(caption.label, title)
            let count = app.buttons["experience.real.likes." + id].firstMatch
            let heart = app.buttons["experience.real.toggle-like." + id].firstMatch
            XCTAssertTrue(heart.waitForExistence(timeout: 4))
            XCTAssertTrue(count.exists)
            let before = try XCTUnwrap(Int(count.value as? String ?? ""))
            let label = heart.label
            let sheet = app.buttons["Sheet Grabber"].firstMatch
            let detent = sheet.value as? String
            let center = heart.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(.init(dx: center.midX - app.frame.minX, dy: center.midY - app.frame.minY)).tap()
            let expected = label == "Unlike post" ? before - 1 : before + 1
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", String(expected)), object: count)], timeout: 4), .completed)
            XCTAssertEqual(sheet.value as? String, detent, "A Like must never expand/collapse the card.")
            XCTAssertEqual(heart.frame.midY, center.midY, accuracy: 2)
            count.tap()
            XCTAssertTrue(app.navigationBars["Likes"].waitForExistence(timeout: 4))
            app.buttons["Done"].firstMatch.tap()
            XCTAssertEqual(sheet.value as? String, detent)
            heart.tap()
            XCTAssertEqual(count.value as? String, String(before))
            if id.hasSuffix("9122") {
                XCTAssertTrue(app.buttons["experience.real.comments." + id].firstMatch.exists)
            }
            XCTAssertFalse(app.buttons["maptalk.editable-post.edit-toggle"].exists)
            XCTAssertFalse(app.buttons["profile.post.edit-caption"].exists)
            XCTAssertFalse(app.textViews["post.caption.editor"].exists)
            let back = app.buttons["profile-a.focused-map.back"]
            XCTAssertTrue(back.isHittable)
            back.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 6))
            XCTAssertTrue(posts.isSelected)
        }
    }

    @MainActor
    func testSelectedPrivatePostUsesNotebookAndGuestCannotEdit() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let posts = app.buttons["profile-b.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 8))
        posts.tap()
        let search = app.textFields["profile-a.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 4))
        search.tap()
        search.typeText("MyMap\n")
        let privateRowID = "profile-b.row.post:00000000-0000-0000-0000-000000043505"
        let row = app.buttons[privateRowID]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse((row.value as? String ?? "").contains("Published"))
        let selectedCaption = row.label
        row.tap()
        let caption = app.buttons["maptalk.editable-post.read-caption"].firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 6))
        XCTAssertEqual(caption.label, selectedCaption, "A Post tap must open its own body, not the location cover.")
        let edit = app.buttons["maptalk.editable-post.edit-toggle"].firstMatch
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        XCTAssertTrue(app.buttons["maptalk.editable-post.add-photos"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch.exists)
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.isHittable)
        XCTAssertFalse(app.textViews["post.caption.editor"].exists)
        back.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 3) && row.isHittable && posts.isSelected)
        XCTAssertFalse(app.buttons["profile-a.return-list"].exists)
        row.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 4) && edit.isHittable,
                      "Returning must not leave an old sheet or editing selection in the way.")

        // The same account is signed in for Friend View; routing must honor the
        // browsing context, not infer edit permission from matching user IDs.
        app.terminate()
        app.launchArguments.append("--profile-b-friend")
        app.launch()
        let shared = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.post:")).firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons[privateRowID].exists)
        let sharedID = String(shared.identifier.dropFirst("profile-b.row.post:".count))
        shared.tap()
        let sharedCaption = app.descendants(matching: .any)["experience.real.caption." + sharedID].firstMatch
        XCTAssertTrue(sharedCaption.waitForExistence(timeout: 6))
        XCTAssertFalse(edit.exists)
        XCTAssertFalse(app.buttons["profile.post.edit-caption"].exists)
    }

    @MainActor
    func testCheckInRowOpensOneVisitAndTappingItsMapPinOpensOwnerPlaceHistory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let search = app.textFields["profile-a.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("Harbor\n")
        let earlier = app.buttons["profile-b.row.visit:00000000-0000-0000-0000-000000009203"]
        XCTAssertTrue(earlier.waitForExistence(timeout: 4))
        earlier.tap()
        let history = app.descendants(matching: .any)["owner-place.history-card"].firstMatch
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertFalse(history.exists, "Tapping a row still opens the selected check-in, not the place overview.")
        // The compact sheet leaves the actual landmark exposed. This exercises
        // the map annotation, not a second list tap or a test-only route.
        let pin = app.buttons["profile-a.pin.poi:00000000-0000-0000-0000-000000007002"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["saved-place.history-card"].firstMatch.exists)
        back.tap()
        XCTAssertTrue(earlier.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Harbor")
    }

    @MainActor
    func testSavedPlaceUsesHistoryCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let saved = app.buttons["profile-b.tab.saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.tap()
        let place = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.saved:")).firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        let rowID = place.identifier
        place.tap()
        let history = app.descendants(matching: .any)["saved-place.history-card"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Unsave place"].firstMatch.exists)
        XCTAssertFalse(app.buttons["maptalk.editable-post.edit-toggle"].exists)
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(app.buttons[rowID].waitForExistence(timeout: 5))
        XCTAssertTrue(saved.isSelected)
    }

    @MainActor
    func testCurrentPostPeriodStaysPinnedBelowSwitchableOwnerTabs() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let posts = app.buttons["profile-b.tab.post"]
        let avatar = app.buttons["profile-b.audience"]
        XCTAssertTrue(posts.waitForExistence(timeout: 8) && avatar.isHittable)
        posts.tap()
        let search = app.textFields["profile-a.search"]
        let filters = app.buttons["profile-a.filters"]
        let periods = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.post-period."))
        XCTAssertTrue(periods.firstMatch.waitForExistence(timeout: 4))
        func assertPinnedPeriod(file: StaticString = #filePath, line: UInt = #line) {
            let tabsBottom = posts.frame.maxY
            XCTAssertTrue(search.isHittable && filters.isHittable,
                          "Both archive controls should remain usable while scrolling.", file: file, line: line)
            XCTAssertGreaterThanOrEqual(min(search.frame.minY, filters.frame.minY), tabsBottom - 1, file: file, line: line)
            let controlsBottom = max(search.frame.maxY, filters.frame.maxY)
            // The same slot may now contain a different day or an older month.
            let current = periods.allElementsBoundByIndex.first { heading in
                let frame = heading.frame
                // Allow the row's 8 pt bottom inset and the heading's 10 pt top inset.
                return frame.height > 0 && frame.minY >= controlsBottom - 1 && frame.minY <= controlsBottom + 20
            }
            XCTAssertTrue(current?.label.isEmpty == false,
                          "The current date group should sit directly below the pinned search/filter row.", file: file, line: line)
        }
        let initialY = posts.frame.midY
        func scrollOlder() {
            let from = app.coordinate(withNormalizedOffset: .init(dx: 0.42, dy: 0.76))
            let to = app.coordinate(withNormalizedOffset: .init(dx: 0.42, dy: 0.25))
            from.press(forDuration: 0.02, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        scrollOlder()
        let pinnedY = posts.frame.midY
        XCTAssertLessThan(pinnedY, initialY - 50)
        XCTAssertLessThan(pinnedY, app.frame.minY + app.frame.height * 0.23)
        let statusBar = app.statusBars.firstMatch
        if statusBar.exists, statusBar.frame.height > 0 {
            XCTAssertGreaterThanOrEqual(posts.frame.minY, statusBar.frame.maxY - 1,
                                        "The pinned archive header must remain below the status bar.")
        }
        XCTAssertFalse(avatar.exists && avatar.isHittable)
        assertPinnedPeriod()
        let pinnedSearchY = search.frame.midY
        let pinnedFiltersY = filters.frame.midY
        scrollOlder()
        assertPinnedPeriod()
        XCTAssertEqual(search.frame.midY, pinnedSearchY, accuracy: 3)
        XCTAssertEqual(filters.frame.midY, pinnedFiltersY, accuracy: 3)
        for kind in ["visit", "post", "saved"] {
            let tab = app.buttons["profile-b.tab." + kind]
            XCTAssertTrue(tab.isHittable)
            XCTAssertEqual(tab.frame.midY, pinnedY, accuracy: 3)
        }
        let saved = app.buttons["profile-b.tab.saved"]
        saved.tap()
        XCTAssertTrue(saved.isSelected)
        let savedRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.saved:")).firstMatch
        XCTAssertTrue(savedRow.waitForExistence(timeout: 4))
    }

    @MainActor
    func testEqualArchiveTabsAndOwnerOnlyScopedSearch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let kinds = ["visit", "post", "saved"]
        let tabs = kinds.map { app.buttons["profile-b.tab." + $0] }
        let tools = app.buttons["profile-b.archive-tools"]
        let settings = app.buttons["profile.settings"]
        let field = app.textFields["profile-a.search"]
        let filters = app.buttons["profile-a.filters"]
        XCTAssertTrue(tabs[0].waitForExistence(timeout: 8))
        XCTAssertFalse(tools.exists, "Owner search belongs below the category tabs, not in the toolbar.")
        let frames = tabs.map(\.frame)
        for frame in frames {
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertEqual(frame.width, frames[0].width, accuracy: 1)
        }
        XCTAssertEqual(frames[0].maxX, frames[1].minX, accuracy: 1)
        XCTAssertEqual(frames[1].maxX, frames[2].minX, accuracy: 1)
        XCTAssertGreaterThan(frames[2].maxX - frames[0].minX, app.frame.width * 0.75)
        XCTAssertTrue(settings.isHittable)
        XCTAssertLessThan(settings.frame.maxY, frames[0].minY)

        for (index, hint) in ["Search check-ins", "Search posts", "Search saved places"].enumerated() {
            if index > 0 { tabs[index].tap() }
            XCTAssertTrue(field.waitForExistence(timeout: 4) && field.isHittable)
            XCTAssertTrue(filters.isHittable)
            XCTAssertGreaterThanOrEqual(field.frame.minY, tabs[index].frame.maxY - 1)
            XCTAssertEqual(field.placeholderValue, hint)
            XCTAssertTrue(tabs[index].isSelected)
            XCTAssertFalse(app.keyboards.firstMatch.exists, "Showing a category must not start editing.")
            if index == 0 {
                field.tap()
                field.typeText("Harbor\n")
                XCTAssertTrue(app.buttons["profile-b.row.visit:00000000-0000-0000-0000-000000009202"].waitForExistence(timeout: 5))
            } else {
                XCTAssertNotEqual(field.value as? String, "Harbor", "The check-in query must not leak into another category.")
            }
        }
        tabs[0].tap()
        XCTAssertEqual(field.value as? String, "Harbor", "Returning to Check-ins should restore its query.")
        let audience = app.buttons["profile-b.audience"]
        for _ in 0..<3 where !audience.isHittable { app.swipeDown() }
        audience.tap()
        XCTAssertTrue(app.descendants(matching: .any)["profile-b.friend-stats"].waitForExistence(timeout: 4))
        XCTAssertFalse(tools.exists)
        XCTAssertFalse(field.exists)
        XCTAssertFalse(filters.exists)
    }

    @MainActor
    func testPlaceRowIgnoresSwipeAndOffersRemovalOnLongPress() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)"]
        app.launch()
        for kind in ["visit", "saved"] {
            let tab = app.buttons["profile-b.tab." + kind]
            XCTAssertTrue(tab.waitForExistence(timeout: 6))
            if !tab.isSelected { tab.tap() }
            let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row." + kind + ":")).firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            let row = app.buttons[first.identifier]
            let startX = row.frame.minX
            let action = app.buttons[kind == "saved" ? "Unsave" : "Delete check-in"]
            row.swipeLeft()
            XCTAssertFalse(action.exists)
            XCTAssertEqual(row.frame.minX, startX, accuracy: 1)
            XCTAssertFalse(app.buttons["profile-a.focused-map.back"].exists)
            row.press(forDuration: 0.8)
            XCTAssertTrue(action.waitForExistence(timeout: 4))
            action.tap()
            if kind == "visit" {
                let cancel = app.alerts.buttons["Cancel"]
                XCTAssertTrue(cancel.waitForExistence(timeout: 4))
                cancel.tap()
                XCTAssertTrue(row.exists)
            } else {
                XCTAssertTrue(row.waitForNonExistence(timeout: 4))
            }
        }
    }

    @MainActor
    func testOwnerLayerSelectionIsIndependent() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial"]
        app.launch()
        let map = app.buttons["profile-b.open-map"], list = app.buttons["profile-a.return-list"]
        XCTAssertTrue(map.waitForExistence(timeout: 8))
        map.tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@",
            "posts=[1-9][0-9]*;visits=[1-9][0-9]*;saved=[1-9][0-9]*"), object: list)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        let original = try XCTUnwrap(list.value as? String).components(separatedBy: ";")
        XCTAssertEqual(original.count, 3)
        app.buttons["profile-a.map-tools"].tap()
        XCTAssertTrue(app.buttons["profile-a.layer.saved"].exists)
        let posts = app.buttons["profile-a.layer.post"], visits = app.buttons["profile-a.layer.visit"]
        func expect(_ postCount: String, _ visitCount: String) {
            let value = [postCount, visitCount, original[2]].joined(separator: ";")
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: list)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        }
        posts.tap()
        expect("posts=0", original[1])
        visits.tap()
        expect("posts=0", "visits=0")
        posts.tap()
        expect(original[0], "visits=0")
        visits.tap()
        expect(original[0], original[1])
    }

    @MainActor
    func testCheckInSearchAndDateFilterSurviveMapReturn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let visits = app.buttons["profile-b.tab.visit"]
        XCTAssertTrue(visits.waitForExistence(timeout: 8))
        XCTAssertTrue(visits.isSelected)
        let search = app.textFields["profile-a.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Harbor\n")
        app.buttons["profile-a.filters"].tap()
        let date = app.buttons["Past year"]
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        for _ in 0..<4 where !date.isHittable { app.swipeUp() }
        date.tap()
        let apply = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "Show [0-9]+ memor(y|ies)")).firstMatch
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        let visit = app.buttons["profile-b.row.visit:00000000-0000-0000-0000-000000009202"]
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        visit.tap()
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 6))
        XCTAssertTrue((back.value as? String)?.contains("Harbor Strata Steps") == true)
        back.tap()
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Harbor")
        XCTAssertTrue(app.buttons["Clear Past year filter"].exists)
    }

    @MainActor
    func testOwnerOrganizerReturnsToSameMapAndProfile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data"]
        app.launch()
        let openMap = app.buttons["profile-b.open-map"]
        let backToProfile = app.buttons["profile-a.return-list"]
        let done = app.buttons["mymap.organizer.done"]
        app.openPersonalMap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@",
            "posts=[1-9][0-9]*;visits=[1-9][0-9]*;saved=[1-9][0-9]*"), object: backToProfile)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        let initialInventory = backToProfile.value as? String
        app.openPersonalMapOrganizer()
        done.tap()
        XCTAssertTrue(backToProfile.waitForExistence(timeout: 6))
        XCTAssertEqual(backToProfile.value as? String, initialInventory,
                       "Opening and closing the organizer must not change the archive scope.")
        backToProfile.tap()
        XCTAssertTrue(openMap.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["profile-b.audience"].exists)
    }

    @MainActor
    func testOriginalProfileHasOwnerArchiveAndBrowseOnlyGuest() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data"]
        app.launch()
        app.openPersonalProfile()
        let tabs = app.tabBars.buttons
        XCTAssertEqual(tabs.count, 3)
        for name in ["MapFlick", "Chats", "Me"] { XCTAssertTrue(tabs[name].exists) }
        for name in ["MyMap", "Profile B"] { XCTAssertFalse(tabs[name].exists) }

        let overview = app.buttons["profile-b.open-map"]
        let audience = app.buttons["profile-b.audience"]
        let cityBadges = app.descendants(matching: .any).matching(identifier: "profile-b.city-badges").firstMatch
        let friendStats = app.descendants(matching: .any).matching(identifier: "profile-b.friend-stats").firstMatch
        let ownerStats = app.descendants(matching: .any).matching(identifier: "profile-b.owner-stats").firstMatch
        let message = app.buttons["profile-b.friend-message"]
        let friendStatus = app.buttons["profile-b.friend-status"]
        let edit = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "profile.edit", "Edit")).firstMatch
        func rows(_ prefix: String) -> XCUIElementQuery {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row." + prefix + ":"))
        }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        func overviewInventory(expectingGuest: Bool) throws -> [String: Int] {
            XCTAssertEqual(app.buttons.matching(identifier: "profile-b.open-map").count, 1)
            if !expectingGuest {
                XCTAssertGreaterThan(overview.frame.midY, app.frame.midY, "The owner switches to the map from below the list.")
            }
            overview.tap()
            let back = app.buttons["profile-a.return-list"]
            XCTAssertTrue(back.waitForExistence(timeout: 6))
            let pattern = expectingGuest
                ? "posts=[1-9][0-9]*;visits=[1-9][0-9]*;saved=0"
                : "posts=[1-9][0-9]*;visits=[1-9][0-9]*;saved=[1-9][0-9]*"
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@", pattern), object: back)
            XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 8), .completed)
            XCTAssertEqual(app.buttons["profile-a.map-tools"].exists, !expectingGuest)
            if expectingGuest {
                XCTAssertFalse(app.buttons["profile-b.organize"].exists)
            } else {
                XCTAssertGreaterThan(back.frame.midY, app.frame.midY, "The owner's List control stays at the bottom.")
            }
            let value = try XCTUnwrap(back.value as? String)
            let counts = Dictionary(uniqueKeysWithValues: value.split(separator: ";").compactMap { part -> (String, Int)? in
                let pair = part.split(separator: "=")
                guard pair.count == 2, let n = Int(pair[1]) else { return nil }
                return (String(pair[0]), n)
            })
            back.tap()
            XCTAssertTrue(overview.waitForExistence(timeout: 5))
            return counts
        }

        XCTAssertTrue(overview.waitForExistence(timeout: 10))
        XCTAssertTrue(rows("visit").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(ownerStats.exists)
        let statsText = ([ownerStats.label, ownerStats.value as? String ?? ""] +
            ownerStats.descendants(matching: .staticText).allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        for title in ["Published", "Check-ins"] { XCTAssertTrue(statsText.contains(title), statsText) }
        XCTAssertFalse(statsText.contains("Following"))
        XCTAssertFalse(statsText.contains("Saved"), "Saved belongs in the private archive, not the profile statistics.")
        XCTAssertNotNil(statsText.first(where: \.isNumber), "Statistics should show counts.")
        var previousTab: XCUIElement?
        for (kind, title) in [("visit", "Check-ins"), ("post", "Posts"), ("saved", "Saved")] {
            let section = app.buttons["profile-b.tab." + kind]
            XCTAssertEqual(section.label, title, "Tabs are plain labels, not another row of statistics.")
            XCTAssertEqual(section.isSelected, kind == "visit")
            if let previousTab { XCTAssertLessThan(previousTab.frame.midX, section.frame.midX) }
            previousTab = section
            XCTAssertLessThan(ownerStats.frame.maxY, section.frame.midY)
        }
        XCTAssertFalse(app.buttons["profile-b.archive-tools"].exists)
        XCTAssertTrue(app.textFields["profile-a.search"].isHittable)
        XCTAssertTrue(app.buttons["profile-a.filters"].isHittable)
        XCTAssertTrue(edit.exists, app.debugDescription)
        XCTAssertFalse(friendStats.exists)
        XCTAssertFalse(message.exists)
        XCTAssertFalse(friendStatus.exists)
        XCTAssertFalse(cityBadges.exists)
        capture("Profile B - My profile")
        let own = try overviewInventory(expectingGuest: false)

        app.buttons["profile-b.tab.post"].tap()
        XCTAssertTrue(rows("post").firstMatch.waitForExistence(timeout: 5))
        app.buttons["profile-b.tab.visit"].tap()
        XCTAssertTrue(app.buttons["profile-b.tab.visit"].isSelected)
        let visit = rows("visit").firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        let visitID = visit.identifier
        visit.tap()
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 6))
        back.tap()
        XCTAssertTrue(app.buttons[visitID].waitForExistence(timeout: 5))
        app.buttons["profile-b.tab.saved"].tap()
        XCTAssertTrue(app.buttons["profile-b.tab.saved"].isSelected)
        XCTAssertTrue(rows("saved").firstMatch.waitForExistence(timeout: 5))

        for _ in 0..<3 where !audience.isHittable { app.swipeDown() }
        XCTAssertTrue(audience.isHittable)
        audience.tap()
        XCTAssertTrue(rows("post").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(friendStats.waitForExistence(timeout: 4))
        XCTAssertFalse(ownerStats.exists)
        XCTAssertFalse(friendStats.label.contains("Following"))
        XCTAssertFalse(app.staticTexts["Following"].exists)
        for title in ["POI", "Posts"] {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch.exists ||
                          friendStats.label.contains(title), "Missing original friend stat: " + title)
        }
        XCTAssertTrue(message.exists)
        XCTAssertFalse(friendStatus.exists)
        XCTAssertEqual(message.frame.midX, overview.frame.midX, accuracy: 1)
        XCTAssertLessThan(message.frame.maxY, overview.frame.minY)
        XCTAssertEqual(overview.label, "View Map")
        XCTAssertLessThan(overview.frame.midY, rows("post").firstMatch.frame.minY,
                          "The friend's View Map stays inline above shared Posts.")
        XCTAssertFalse(cityBadges.exists)
        XCTAssertFalse(edit.exists)
        XCTAssertFalse(app.buttons["profile.settings"].exists)
        XCTAssertFalse(app.buttons["profile-b.tab.post"].exists)
        XCTAssertFalse(app.buttons["profile-b.tab.visit"].exists)
        XCTAssertFalse(app.buttons["profile-b.tab.saved"].exists)
        XCTAssertFalse(rows("saved").firstMatch.exists)
        XCTAssertFalse(rows("visit").firstMatch.exists)
        XCTAssertFalse(app.buttons["profile-b.archive-tools"].exists)
        XCTAssertFalse(app.textFields["profile-a.search"].exists)
        XCTAssertFalse(app.buttons["profile-a.filters"].exists)
        capture("Profile B - Friend view")
        let guest = try overviewInventory(expectingGuest: true)
        XCTAssertLessThan(try XCTUnwrap(guest["posts"]) + XCTUnwrap(guest["visits"]),
                          try XCTUnwrap(own["posts"]) + XCTUnwrap(own["visits"]))
    }
}
#endif
