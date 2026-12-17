import XCTest
import UIKit

#if targetEnvironment(simulator)
final class MapInlineMemoryTrialUITests: XCTestCase {
    @MainActor
    func testInsertFromNativeTextMenuAndReadTheMemoryInTheSample() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--profile-b-trial", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let settings = app.buttons["profile.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let trial = app.buttons["settings.inline-memory-preview"].firstMatch
        for _ in 0..<3 where !trial.isHittable || trial.frame.midY > app.frame.height * 0.75 {
            app.swipeUp()
        }
        XCTAssertTrue(trial.isHittable)
        trial.tap()

        let mode = app.buttons["inline-memory.mode"]
        let body = app.descendants(matching: .any).matching(identifier: "inline-memory.body").firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.label, "Done")
        XCTAssertFalse((body.value as? String ?? "").contains("Dole Park"))
        // Press in real prose, not on the pre-existing Hulopoʻe Bay attachment.
        let firstLine = body.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: 18, dy: 12))
        firstLine.press(forDuration: 1.1)
        let insert = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Insert Memory")).firstMatch
        XCTAssertTrue(insert.waitForExistence(timeout: 5), "The system text-edit menu should include Insert Memory.")
        insert.tap()

        let row = app.descendants(matching: .any)
            .matching(identifier: "inline-memory-picker.row.33E35000-9700-4191-8000-000000000002").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        // Compare the body itself, not the surrounding sheet (the keyboard
        // and toolbar legitimately differ between writing and reading).
        let writingSize = body.frame.size
        let writing = XCTAttachment(screenshot: body.screenshot())
        writing.name = "Inline POI collection — writing"
        writing.lifetime = .keepAlways
        add(writing)
        mode.tap()
        XCTAssertEqual(mode.label, "Edit")
        let prose = body.value as? String ?? ""
        XCTAssertEqual(body.frame.width, writingSize.width, accuracy: 1)
        XCTAssertEqual(body.frame.height, writingSize.height, accuracy: 1,
                       "Changing mode alone must not rewrap the same prose and POI capsules.")
        XCTAssertTrue(prose.contains("Dole Park"),
                      "Reader prose must expose the newly inserted memory in its text.")
        XCTAssertTrue(prose.contains("Hulopoʻe Bay"),
                      "Inserting a memory must preserve the existing chip.")
        let result = XCTAttachment(screenshot: body.screenshot())
        result.name = "Inline POI collection — reading"
        result.lifetime = .keepAlways
        add(result)

        // Insertion was in the first words of line one. Tap the physical chip,
        // not a separate accessibility action, and inspect the reader's content.
        let prefix = (prose.components(separatedBy: "[Dole Park]").first ?? "") as NSString
        let width = prefix.size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .body)]).width
        XCTAssertLessThan(width, 100, "The inserted chip should be at the pressed text, not appended.")
        let firstChip = { body.coordinate(withNormalizedOffset: .zero)
                .withOffset(.init(dx: width + 12, dy: 16)) }
        firstChip().tap()
        XCTAssertTrue(app.navigationBars["Memory"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dole Park"].exists)

        // The same token still opens its editable selection in writing mode.
        app.buttons["Close"].tap()
        mode.tap()
        XCTAssertEqual(mode.label, "Done")
        firstChip().tap()
        let editor = app.navigationBars["Edit memories"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "Selected, number 1")
        let second = app.descendants(matching: .any)
            .matching(identifier: "inline-memory-picker.row.33E35000-9700-4191-8000-000000000003").firstMatch
        second.tap()
        XCTAssertEqual(second.value as? String, "Selected, number 2")
        editor.buttons["Done"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))

        mode.tap()
        XCTAssertEqual(mode.label, "Edit")
        let groupDescription = body.value as? String ?? ""
        XCTAssertTrue(groupDescription.contains("[Dole Park +1]"))
        XCTAssertTrue(groupDescription.contains("Hulopoʻe Bay"))
        let groupShot = XCTAttachment(screenshot: app.screenshot())
        groupShot.name = "Private Post sample — two independent inline Bubble groups"
        groupShot.lifetime = .keepAlways
        add(groupShot)

        firstChip().tap()
        XCTAssertTrue(app.navigationBars["Memories"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 of 2"].exists)
        XCTAssertTrue(app.staticTexts["Dole Park"].exists)
        app.buttons["Next memory"].tap()
        XCTAssertTrue(app.staticTexts["2 of 2"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Keahiakawelo"].exists)
        XCTAssertFalse(app.buttons["Next memory"].isEnabled)
    }
}
#endif
