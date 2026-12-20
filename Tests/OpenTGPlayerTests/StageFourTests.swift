import XCTest
@testable import OpenTGPlayer

/// Stage 4 (docs/v3-plan.md): search history, playlist creation that only reports a saved playlist.
@MainActor
final class StageFourTests: XCTestCase {
    func testHistoryKeepsTenNewestFirstWithoutRepeats() {
        var items: [String] = []
        for n in 1...12 { items = SearchHistory.adding("query \(n)", to: items) }
        XCTAssertEqual(items.count, 10)
        XCTAssertEqual(items.first, "query 12")
        XCTAssertEqual(items.last, "query 3")

        items = SearchHistory.adding("  QUERY 5 ", to: items)   // again, other case: moves up, not twice
        XCTAssertEqual(items.first, "QUERY 5")
        XCTAssertEqual(items.filter { $0.lowercased() == "query 5" }.count, 1)
        XCTAssertEqual(items.count, 10)

        XCTAssertEqual(SearchHistory.adding("   ", to: items), items)
        XCTAssertEqual(SearchHistory.adding("Кино", to: []).first, "Кино")
    }

    func testHistoryIsKeptApartForEachStorage() {
        SearchHistory.save(["linkin"], storage: 1)
        SearchHistory.save(["кино"], storage: 2)
        XCTAssertEqual(SearchHistory.load(storage: 1), ["linkin"])
        XCTAssertEqual(SearchHistory.load(storage: 2), ["кино"])
        SearchHistory.save([], storage: 1)
        XCTAssertEqual(SearchHistory.load(storage: 1), [])
        SearchHistory.save([], storage: 2)
    }

    func testCreatedPlaylistIsInSQLiteBeforeItsIdComesBack() async {
        let path = Fixtures.database()
        let library = LibraryStore(path: path, readAllNow: true)
        let name = "Очень длинное название плейлиста для поездки по всей России 🚗"
        guard let id = library.createPlaylist(name) else { return XCTFail("no id") }
        var stored: String?
        SQLiteDB(path: path).query("SELECT name FROM playlists WHERE id = ?", [id]) { stored = $0.string(0) }
        XCTAssertEqual(stored, name)

        library.add([Fixtures.id(101)], to: id)
        for _ in 0..<200 where library.playlist(id)?.songIds != [Fixtures.id(101)] {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(library.playlist(id)?.name, name)
        XCTAssertEqual(library.playlist(id)?.songIds, [Fixtures.id(101)])
    }

    func testEmptyNameGetsADefault() {
        let library = Fixtures.library(empty: true)
        guard let id = library.createPlaylist("   ") else { return XCTFail("no id") }
        XCTAssertGreaterThan(id, 0)
    }
}
