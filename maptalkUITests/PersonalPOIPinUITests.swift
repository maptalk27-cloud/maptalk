#if targetEnvironment(simulator)
import XCTest

final class PersonalPOIPinUITests: XCTestCase {
    @MainActor
    func testVisitedPlacePinsChoosesCoffeeAndUnpins() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--mock-data", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.openPersonalProfile()
        let checkIns = app.buttons["profile-b.tab.visit"]
        XCTAssertTrue(checkIns.waitForExistence(timeout: 5))
        if !checkIns.isSelected { checkIns.tap() }
        let firstVisit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                         "profile-b.row.visit:")).firstMatch
        XCTAssertTrue(firstVisit.waitForExistence(timeout: 5))
        firstVisit.tap()

        let entry = app.buttons.matching(NSPredicate(format: "label IN %@",
            ["Pin on my map", "Change map pin"])).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        // The native pager can advertise its container identifier on children.
        // Keep the query on the action's label as it toggles, not on that shared ID.
        let pin = entry
        let previous = pin.label == "Change map pin" ? pin.value as? String : nil
        pin.tap()
        let coffee = app.buttons["poi.personal-pin.icon.☕️"].firstMatch
        XCTAssertTrue(coffee.waitForExistence(timeout: 4))
        if previous == nil {
            XCTAssertTrue(app.buttons["poi.personal-pin.icon.⭐️"].isSelected,
                          "Pin immediately picks the default star; no confirmation is required.")
        }
        coffee.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ AND value == %@", "Change map pin", "☕️"),
            object: pin)], timeout: 5), .completed)

        // Exercise removal, then leave an existing demo pin exactly as found.
        pin.tap()
        let remove = app.buttons["poi.personal-pin.remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 4))
        remove.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Pin on my map"), object: pin)],
            timeout: 5), .completed)
        if let previous, !previous.isEmpty {
            pin.tap()
            let original = app.buttons["poi.personal-pin.icon." + previous]
            XCTAssertTrue(original.waitForExistence(timeout: 4))
            original.tap()
        }
    }
}
#endif
