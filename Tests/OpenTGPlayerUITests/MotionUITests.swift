import XCTest

/// The moving parts still do their job: the player opens from the mini player and closes under the finger, covers open
/// their pages and Back returns, quick taps leave nothing half way.
@MainActor
final class MotionUITests: XCTestCase {
    private let app = XCUIApplication()

    private func launch(_ scenario: String = "mainPlaying") {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = scenario
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
    }

    private func wait(_ format: String, _ element: XCUIElement, _ message: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, message)
    }

    private var source: XCUIElement { app.staticTexts["playerSource"] }
    private var library: XCUIElement { app.buttons["Моя медиатека"] }

    /// The player's own button: the mini player under it has some of the same names.
    private func button(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.first { $0.isHittable }
            ?? app.buttons[name].firstMatch
    }

    private func openPlayer() {
        XCTAssertTrue(app.staticTexts["miniTitle"].waitForExistence(timeout: 5), "mini player")
        app.staticTexts["miniTitle"].tap()
        XCTAssertTrue(source.waitForExistence(timeout: 5), "player open")
        wait("isHittable == true", source, "player settled")
    }

    private func drag(from y: CGFloat, to end: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: end)))
    }

    func testPlayerClosesByButtonAndByDraggingTheCoverOrTheNames() {
        launch()
        openPlayer()
        app.buttons["Свернуть"].tap()
        wait("exists == false", source, "closed by the button")
        openPlayer()
        drag(from: 0.3, to: 0.85)   // over the cover
        wait("exists == false", source, "closed by dragging the cover")
        openPlayer()
        drag(from: 0.12, to: 0.8)   // over the top bar
        wait("exists == false", source, "closed by dragging the page")
        XCTAssertTrue(library.isHittable, "tabs answer again")
    }

    func testSongsLyricsAndLikeSurviveQuickTaps() {
        launch()
        openPlayer()
        button("Следующий трек").tap()
        button("Следующий трек").tap()
        wait("label CONTAINS 'Track 07'", app.buttons["upNext"], "two songs on")
        // Swiping the cover right goes back one.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3)))
        wait("label CONTAINS 'A Song With'", app.buttons["upNext"], "back by a swipe")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Группа крови' AND identifier == 'playerTitle'")).allElementsBoundByIndex
            .filter { $0.isHittable && $0.frame.height > 24 }.count, 1, "one title left on the page")
        button("Пауза").tap()
        button("Слушать").tap()
        let was = button("Больше не нравится").isHittable
        for liked in [!was, was, !was, was] {
            button(liked ? "Нравится" : "Больше не нравится").tap()
            XCTAssertTrue(button(liked ? "Больше не нравится" : "Нравится").isHittable, "♥ follows every tap")
        }
        for shown in ["Вкл.", "Выкл.", "Вкл.", "Выкл."] {   // there and back, twice
            button("Текст").tap()
            XCTAssertEqual(button("Текст").value as? String, shown)
        }
        XCTAssertTrue(app.buttons["upNext"].isHittable)
    }

    /// 2026-12-22: opened from the mini player it kept room for a navigation bar it doesn't have, and the names stuck
    /// to the cover. A snapshot doesn't see it: nothing opens there.
    func testPlayerOpenedFromTheMiniPlayerUsesTheWholeScreen() {
        launch()
        let status = app.windows.firstMatch.frame.minY + 62   // iPhone 17: the status bar's height
        openPlayer()
        let cover = app.descendants(matching: .any).matching(identifier: "playerCover").firstMatch
        let title = app.staticTexts["playerTitle"].firstMatch
        XCTAssertLessThan(app.buttons["Свернуть"].frame.minY, status + 30, "the top row is right under the status bar")
        XCTAssertGreaterThanOrEqual(title.frame.minY - cover.frame.maxY, 15.5, "air between the cover and the title")
        XCTAssertGreaterThan(cover.frame.width, app.frame.width * 0.75, "and the cover is still big")   // 70 % with the room wasted
    }

    private var viewer: XCUIElement { app.buttons["coverViewer"] }

    /// Opens the cover, then closes it by a tap and by a drag down; a short drag leaves it open.
    private func openAndCloseCover(_ cover: XCUIElement, _ place: String) {
        let frame = cover.frame
        cover.tap()
        XCTAssertTrue(viewer.waitForExistence(timeout: 5), "\(place): cover open")
        XCTAssertFalse(cover.isHittable, "\(place): the page is under it")
        drag(from: 0.5, to: 0.56)
        XCTAssertTrue(viewer.exists, "\(place): a short drag springs back")
        viewer.pinch(withScale: 2, velocity: 2)
        XCTAssertTrue(viewer.exists, "\(place): zooming in doesn't close it")
        viewer.tap()
        wait("exists == false", viewer, "\(place): closed by a tap")
        cover.tap()
        XCTAssertTrue(viewer.waitForExistence(timeout: 5), "\(place): cover open again")
        drag(from: 0.45, to: 0.8)
        wait("exists == false", viewer, "\(place): closed by a drag")
        XCTAssertTrue(cover.isHittable, "\(place): the page is back")
        XCTAssertEqual(cover.frame, frame, "\(place): nothing moved")
    }

    func testCoverOpensFullScreenInThePlayer() {
        launch()
        openPlayer()
        let cover = app.descendants(matching: .any).matching(identifier: "playerCover").firstMatch
        openAndCloseCover(cover, "player")
        XCTAssertTrue(source.isHittable, "the player stays open")
        button("Пауза").tap()
        openAndCloseCover(cover, "player on pause")
        button("Слушать").tap()
        cover.swipeLeft()   // sideways is still the next song
        wait("NOT label CONTAINS 'Группа крови'", app.buttons["upNext"], "next song by a swipe")
        cover.swipeRight()
        wait("label CONTAINS 'Группа крови'", app.buttons["upNext"], "and back")
    }

    /// The catalog's album page, and the library's own over another page.
    func testCoverOpensFullScreenOnAlbumPages() {
        for scenario in ["album", "albumSheet"] {
            launch(scenario)
            let cover = app.descendants(matching: .any).matching(identifier: "albumCover").firstMatch
            XCTAssertTrue(cover.waitForExistence(timeout: 5), scenario)
            wait("isHittable == true", cover, "\(scenario) settled")
            openAndCloseCover(cover, scenario)
        }
    }

    func testScrubbingAndVolumeKeepThePlayerOpen() {
        launch()
        openPlayer()
        let left = app.staticTexts["1:01"]
        XCTAssertTrue(left.exists, "at 1:01")
        // The scrubber runs just above its times.
        let y = left.frame.minY - 14, width = app.frame.width
        let at = { (x: CGFloat, y: CGFloat) in self.app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }
        at(width * 0.4, y).press(forDuration: 0.05, thenDragTo: at(width * 0.8, y))
        wait("exists == false", left, "moved on from 1:01")
        XCTAssertTrue(source.isHittable, "scrubbing right doesn't close the player")
        let slider = app.sliders.firstMatch
        at(slider.frame.midX, slider.frame.midY).press(forDuration: 0.05, thenDragTo: at(width * 0.9, slider.frame.midY))
        XCTAssertTrue(source.waitForExistence(timeout: 2) && source.isHittable, "neither does the volume")
        at(3, app.frame.height * 0.3).press(forDuration: 0.05, thenDragTo: at(width * 0.8, app.frame.height * 0.3))
        XCTAssertTrue(source.waitForExistence(timeout: 2) && source.isHittable, "nor a swipe from the edge")
        drag(from: 0.3, to: 0.85)
        wait("exists == false", source, "down still closes it")
    }

    func testCoversOpenTheirPagesAndBackReturns() {
        launch()
        library.tap()
        let entries = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry-playlist:' OR identifier BEGINSWITH 'entry-album:'"))
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 5))
        for kind in ["entry-playlist:", "entry-album:"] {
            let entry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", kind)).firstMatch
            for _ in 0..<4 where !entry.isHittable || entry.frame.midY > app.frame.height * 0.7 { app.swipeUp() }
            entry.tap()
            let title = app.staticTexts["collectionTitle"].firstMatch
            if kind == "entry-playlist:" {
                XCTAssertTrue(title.waitForExistence(timeout: 5), "playlist title")
                wait("isHittable == true", title, "playlist on the screen")
            }
            let back = app.navigationBars.buttons.allElementsBoundByIndex.first { $0.isHittable }
            XCTAssertNotNil(back, "\(kind) page")
            wait("isHittable == false", entry, "\(kind) page covers the list")
            app.navigationBars.buttons.allElementsBoundByIndex.first { $0.isHittable }?.tap()
            wait("isHittable == true", entry, "back in the list from \(kind)")
        }
        // Tapping the tab again also comes back.
        entries.firstMatch.tap()
        wait("isHittable == false", entries.firstMatch, "page open")
        library.tap()
        wait("isHittable == true", entries.firstMatch, "the tab goes back to its first page")
    }

    func testTouchBesideTheRequestsClosesThemAndNothingElse() {
        launch("mainRequests")
        library.tap()
        let entry = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entry-'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        let badge = app.buttons["Заявки в работе"], panel = app.staticTexts["Заявки на скачивание"]
        for _ in 0..<2 {
            badge.tap()
            wait("isHittable == true", panel, "requests open")
            entry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            wait("exists == false", panel, "closed by a touch beside them")
            XCTAssertTrue(entry.isHittable, "the page under them didn't take the touch")
        }
        badge.tap()
        wait("isHittable == true", panel, "requests open")
        app.buttons["Поиск"].firstMatch.tap()
        wait("exists == false", panel, "closed by another tab")
    }
}
