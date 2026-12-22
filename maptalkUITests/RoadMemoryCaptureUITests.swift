#if targetEnvironment(simulator)
import XCTest

final class RoadMemoryCaptureUITests: XCTestCase {
    @MainActor
    func testSaveRecordedStretchWithoutLeavingLinesOnHome() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "--road-memory-demo", "--road-memory-uitest",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        let cameraEntry = app.buttons["Add a place"]
        XCTAssertTrue(cameraEntry.waitForExistence(timeout: 20))
        let lines = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "road-memory.probe."))
        XCTAssertEqual(lines.count, 0)

        cameraEntry.tap()
        let shutter = app.buttons["maptalk.place.add-media"]
        let roadOption = app.buttons["maptalk.place.record-road"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 8))
        XCTAssertFalse(roadOption.exists, "A route is not offered before recording a video")
        shutter.press(forDuration: 1.1)
        XCTAssertTrue(roadOption.waitForExistence(timeout: 25), "Use the normal camera review, not the library")
        roadOption.tap()
        let save = app.buttons["maptalk.place.publish"]
        XCTAssertTrue(roadOption.isSelected)
        XCTAssertTrue(save.isEnabled, "Saving a stretch must not require picking a landmark")
        save.tap()

        XCTAssertTrue(roadOption.waitForNonExistence(timeout: 8))
        XCTAssertTrue(cameraEntry.waitForExistence(timeout: 8), "Return to the normal home map")
        XCTAssertEqual(lines.count, 0, "Home only displays the currently playing Journey")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "road-memory.line.")).firstMatch.exists)
    }
}
#endif
