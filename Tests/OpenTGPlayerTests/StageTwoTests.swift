import XCTest
@testable import OpenTGPlayer

/// Stage 2 (docs/v3-plan.md): one album page, shared counts, album management and downloads.
@MainActor
final class StageTwoTests: XCTestCase {
    private let albumId: Int64 = 5_284_358_45

    private func insertSong(_ db: SQLiteDB, message: Int64, trackNo: Int, trackUid: String?, downloaded: Bool,
                            albumKey: String?, title: String? = nil) {
        db.run("""
        INSERT INTO songs(id, chat_id, message_id, title, artist, album, duration, file_name, mime, size, date, added_at,
            liked, liked_at, local_file, topic_id, album_key, track_no, track_uid)
        VALUES(?, ?, ?, ?, 'Linkin Park', '', 180, ?, 'audio/mp4', 8000000, 0, 0, 0, 0, ?, 1, ?, ?, ?)
        """, [Fixtures.id(message), Fixtures.chat, message, title ?? "Track \(trackNo)", "\(message).m4a",
              downloaded ? "\(message).m4a" : nil, albumKey, trackNo, trackUid])
    }

    /// A fixture library with a 13-track Meteora card: `inTG` tracks in Telegram, the first `downloaded`
    /// of them on the phone; extra rows are duplicate messages of the same recordings.
    private func makeLibrary(inTG: Int, downloaded: Int,
                             duplicates: [(track: Int, downloaded: Bool)] = []) -> (LibraryStore, [Catalog.Track]) {
        let path = Fixtures.database(empty: true)
        let db = SQLiteDB(path: path)
        db.run("INSERT INTO chats(chat_id, title) VALUES(?, 'Music')", [Fixtures.chat])
        db.run("INSERT INTO artists(chat_id, topic_id, name) VALUES(?, 1, 'Linkin Park')", [Fixtures.chat])
        db.run("""
        INSERT INTO albums(chat_id, key, title, year, kind, topic_id, card_message_id, itunes_id)
        VALUES(?, 'tm_a1', 'Meteora', 2003, 'album', 1, 100, ?)
        """, [Fixtures.chat, albumId])
        var tracks: [Catalog.Track] = []
        for n in 1...13 {
            tracks.append(Catalog.Track(id: 1_000 + Int64(n), albumId: albumId, title: "Track \(n)",
                                        artist: "Linkin Park", album: "Meteora", number: n, disc: 1, duration: 180,
                                        preview: nil, artwork: nil, link: nil, year: 2003, sequence: n))
        }
        var message: Int64 = 1_000
        if inTG > 0 {
            for n in 1...inTG {
                message += 1
                insertSong(db, message: message, trackNo: n, trackUid: "tr_\(n)", downloaded: n <= downloaded, albumKey: "tm_a1")
            }
        }
        for duplicate in duplicates {
            message += 1
            insertSong(db, message: message, trackNo: duplicate.track, trackUid: "tr_\(duplicate.track)",
                       downloaded: duplicate.downloaded, albumKey: "tm_a1")
        }
        return (LibraryStore(path: path, readAllNow: true), tracks)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testAlbumCountsByCatalogTrackIDsForAllCombinations() {
        for (inTG, downloaded) in [(0, 0), (1, 1), (8, 3), (13, 3), (13, 13)] {
            let (library, tracks) = makeLibrary(inTG: inTG, downloaded: downloaded)
            let expected = AlbumCounts(total: 13, inTG: inTG, onPhone: downloaded)
            XCTAssertEqual(library.albumCounts(tracks: tracks), expected, "\(inTG)/\(downloaded) by catalog ids")
            let card = library.album("tm_a1")!
            XCTAssertEqual(library.albumCounts(album: card, total: 13), expected,
                           "library and album share one counting base (\(inTG)/\(downloaded))")
        }
    }

    func testDuplicateMessagesCountOnce() {
        let (library, tracks) = makeLibrary(inTG: 13, downloaded: 3,
                                            duplicates: [(5, true), (5, false)])
        let expected = AlbumCounts(total: 13, inTG: 13, onPhone: 4)
        XCTAssertEqual(library.albumCounts(tracks: tracks), expected)
        XCTAssertEqual(library.albumCounts(album: library.album("tm_a1")!, total: 13), expected)
    }

    func testUnknownReleaseSizeShowsCountsWithoutDenominator() {
        let unknown = AlbumCounts(total: 0, inTG: 8, onPhone: 3)
        XCTAssertEqual(unknown.text(8), "8")
        XCTAssertEqual(unknown.text(3), "3")
        let known = AlbumCounts(total: 13, inTG: 8, onPhone: 3).text(8)
        XCTAssertTrue(known.contains("8") && known.contains("13"), known)
        // How much is in TG / on the phone is the badge's ring alone: no caption under the tile (2026-12-20).
        XCTAssertNil(AlbumState.inTG(have: 8, of: 0).caption)
        XCTAssertNil(AlbumState.onPhone(have: 3, of: 13).caption)
    }

    func testAlbumOwnershipIsByItunesIDOnly() {
        let path = Fixtures.database()
        SQLiteDB(path: path).run("UPDATE albums SET itunes_id = ? WHERE key = 'tm_a1'", [albumId])
        let library = LibraryStore(path: path, readAllNow: true)
        let meteora = Catalog.Album(id: albumId, title: "Meteora", artist: "Linkin Park", artistId: 1,
                                    year: 2003, count: 13, artwork: nil, link: nil)
        XCTAssertEqual(library.ownedAlbum(meteora)?.id, "tm_a1")
        let deluxe = Catalog.Album(id: albumId + 1, title: "Meteora (Deluxe Edition)", artist: "Linkin Park",
                                   artistId: 1, year: 2003, count: 20, artwork: nil, link: nil)
        XCTAssertNil(library.ownedAlbum(deluxe))

        // A card without the id: the same name by the same artist is not proof of ownership.
        let plain = LibraryStore(path: Fixtures.database(), readAllNow: true)
        XCTAssertNil(plain.ownedAlbum(Catalog.Album(id: 111, title: "Meteora", artist: "Linkin Park", artistId: 1,
                                                    year: 2003, count: 13, artwork: nil, link: nil)))
    }

    func testHideRemovesDownloadsAndQueueThenUnhideRestoresWithoutFiles() async {
        let library = Fixtures.library()
        Fixtures.stagePlayer(library)   // Numb (Meteora, downloaded) is playing
        let meteora = library.album("tm_a1")!
        XCTAssertTrue(PlayerController.shared.queue.contains { $0.id == Fixtures.id(104) })
        XCTAssertTrue(library.hide(meteora))
        await waitUntil { library.album("tm_a1") == nil && library.song(Fixtures.id(104)) == nil }
        XCTAssertNil(library.album("tm_a1"))
        XCTAssertFalse(PlayerController.shared.queue.contains { $0.id == Fixtures.id(104) })
        XCTAssertFalse(PlayerController.shared.isPlaying)
        let hidden = library.hiddenItems.first { $0.kind == "album" && $0.key == "tm_a1" }
        XCTAssertNotNil(hidden)

        library.unhide(hidden!)
        await waitUntil { library.album("tm_a1") != nil }
        let back = library.songs(in: .album("tm_a1"))
        XCTAssertEqual(back.count, 4)
        XCTAssertTrue(back.allSatisfy { !$0.isDownloaded })
        XCTAssertEqual(library.albumCounts(album: library.album("tm_a1")!, total: 13),
                       AlbumCounts(total: 13, inTG: 4, onPhone: 0))
    }

    func testHideKeepsIndependentCopiesInPlaylistTopics() async {
        let path = Fixtures.database()
        let db = SQLiteDB(path: path)
        insertSong(db, message: 900, trackNo: 13, trackUid: "tr_104", downloaded: false, albumKey: nil,
                   title: "Numb (playlist copy)")
        db.run("UPDATE songs SET topic_id = 9 WHERE message_id = 900")
        let library = LibraryStore(path: path, readAllNow: true)
        XCTAssertNotNil(library.song(Fixtures.id(900)))
        XCTAssertTrue(library.hide(library.album("tm_a1")!))
        await waitUntil { library.album("tm_a1") == nil }
        XCTAssertNil(library.song(Fixtures.id(104)))
        XCTAssertNotNil(library.song(Fixtures.id(900)))
    }

    func testFailedDeleteKeepsCardDownloadsAndAllowsAnotherTry() async {
        let library = Fixtures.library()
        let meteora = library.album("tm_a1")!
        let songs = Set(library.songs(in: .album("tm_a1")).map(\.id))
        let deleted = await library.deleteFromTelegram(meteora)
        XCTAssertFalse(deleted)
        XCTAssertEqual(library.album("tm_a1")?.id, "tm_a1")
        XCTAssertEqual(Set(library.songs(in: .album("tm_a1")).map(\.id)), songs)
        XCTAssertEqual(library.song(Fixtures.id(104))?.isDownloaded, true)
        XCTAssertFalse(library.isDeleting(meteora))
    }

    func testConfirmationBindsToTheCardInTheCurrentStorage() {
        let library = Fixtures.library()
        var foreign = library.album("tm_a1")!
        foreign.chatId = -999
        XCTAssertFalse(library.albumStillInStorage(foreign))
        XCTAssertFalse(library.hide(foreign))
        XCTAssertFalse(library.removeAlbumDownloads(foreign))
        XCTAssertNotNil(library.album("tm_a1"))
        XCTAssertTrue(library.song(Fixtures.id(104))?.isDownloaded == true)
    }

    /// "Back In Black" in Popular played a concert: the same name and length, another recording.
    func testConcertNeverStandsInForTheStudioSong() {
        for concert in ["River Plate 1996", "Highway To Melbourne 1988", "Live in Rio", "Концерт во МХАТе", "Song (Live - Remastered)"] {
            XCTAssertTrue(CatalogMatch.isConcert(concert), concert)
        }
        for studio in ["", "1984", "Oliver", "Best of 2015", "The Very Best Of The Rolling Stones 1964-1971", "Abbey Road (Remastered 2009)"] {
            XCTAssertFalse(CatalogMatch.isConcert(studio), studio)
        }

        let path = Fixtures.database(empty: true)
        let db = SQLiteDB(path: path)
        db.run("INSERT INTO chats(chat_id, title) VALUES(?, 'Music')", [Fixtures.chat])
        db.run("INSERT INTO artists(chat_id, topic_id, name) VALUES(?, 1, 'Linkin Park')", [Fixtures.chat])
        for (message, uid, title, album) in [(1, "aaaaaaa", "Numb", "River Plate 1996"), (2, "bbbbbbb", "Faint", "Greatest Hits"),
                                             (3, "ccccccc", "Faint", "Meteora"), (4, "ddddddd", "Runaway", "")] {
            insertSong(db, message: Int64(message), trackNo: 0, trackUid: uid, downloaded: false, albumKey: nil, title: title)
            if !album.isEmpty { db.run("INSERT INTO track_albums(uid, album) VALUES(?, ?)", [uid, album]) }
        }
        let library = LibraryStore(path: path, readAllNow: true)
        func found(_ title: String, _ album: String) -> Int64? {
            library.librarySong(title: title, artist: "Linkin Park", album: album, duration: 181)?.messageId
        }
        XCTAssertNil(found("Numb", "Meteora"), "only a concert of it: the sample and the order button")
        XCTAssertEqual(found("Numb", "River Plate 1996"), 1, "the concert itself was asked for")
        XCTAssertEqual(found("Faint", "Meteora"), 3, "the same album first")
        XCTAssertNotNil(found("Faint", "Another Album"), "a collection has the studio song too")
        XCTAssertEqual(found("Runaway", "Hybrid Theory"), 4, "an unknown album isn't held against it")
    }

    /// iTunes states 11 tracks for an album of 10 songs: all ten in Telegram is the whole album.
    func testAlbumIsWholeByItsSongListNotByTheStatedCount() {
        let library = Fixtures.library(), card = library.album("tm_a1")!, id: Int64 = 9_000_002
        let have = library.albumCounts(album: card).inTG
        defer { Catalog.forgetCachedAlbum(id) }
        let state = { AlbumState.of(card, itunesId: id, total: have + 1, library: library, requests: RequestStore.shared) }
        let share = { (state: AlbumState?) -> Int? in
            switch state {
            case .inTG(_, let of)?, .onPhone(_, let of)?: return of
            default: return nil
            }
        }
        XCTAssertEqual(share(state()), have + 1)   // nothing better known yet
        Catalog.rememberCount(id: id, count: have)
        XCTAssertEqual(share(state()), have)
    }

    func testSavedTracklistIsKeptForOfflineViewing() {
        let album = Catalog.Album(id: 9_000_001, title: "Cached", artist: "Band", artistId: 1, year: 2020,
                                  count: 2, artwork: nil, link: nil)
        let tracks = [
            Catalog.Track(id: 9_000_011, albumId: album.id, title: "One", artist: "Band", album: "Cached",
                          number: 1, disc: 1, duration: 100, preview: URL(string: "https://example.com/1.m4a"),
                          artwork: nil, link: nil, year: 2020, sequence: 1),
            Catalog.Track(id: 9_000_012, albumId: album.id, title: "Two", artist: "Band", album: "Cached",
                          number: 2, disc: 1, duration: 120, preview: nil, artwork: nil, link: nil,
                          year: 2020, sequence: 2),
        ]
        defer { Catalog.forgetCachedAlbum(album.id) }
        Catalog.saveCachedAlbum(album, tracks: tracks)
        Catalog.rememberCount(id: album.id, count: tracks.count)
        XCTAssertEqual(Catalog.cachedAlbum(album.id)?.album, album)
        XCTAssertEqual(Catalog.cachedAlbum(album.id)?.tracks, tracks)
        XCTAssertEqual(Catalog.cachedCount(id: album.id), 2)
    }
}
