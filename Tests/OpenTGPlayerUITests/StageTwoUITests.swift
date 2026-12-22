import XCTest

/// Stage 2 flows on the real album page: counts, menu, confirmations, downloads, hide and a failed delete.
@MainActor
final class StageTwoUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launchAlbum() {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = "album"
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
    }

    private func visible(_ text: String, timeout: TimeInterval = 5) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text))
            .firstMatch.waitForExistence(timeout: timeout)
    }

    private func openMenu() {
        let count = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "TG 4/13")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        count.tap()
    }

    private func waitForAlbumState(_ value: String) {
        let state = app.staticTexts["albumState"]
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed)
    }

    func testAlbumCountsRemoveDownloadsAndDeleteCancel() {
        launchAlbum()
        XCTAssertTrue(visible("TG 4/13"))
        XCTAssertTrue(visible("iPhone 2/13"))
        XCTAssertTrue(visible("Слушать"))   // how many: the TG count above
        XCTAssertTrue(visible("Добавить 9"))

        openMenu()
        XCTAssertTrue(visible("Скрыть из медиатеки"))
        app.buttons["Удалить загрузки с iPhone"].tap()
        XCTAssertTrue(visible("Удалить загрузки?"))
        XCTAssertTrue(visible("Linkin Park · TG 4/13 · iPhone 2/13"))
        app.buttons["Удалить загрузки"].tap()
        XCTAssertTrue(visible("iPhone 0/13"))

        openMenu()
        app.buttons["Удалить из Telegram"].tap()
        XCTAssertTrue(visible("Удалить из Telegram?"))
        XCTAssertTrue(visible("Linkin Park · TG 4/13 · iPhone 0/13"))
        app.buttons["Отмена"].tap()
        XCTAssertEqual(app.staticTexts["albumState"].label, "present")
        XCTAssertTrue(visible("TG 4/13"))
    }

    func testArtistNameOpensTheArtistAndBackReturnsToTheAlbum() {
        launchAlbum()
        let artist = app.buttons["albumArtist"]
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        artist.tap()
        XCTAssertTrue(visible("Ваши треки"))   // only the page of an artist in the library has it
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(visible("TG 4/13"))
        XCTAssertTrue(artist.isHittable)
    }

    func testFailedDeleteKeepsCardAndDownloads() {
        launchAlbum()
        openMenu()
        app.buttons["Удалить из Telegram"].tap()
        XCTAssertTrue(visible("Удалить из Telegram?"))
        app.buttons["Удалить навсегда"].tap()
        XCTAssertTrue(visible("Не удалось удалить"))
        XCTAssertEqual(app.staticTexts["albumState"].label, "present")
        XCTAssertTrue(visible("iPhone 2/13"))
        XCTAssertTrue(visible("TG 4/13"))
    }

    func testHideThenShowRestoresAlbumWithoutDownloads() {
        launchAlbum()
        openMenu()
        app.buttons["Скрыть из медиатеки"].tap()
        XCTAssertTrue(visible("Скрыть альбом?"))
        XCTAssertTrue(visible("Linkin Park · TG 4/13 · iPhone 2/13"))
        app.buttons["Скрыть из медиатеки"].firstMatch.tap()
        waitForAlbumState("hidden")
        app.buttons["Показать"].tap()
        waitForAlbumState("present")
        XCTAssertTrue(visible("TG 4/13"))
        XCTAssertTrue(visible("iPhone 0/13"))
    }
}
