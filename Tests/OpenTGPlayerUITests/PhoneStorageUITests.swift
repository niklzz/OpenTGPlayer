import XCTest

/// iPhone Storage: the limit's slider asks before songs go, and each clearing takes its own part.
@MainActor
final class PhoneStorageUITests: XCTestCase {
    private let app = XCUIApplication()

    func testSliderAsksAndClearingTakesItsOwnPart() {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = "phoneStorage"
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let use = app.staticTexts["phoneUse"], limit = app.staticTexts["autoSaveLimit"], slider = app.sliders.firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 5))
        XCTAssertEqual(use.label, "auto 2, kept 3")
        let start = limit.label

        slider.adjust(toNormalizedSliderPosition: 1)   // more room: nothing to ask
        XCTAssertTrue(app.staticTexts["Безлимит"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Выключить и удалить"].exists)
        XCTAssertNotEqual(limit.label, start)

        slider.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(app.buttons["Выключить и удалить"].waitForExistence(timeout: 3))
        // Since iOS 26 the question has no Cancel: a touch beside it closes it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        XCTAssertTrue(app.staticTexts["Безлимит"].waitForExistence(timeout: 3), "the knob goes back")
        XCTAssertEqual(use.label, "auto 2, kept 3")

        slider.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(app.buttons["Выключить и удалить"].waitForExistence(timeout: 3))
        app.buttons["Выключить и удалить"].tap()
        XCTAssertTrue(app.staticTexts["auto 0, kept 3"].waitForExistence(timeout: 3))

        app.swipeUp()
        app.buttons["Удалить скачанное"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Удалить скачанное?"].waitForExistence(timeout: 3))
        app.buttons.matching(identifier: "Удалить скачанное").allElementsBoundByIndex.last?.tap()
        XCTAssertTrue(app.staticTexts["auto 0, kept 0"].waitForExistence(timeout: 3))
    }
}
