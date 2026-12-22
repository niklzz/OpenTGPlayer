import XCTest

/// Stage 3 flows on the real player and queue: a sample returns to the same moment, queue edits can be undone.
@MainActor
final class StageThreeUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launchPlayer() {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = "player"
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
    }

    private func waitForState(_ value: String, prefix: Bool = false) {
        let state = app.staticTexts["playerState"]
        let format = prefix ? "label BEGINSWITH %@" : "label == %@"
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, value), object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "state: \(state.label)")
    }

    private func waitForLabel(_ identifier: String, _ label: String) {
        let element = app.buttons[identifier]
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, "\(identifier): \(element.label)")
    }

    func testSampleReturnsToTheSameMomentAndQueue() {
        launchPlayer()
        waitForState("Numb|61|Группа крови|play")
        XCTAssertEqual(app.staticTexts["playerSource"].label, "Road Trip 🚗")
        XCTAssertTrue(app.buttons["upNext"].label.contains("Далее · Группа крови"))

        app.buttons["playSample"].tap()
        waitForState("In the End|0|-|play")
        XCTAssertEqual(app.staticTexts["playerSource"].label, "Сэмпл · 30 с")
        XCTAssertTrue(app.buttons["Добавить в медиатеку TG"].exists)
        let back = app.buttons["returnFromSample"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(back.label.contains("Вернуться к Numb"))
        back.tap()
        waitForState("Numb|61|Группа крови|play")
        XCTAssertFalse(app.buttons["returnFromSample"].exists)
    }

    /// 2026-12-22: Sample on an album not in the library played one sample and stopped.
    func testAlbumSamplesPlayOneAfterAnother() {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = "samples"
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let play = app.buttons["Сэмпл"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        waitForState("Sample 1|1/3|play")
        app.buttons["endSong"].tap()
        waitForState("Sample 2|2/3|play")
        play.tap()   // the same button pauses and goes on, it doesn't start the album over
        waitForState("Sample 2|2/3|pause")
        play.tap()
        waitForState("Sample 2|2/3|play")
        app.buttons["endSong"].tap()
        waitForState("Sample 3|3/3|play")
        app.buttons["endSong"].tap()
        waitForState("Sample 1|1/3|pause")   // the album is over
    }

    func testQueueRemoveUndoMoveAndClear() {
        launchPlayer()
        app.buttons["upNext"].tap()
        waitForLabel("remove-0", "Убрать Группа крови")
        XCTAssertTrue(app.staticTexts["Сейчас играет"].exists || app.staticTexts["СЕЙЧАС ИГРАЕТ"].exists)

        app.buttons["remove-0"].tap()
        XCTAssertTrue(app.staticTexts["Трек убран"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["remove-0"].label.contains("Группа крови"))
        app.buttons["undoQueue"].tap()
        waitForLabel("remove-0", "Убрать Группа крови")

        app.buttons["move-0"].tap()
        app.buttons["На строку ниже"].tap()
        waitForLabel("remove-1", "Убрать Группа крови")

        app.buttons["clearQueue"].tap()
        XCTAssertTrue(app.staticTexts["queueEmpty"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Очередь очищена"].exists)
        app.buttons["undoQueue"].tap()
        waitForLabel("remove-1", "Убрать Группа крови")
        app.buttons["Готово"].tap()
        waitForState("Numb|61|A Song With An Extraordinarily Long Title", prefix: true)   // moved down: the long one is next
    }
}
