import XCTest

/// Stage 4 flows: search scopes without a connection, recent searches, Downloaded in the Library, and making a
/// playlist from a nested page.
@MainActor
final class StageFourUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ scenario: String) {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = scenario
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
    }

    private func visible(_ text: String, timeout: TimeInterval = 5) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch.waitForExistence(timeout: timeout)
    }

    private func gone(_ text: String) -> Bool {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    func testMineWorksOfflineAndQueriesAreRemembered() {
        launch("searchMine")
        let field = app.textFields["searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("linkin\n")
        // All: a short list of your own, the catalog's failure beside it, a way to everything of yours.
        XCTAssertTrue(visible("Каталог не ответил"))
        XCTAssertTrue(visible("Numb"))
        XCTAssertFalse(app.staticTexts["Foreword"].exists)
        app.buttons["allMine"].tap()
        XCTAssertTrue(visible("Foreword"))
        XCTAssertTrue(gone("Каталог не ответил"))

        app.buttons["Очистить"].firstMatch.tap()
        XCTAssertTrue(visible("Недавние"))
        XCTAssertTrue(app.buttons["linkin"].exists)
        app.buttons["Убрать linkin из недавних"].tap()
        XCTAssertTrue(gone("Недавние"))
    }

    private func waitGone(_ element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    private func waitTitle(_ prefix: String) -> Bool {
        let title = app.staticTexts.matching(identifier: "collectionTitle").matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        return title.waitForExistence(timeout: 5) && title.isHittable
    }

    // Songs of the fixture: Numb is on the phone, Группа крови isn't.
    private let numb = "row--1001_104", blood = "row--1001_201"

    func testDownloadedLeavesOutLikedCatalogAlbumsAndOpensPagesNarrowed() {
        launch("main")
        app.buttons["Моя медиатека"].tap()
        XCTAssertTrue(app.buttons["entry-liked:7000"].waitForExistence(timeout: 5), "liked catalog album listed")
        app.buttons["Скачанное"].tap()
        XCTAssertTrue(waitGone(app.buttons["entry-liked:7000"]), "no songs on the phone: not under Downloaded")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry-playlist:'")).firstMatch.tap()
        XCTAssertTrue(app.buttons[numb].waitForExistence(timeout: 5), "the downloaded song")
        XCTAssertFalse(app.buttons[blood].exists, "the page starts narrowed to the phone")
    }

    func testPlaylistMadeFromANestedPageOpensOverItAndBackReturns() {
        launch("main")
        app.buttons["Моя медиатека"].tap()
        app.buttons["Скачанное"].tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry-playlist:'")).firstMatch.tap()
        XCTAssertTrue(waitTitle("Road Trip"), "Road Trip open")

        app.buttons["Создать"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Плейлист")).firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5), "name field")
        name.typeText("Поездка на дачу с очень длинным названием")
        app.alerts.buttons["Создать"].tap()

        // The picker opens over the new playlist; the Library's Downloaded filter doesn't narrow it.
        let add = app.buttons["Добавить Группа крови"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "picker lists a song that isn't downloaded")
        add.tap()
        XCTAssertTrue(app.buttons["Группа крови, уже в плейлисте"].waitForExistence(timeout: 5), "marked as added")
        app.buttons["Готово"].tap()
        XCTAssertTrue(waitTitle("Поездка на дачу"), "new playlist open")
        XCTAssertTrue(app.buttons[blood].waitForExistence(timeout: 5), "the added song is in it")

        app.navigationBars.buttons.allElementsBoundByIndex.first { $0.isHittable }?.tap()   // Back
        XCTAssertTrue(waitTitle("Road Trip"), "back on the page it was made from, not the Library's first page")
        XCTAssertFalse(app.textFields["libraryFind"].isHittable)
        XCTAssertTrue(app.buttons[numb].exists)
    }

    func testCreateAlbumOpensSearchWithTheFieldFocused() {
        launch("main")
        app.buttons["Создать"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Альбом из каталога")).firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let field = app.textFields["searchField"]
        XCTAssertTrue(field.exists)
        XCTAssertEqual(field.value(forKey: "hasKeyboardFocus") as? Bool, true)
    }
}
