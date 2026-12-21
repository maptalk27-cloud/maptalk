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
        let visits = app.buttons["profile-c.tab.visit"]
        XCTAssertTrue(visits.waitForExistence(timeout: 8))
        visits.tap()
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
        let posts = app.buttons["profile-c.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 8))
        posts.tap()
        // Nairobi photo, Kyoto video, stationary same-place video and
        // text-only Post. These all use the same real touch interaction.
        // Being their author does not turn either into a private notebook card.
        for suffix in ["009122", "009118", "043502", "043503"] {
            let id = "00000000-0000-0000-0000-000000" + suffix
            let row = app.revealPersonalPost(id)
            XCTAssertTrue((row.value as? String ?? "").contains("Friends"))
            row.tap()
            let caption = app.descendants(matching: .any).matching(identifier: "experience.real.caption." + id).firstMatch
            XCTAssertTrue(caption.waitForExistence(timeout: 6), "The selected original Post must open.")
            XCTAssertFalse(caption.label.isEmpty)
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
            XCTAssertFalse(app.textFields["maptalk.editable-post.title"].exists)
            XCTAssertFalse(app.buttons["profile.post.edit-caption"].exists)
            XCTAssertFalse(app.textViews["post.caption.editor"].exists)
            let back = app.buttons["profile-a.return-list"]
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
        let posts = app.buttons["profile-c.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 8))
        posts.tap()
        let id = "00000000-0000-0000-0000-000000043505"
        let privateRowID = "profile-b.row.post:" + id
        let row = app.revealPersonalPost(id)
        XCTAssertEqual(row.value as? String, "Only me")
        row.tap()
        let edit = app.buttons["Post options"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any)["experience.real.timestamp." + id].firstMatch.exists)
        app.buttons["profile-a.return-list"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5) && posts.isSelected)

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
        let visits = app.buttons["profile-c.tab.visit"]
        XCTAssertTrue(visits.waitForExistence(timeout: 8))
        visits.tap()
        let earlier = app.buttons["profile-b.row.visit:00000000-0000-0000-0000-000000009203"]
        for _ in 0..<10 where !earlier.isHittable { app.swipeUp() }
        XCTAssertTrue(earlier.isHittable)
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
        XCTAssertTrue(visits.isSelected)
    }

    @MainActor
    func testSavedPlaceUsesHistoryCard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let saved = app.buttons["profile-c.tab.saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.tap()
        let place = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.saved:")).firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        let rowID = place.identifier
        place.tap()
        let history = app.descendants(matching: .any)["saved-place.history-card"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Unsave place"].firstMatch.exists)
        XCTAssertFalse(app.textFields["maptalk.editable-post.title"].exists)
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(app.buttons[rowID].waitForExistence(timeout: 5))
        XCTAssertTrue(saved.isSelected)
    }

    @MainActor
    func testPinnedTabsAndFilterStayAvailableWithoutSearch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial"]
        app.launch()
        let posts = app.buttons["profile-c.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 8) && posts.isSelected)
        app.swipeUp()
        let filter = app.buttons["profile-c.filter"]
        XCTAssertTrue(filter.isHittable && posts.isHittable)
        for kind in ["visit", "saved", "post"] {
            let tab = app.buttons["profile-c.tab." + kind]
            tab.tap()
            XCTAssertTrue(tab.isSelected && filter.isHittable)
            XCTAssertFalse(app.textFields.firstMatch.exists)
        }
    }

    @MainActor
    func testPlaceRowIgnoresSwipeAndOffersRemovalOnLongPress() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)"]
        app.launch()
        for kind in ["visit", "saved"] {
            let tab = app.buttons["profile-c.tab." + kind]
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
            if kind == "post" {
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
    func testGeographicFilterExcludesLandmarkNames() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)"]
        app.launch()
        let visits = app.buttons["profile-c.tab.visit"]
        XCTAssertTrue(visits.waitForExistence(timeout: 8))
        visits.tap()
        let filter = app.buttons["profile-c.filter"]
        filter.tap()
        let search = app.textFields["profile.filter.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let place = "Neon Pier Park"
        XCTAssertFalse(app.buttons[place].exists)
        search.tap()
        search.typeText(place + "\n")
        XCTAssertTrue(app.staticTexts["No matching regions or cities"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons[place].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show '")).firstMatch.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 4))
        XCTAssertEqual(filter.value as? String, "No filters")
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
        func toggle(_ kind: String, expected: [String]) {
            app.buttons["profile-c.map.filter"].tap()
            let layer = app.buttons["profile-c.map.layer." + kind]
            XCTAssertTrue(layer.waitForExistence(timeout: 4))
            layer.tap()
            if kind == "post" {
                let title = app.staticTexts["Type"]
                let start = app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: app.frame.midX, dy: title.frame.midY))
                start.press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.94)))
                XCTAssertTrue(layer.waitForNonExistence(timeout: 3))
            } else {
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show '")).firstMatch.tap()
            }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected.joined(separator: ";")), object: list)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        }
        toggle("post", expected: ["posts=0", original[1], original[2]])
        toggle("visit", expected: ["posts=0", "visits=0", original[2]])
        toggle("post", expected: [original[0], "visits=0", original[2]])
        toggle("visit", expected: original)
    }

    @MainActor
    func testOwnerOrganizerReturnsToSameMapAndProfile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data"]
        app.launch()
        let openMap = app.buttons["profile-b.open-map"]
        let backToProfile = app.buttons["profile-a.return-list"]
        let done = app.buttons["profile-c.map.edit"]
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
        let ownerStats = app.descendants(matching: .any).matching(identifier: "profile-c.owner-stats").firstMatch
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
                XCTAssertLessThan(overview.frame.midY, app.buttons["profile-c.tab.post"].frame.minY)
            }
            overview.tap()
            let back = app.buttons["profile-a.return-list"]
            XCTAssertTrue(back.waitForExistence(timeout: 6))
            let pattern = expectingGuest
                ? "posts=[1-9][0-9]*;visits=[1-9][0-9]*;saved=0"
                : "posts=[1-9][0-9]*;visits=[1-9][0-9]*;saved=[1-9][0-9]*"
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value MATCHES %@", pattern), object: back)
            XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 8), .completed)
            XCTAssertEqual(app.buttons["profile-c.map.filter"].exists, !expectingGuest)
            if expectingGuest {
                XCTAssertFalse(app.buttons["profile-b.organize"].exists)
            } else {
                XCTAssertTrue(app.buttons["profile-c.map.edit"].exists)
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
        XCTAssertTrue(rows("post").firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(ownerStats.exists)
        let statsText = ([ownerStats.label, ownerStats.value as? String ?? ""] +
            ownerStats.descendants(matching: .staticText).allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        for title in ["POI", "Posts"] { XCTAssertTrue(statsText.contains(title), statsText) }
        XCTAssertFalse(statsText.contains("Following"))
        XCTAssertFalse(statsText.contains("Saved"), "Saved belongs in the private archive, not the profile statistics.")
        XCTAssertNotNil(statsText.first(where: \.isNumber), "Statistics should show counts.")
        var previousTab: XCUIElement?
        for (kind, title) in [("post", "Posts"), ("visit", "Visits"), ("saved", "Saved")] {
            let section = app.buttons["profile-c.tab." + kind]
            XCTAssertEqual(section.label, title, "Tabs are plain labels, not another row of statistics.")
            XCTAssertEqual(section.isSelected, kind == "visit")
            if let previousTab { XCTAssertLessThan(previousTab.frame.midX, section.frame.midX) }
            previousTab = section
            XCTAssertLessThan(ownerStats.frame.maxY, section.frame.midY)
        }
        XCTAssertFalse(app.buttons["profile-b.archive-tools"].exists)
        XCTAssertFalse(app.textFields.firstMatch.exists)
        XCTAssertTrue(app.buttons["profile-c.filter"].isHittable)
        XCTAssertFalse(edit.exists)
        XCTAssertFalse(friendStats.exists)
        XCTAssertFalse(message.exists)
        XCTAssertFalse(friendStatus.exists)
        XCTAssertFalse(cityBadges.exists)
        capture("Profile B - My profile")
        let own = try overviewInventory(expectingGuest: false)

        app.buttons["profile-c.tab.post"].tap()
        XCTAssertTrue(rows("post").firstMatch.waitForExistence(timeout: 5))
        app.buttons["profile-c.tab.visit"].tap()
        XCTAssertTrue(app.buttons["profile-c.tab.visit"].isSelected)
        let visit = rows("visit").firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        let visitID = visit.identifier
        visit.tap()
        let back = app.buttons["profile-a.focused-map.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 6))
        back.tap()
        XCTAssertTrue(app.buttons[visitID].waitForExistence(timeout: 5))
        app.buttons["profile-c.tab.saved"].tap()
        XCTAssertTrue(app.buttons["profile-c.tab.saved"].isSelected)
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
        XCTAssertFalse(app.buttons["profile-c.tab.post"].exists)
        XCTAssertFalse(app.buttons["profile-c.tab.visit"].exists)
        XCTAssertFalse(app.buttons["profile-c.tab.saved"].exists)
        XCTAssertFalse(rows("saved").firstMatch.exists)
        XCTAssertFalse(rows("visit").firstMatch.exists)
        XCTAssertFalse(app.buttons["profile-b.archive-tools"].exists)
        XCTAssertFalse(app.textFields["profile-a.search"].exists)
        XCTAssertFalse(app.buttons["profile-c.filter"].exists)
        capture("Profile B - Friend view")
        let guest = try overviewInventory(expectingGuest: true)
        XCTAssertLessThan(try XCTUnwrap(guest["posts"]) + XCTUnwrap(guest["visits"]),
                          try XCTUnwrap(own["posts"]) + XCTUnwrap(own["visits"]))
    }
}
#endif
