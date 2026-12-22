import XCTest

/// Stage 5: Home's eight shelves each open their grid, and Back comes back to Home.
@MainActor
final class StageFiveUITests: XCTestCase {
    private let app = XCUIApplication()

    /// All eight shelves are on Home; three of them (songs, artists, the last one down) open their grids.
    func testHomeShelvesOpenTheirGrids() {
        continueAfterFailure = false
        app.launchEnvironment["OPENTGPLAYER_UI_SCENARIO"] = "main"
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        for shelf in ["resume", "recent", "recommended", "frequent", "artists", "albums", "playlists", "popular"] {
            let title = app.buttons["shelf-\(shelf)"]
            XCTAssertTrue(title.waitForExistence(timeout: 5), "\(shelf) on Home")
            guard ["resume", "artists", "popular"].contains(shelf) else { continue }
            // Into the upper half: the floating dock covers the bottom of the page.
            for _ in 0..<8 where !title.isHittable || title.frame.midY > app.frame.height * 0.6 { app.swipeUp() }
            title.tap()
            XCTAssertTrue(app.staticTexts["shelfPage-\(shelf)"].waitForExistence(timeout: 5), "\(shelf) grid")
            app.navigationBars.buttons.allElementsBoundByIndex.first { $0.isHittable }?.tap()
            XCTAssertTrue(app.buttons["shelf-resume"].waitForExistence(timeout: 5), "back on Home after \(shelf)")
        }
    }
}
