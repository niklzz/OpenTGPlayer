import XCTest

@MainActor
final class StageOneUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ scenario: String) {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = scenario
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
    }

    private func visible(_ text: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch.waitForExistence(timeout: 5)
    }

    func testGuestCanConnectButCannotRequestAnAlbum() {
        launch("guest")
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("num\n")
        XCTAssertTrue(visible("Result num"))
        XCTAssertFalse(app.buttons["Добавить в медиатеку TG"].exists)
        app.buttons["Подключить Telegram"].tap()
        XCTAssertTrue(visible("Аккаунт"))
    }

    func testNewQueryFailsThenRetriesKeepingLocalMatches() {
        launch("search")
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("num")
        XCTAssertTrue(visible("Result num"))
        XCTAssertTrue(app.buttons["Добавить в медиатеку TG"].exists)
        field.typeText("b\n")
        XCTAssertTrue(visible("Каталог не ответил"))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Result num'")).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Numb'")).firstMatch.exists)
        app.buttons["Повторить"].tap()
        XCTAssertTrue(visible("Result numb"))
        XCTAssertFalse(app.buttons["Повторить"].exists)
    }

    func testStorageRetryEmptyListManualPickAndFailedSync() {
        launch("storage")
        XCTAssertTrue(visible("Telegram не ответил"))
        app.buttons["Повторить"].tap()
        XCTAssertTrue(visible("Группы с темами не найдены"))
        app.buttons["Обновить список"].tap()
        XCTAssertTrue(visible("Other group"))
        XCTAssertFalse(app.buttons["Открыть медиатеку"].isEnabled)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Other group'")).firstMatch.tap()
        app.buttons["Открыть медиатеку"].tap()
        XCTAssertTrue(visible("Telegram не подключён."))
        XCTAssertTrue(app.buttons["Повторить"].exists)
        XCTAssertFalse(app.staticTexts["Пока нет треков."].exists)
        app.buttons["Пока слушать сэмплы"].tap()
        XCTAssertTrue(visible("Пока нет треков."))
    }

    func testWholeAlbumFailureDoesNotFallBackToTrackAndRetrySendsAlbum() {
        launch("order")
        app.buttons["Добавить в медиатеку TG"].tap()
        app.buttons["Весь альбом"].tap()
        XCTAssertTrue(visible("Не удалось получить альбом"))
        XCTAssertEqual(app.staticTexts["orders"].label, "No orders")
        app.buttons["Повторить"].tap()
        XCTAssertTrue(visible("Orders: album"))
        XCTAssertFalse(app.buttons["Добавить в медиатеку TG"].isEnabled)
    }

    func testOfflinePlayAndShuffleQueueOnlySixOfFourteen() {
        launch("playlist")
        XCTAssertTrue(visible("14 треков"))
        app.buttons["Офлайн"].tap()
        app.buttons["Слушать"].tap()
        XCTAssertEqual(app.staticTexts["queue"].label, "play 2,4,6,8,10,12")
        app.buttons["Ещё"].firstMatch.tap()
        app.buttons["Перемешать"].tap()
        XCTAssertEqual(app.staticTexts["queue"].label, "shuffle 2,4,6,8,10,12")
    }
}
