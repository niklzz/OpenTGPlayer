import XCTest
@testable import OpenTGPlayer

/// Stage 5 (docs/v3-plan.md): the listening history behind Continue Listening and You Play Often.
@MainActor
final class StageFiveTests: XCTestCase {
    override func tearDown() async throws {
        PlayerController.shared.stage([])
        PlayerController.shared.recordListen = { LibraryStore.shared.recordListen(songId: $0, collection: $1) }
        PlayerController.loadsMedia = Fixtures.uiScenario == nil
    }

    private func play(_ counter: inout ListenCounter, from: Double, to: Double, duration: Double) -> Int {
        var hits = 0
        var time = from
        while time <= to {
            if counter.advance(to: time, duration: duration) { hits += 1 }
            time += 0.25
        }
        return hits
    }

    func testHalfASongCountsOnceAndSkipsDont() {
        var counter = ListenCounter()
        XCTAssertEqual(play(&counter, from: 0, to: 89, duration: 185), 0)
        XCTAssertEqual(play(&counter, from: 89.25, to: 185, duration: 185), 1)   // past 92.5 s: once

        counter.reset()   // a seek to the end adds nothing
        _ = counter.advance(to: 0, duration: 185)
        _ = counter.advance(to: 180, duration: 185)
        XCTAssertFalse(counter.advance(to: 180.25, duration: 185))
        XCTAssertLessThan(counter.heard, 1)

        counter.reset()   // a long song: four minutes are enough
        XCTAssertEqual(play(&counter, from: 0, to: 241, duration: 3725), 1)

        counter.reset()   // a 13-second intro never counts
        XCTAssertEqual(play(&counter, from: 0, to: 13, duration: 13), 0)
    }

    func testPlayerRecordsFullListensWithTheirCollectionAndNeverSamples() {
        PlayerController.loadsMedia = false
        let library = Fixtures.library()
        let player = PlayerController.shared
        var recorded: [(String, SongCollection?)] = []
        player.recordListen = { recorded.append(($0, $1)) }

        player.play([library.song(Fixtures.id(104))!], from: "Road Trip", collection: .playlist(1))
        for step in 0...400 { player.heard(Double(step) * 0.25) }
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.0, Fixtures.id(104))
        XCTAssertEqual(recorded.first?.1, .playlist(1))

        player.play([library.song(Fixtures.id(201))!])   // from a list without a collection: its album
        for step in 0...600 { player.heard(Double(step) * 0.25) }
        XCTAssertEqual(recorded.last?.1, .album("tm_a2"))

        recorded = []
        player.playSample(Fixtures.sampleTrack)
        for step in 0...400 { player.heard(Double(step) * 0.25) }
        XCTAssertTrue(recorded.isEmpty)
    }

    func testHistoryIsPerStorageNewestAndMostPlayedAndCanBeCleared() async {
        let path = Fixtures.database()
        // Another storage's listens never show here.
        SQLiteDB(path: path).run("INSERT INTO listens(chat_id, song_id, collection, at) VALUES(-2002, 'x', 'album:tm_a3', 9e9)")
        let library = LibraryStore(path: path, readAllNow: true)
        XCTAssertEqual(library.listening.recent, [.playlist(1), .album("tm_a1"), .album("tm_a2"), .liked])
        XCTAssertEqual(library.listening.frequent, [.album("tm_a1"), .playlist(1), .album("tm_a2"), .liked])

        library.recordListen(songId: Fixtures.id(301), collection: .album("tm_a3"))
        for _ in 0..<200 where library.listening.recent.first != .album("tm_a3") { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(library.listening.recent.first, .album("tm_a3"))

        library.clearListeningHistory()
        for _ in 0..<200 where !library.listening.recent.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(library.listening, ListeningSummary())
        var left = 0
        SQLiteDB(path: path).query("SELECT COUNT(*) FROM listens WHERE chat_id = -2002") { left = $0.int(0) }
        XCTAssertEqual(left, 1)
    }

    func testSchemaOpensAgainWithoutLosingHistory() {
        let path = Fixtures.database()
        _ = LibraryStore(path: path, readAllNow: true)
        let again = LibraryStore(path: path, readAllNow: true)   // the migration runs twice
        XCTAssertEqual(again.listening.recent.count, 4)
    }

    func testHistoryKeysRoundTripAndGoneCollectionsDrop() async {
        for collection: SongCollection in [.liked, .playlist(7), .album("tm_x"), .artist(3)] {
            XCTAssertEqual(collection.historyKey.flatMap(SongCollection.init(historyKey:)), collection)
        }
        XCTAssertNil(SongCollection.all.historyKey)
        XCTAssertNil(SongCollection(historyKey: "playlist:abc"))

        let library = Fixtures.library()
        library.deletePlaylist(1)
        for _ in 0..<200 where library.playlist(1) != nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        let items = HomeItems(library: library, requests: .shared, photos: .shared)
        XCTAssertFalse(items.resume().contains { $0.id == "playlist:1" })
        XCTAssertEqual(items.resume().first?.id, "album:tm_a1")
    }

    func testArtistsAndAlbumsOnHomeStartWithTheLastAdded() {
        let library = Fixtures.library()
        let items = HomeItems(library: library, requests: .shared, photos: .shared)
        let artists = library.artists.map { artist in library.songs(in: .artist(artist.id)).map(\.addedAt).max() ?? 0 }
        XCTAssertGreaterThan(Set(artists).count, 1)
        XCTAssertEqual(items.artists().map(\.added), artists.sorted(by: >))
        // Albums still arriving are pinned first (.infinity), the liked ones of the catalog come last (0).
        let albums = items.albums()
        XCTAssertEqual(albums.map(\.added), albums.map(\.added).sorted(by: >))
        XCTAssertEqual(Set(albums.map(\.id)).count, albums.count)
        XCTAssertTrue(library.albums.allSatisfy { album in albums.contains { $0.id == "album:\(album.id)" } })
    }
}
