import XCTest
@testable import OpenTGPlayer

/// The library's lookups over the fixture library (OpenTGPlayer/Debug/Fixtures.swift).
@MainActor
final class LibraryTests: XCTestCase {
    private func titles(_ songs: [Song]) -> [String] { songs.map(\.title) }

    func testAlbumIsInTrackOrderWhateverTheOrderAdded() {
        let library = Fixtures.library()
        XCTAssertEqual(titles(library.songs(in: .album("tm_a1"))), ["Foreword", "Don't Stay", "Somewhere I Belong", "Numb"])
    }

    func testArtistPageHasNewestAlbumFirstThenItsTracks() {
        let library = Fixtures.library()
        XCTAssertEqual(titles(library.songs(in: .artist(2))), ["Группа крови", "Закрой за мной дверь, я ухожу", "Звезда по имени Солнце"])
    }

    func testPlaylistKeepsItsOrderAndDropsSongsThatAreGone() {
        let path = Fixtures.database()
        SQLiteDB(path: path).run("DELETE FROM songs WHERE message_id = 201")
        let library = LibraryStore(path: path, readAllNow: true)
        XCTAssertEqual(titles(library.songs(in: .playlist(library.playlists[0].id))), ["Numb", Fixtures.longTitle, "Track 07"])
    }

    func testLikedNewestLikeFirst() {
        let library = Fixtures.library()
        XCTAssertEqual(titles(library.songs(in: .liked)), [Fixtures.longTitle, "Группа крови", "Numb", "Don't Stay"])
    }

    /// A second copy of Numb (104): a playlist topic holds the same recording (#tr_104) as its album.
    private func databaseWithNumbTwice() -> String {
        let path = Fixtures.database()
        SQLiteDB(path: path).run("""
        INSERT INTO songs(id, chat_id, message_id, title, artist, album, duration, file_name, mime, size, date, added_at, liked,
            liked_at, track_uid)
        SELECT ?, chat_id, 900, title, artist, album, duration, file_name, mime, size, date, added_at, liked, liked_at, track_uid
        FROM songs WHERE message_id = 104
        """, [Fixtures.id(900)])
        return path
    }

    func testLikedJsonMarksEveryCopyInItsOrderAndAFresherTapStands() {
        let path = databaseWithNumbTwice()
        let library = LibraryStore(path: path, readAllNow: true)
        let db = SQLiteDB(path: path)
        db.run("INSERT INTO like_pending(uid, liked, at, sent) VALUES('tr_203', 1, 2000, 2000)")   // tapped after liked.json was written
        db.run("INSERT INTO like_pending(uid, liked, at, sent) VALUES('tr_201', 0, 100, 100)")     // long before: liked.json has the last word
        db.run("INSERT INTO like_pending(uid, liked, at, sent) VALUES('tr_202', 1, 50, 0)")        // never got out: stands, sent later
        library.applyLiked((at: 1500, uids: ["tr_201", "tr_104"]), chatId: Fixtures.chat)
        let reread = LibraryStore(path: path, readAllNow: true)
        // Don't Stay and the long one were liked only on this phone: liked.json doesn't have them.
        XCTAssertEqual(titles(reread.songs(in: .liked)), ["Звезда по имени Солнце", "Группа крови", "Numb", "Закрой за мной дверь, я ухожу"])
        XCTAssertEqual(reread.songs(in: .liked)[2].id, Fixtures.id(104))   // the downloaded copy
        XCTAssertEqual(reread.song(Fixtures.id(900))?.liked, true)
        var left: [String] = []
        db.query("SELECT uid FROM like_pending ORDER BY uid") { row in left.append(row.string(0) ?? "") }
        XCTAssertEqual(left, ["tr_202", "tr_203"])
    }

    func testTapIsSentAsOneCommandAndEveryCopyFlips() async {
        final class Sent { var texts: [String] = [] }
        let sent = Sent()
        let path = databaseWithNumbTwice()
        SQLiteDB(path: path).run("UPDATE chats SET orders_topic = 7")
        let library = LibraryStore(path: path, readAllNow: true)
        let off = expectation(description: "unlike sent")
        library.sendCommand = { _, topic, text in XCTAssertEqual(topic, 7); sent.texts.append(text); off.fulfill() }
        library.toggleLike(Fixtures.id(104))   // Numb was liked: off on both copies, one command
        await fulfillment(of: [off], timeout: 2)
        XCTAssertEqual(sent.texts.count, 1)
        XCTAssertTrue(sent.texts[0].hasPrefix("#tmtracklike\ntrack: tr_104\naction: remove\nat: "), sent.texts[0])
        XCTAssertEqual(library.song(Fixtures.id(900))?.liked, false)
        XCTAssertFalse(library.songs(in: .liked).map(\.title).contains("Numb"))
        let failed = expectation(description: "like fails to send")
        library.sendCommand = { _, _, _ in failed.fulfill(); throw URLError(.notConnectedToInternet) }
        library.toggleLike(Fixtures.id(900))
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(library.song(Fixtures.id(104))?.liked, true)   // the tap stands on the phone
        library.sendCommand = { _, _, text in sent.texts.append(text) }
        await library.sendTaps(olderThan: .infinity)                  // the next sync sends it
        XCTAssertEqual(sent.texts.count, 2)
        XCTAssertTrue(sent.texts[1].contains("track: tr_104\naction: add\n"), sent.texts[1])
        await library.sendTaps(olderThan: .infinity)                  // and only once
        XCTAssertEqual(sent.texts.count, 2)
    }

    @MainActor
    func testSampleLikeIsKeptAndSentWithItsCatalogNames() async {
        final class Sent { var texts: [String] = [] }
        let sent = Sent()
        let path = databaseWithNumbTwice()
        let library = LibraryStore(path: path, readAllNow: true)
        library.sendCommand = { _, _, text in sent.texts.append(text) }
        let war = Catalog.Track(id: 1590025474, albumId: 777, title: "Война", artist: "Кино", album: "Группа крови", number: 3,
                                disc: 1, duration: 248, preview: nil, artwork: nil, link: nil, year: 1988)
        XCTAssertFalse(library.isLiked(war))
        library.toggleLike(war)                                   // no server yet: kept, not sent
        XCTAssertTrue(library.isLiked(war))
        XCTAssertEqual(OwnedState.of(war, library: library, requests: RequestStore.shared), .requested(.queued))   // ⊕ → waiting
        await library.sendTaps(olderThan: .infinity)
        XCTAssertEqual(sent.texts, [])
        SQLiteDB(path: path).run("UPDATE chats SET orders_topic = 7")
        await library.sendTaps(olderThan: .infinity)
        XCTAssertEqual(sent.texts.count, 1)
        XCTAssertTrue(sent.texts[0].hasPrefix("#tmtracklike\ncatalog: 1590025474\nsong: Кино — Война\nalbum: Группа крови\nduration: 248\naction: add\nat: "),
                      sent.texts[0])
        XCTAssertTrue(LibraryStore(path: path, readAllNow: true).isLiked(war))   // survives a restart
        library.toggleLike(war)
        XCTAssertFalse(library.isLiked(war))
        XCTAssertEqual(OwnedState.of(war, library: library, requests: RequestStore.shared), .missing)
    }

    @MainActor
    func testAlbumLikeWaitsInTheOutboxUntilTelegramTakesIt() async {
        final class Sent { var texts: [String] = [] }
        let sent = Sent()
        let path = databaseWithNumbTwice()
        let library = LibraryStore(path: path, readAllNow: true)
        library.sendCommand = { _, _, text in sent.texts.append(text) }
        library.queueCommand(key: "album:528435845", "#tmlike\nalbum: Linkin Park — Meteora (2003)\nitunes: 528435845")
        await library.sendTaps(olderThan: .infinity)          // no server yet: kept, not lost
        XCTAssertEqual(sent.texts, [])
        library.queueCommand(key: "album:528435845", "#tmunlike\nalbum: Linkin Park — Meteora (2003)\nitunes: 528435845")
        SQLiteDB(path: path).run("UPDATE chats SET orders_topic = 7")
        library.sendCommand = { _, _, _ in throw URLError(.notConnectedToInternet) }
        await library.sendTaps(olderThan: .infinity)          // no network: still kept
        library.sendCommand = { _, _, text in sent.texts.append(text) }
        await library.sendTaps(olderThan: .infinity)
        await library.sendTaps(olderThan: .infinity)
        XCTAssertEqual(sent.texts, ["#tmunlike\nalbum: Linkin Park — Meteora (2003)\nitunes: 528435845"])   // the newer one, once
    }

    func testSearchIsCaseInsensitiveInCyrillicAndNeedsEveryWord() {
        let library = Fixtures.library()
        // The album's title is searched too: every song of "Группа крови" matches.
        XCTAssertEqual(titles(library.songs(sortedBy: .title, matching: "группа КРОВИ")),
                       ["Группа крови", "Закрой за мной дверь, я ухожу", "Звезда по имени Солнце"])
        XCTAssertEqual(titles(library.songs(sortedBy: .title, matching: "кино звезда")), ["Звезда по имени Солнце"])
        XCTAssertEqual(library.songs(sortedBy: .title, matching: "numb nothing").count, 0)
        XCTAssertEqual(library.songs(sortedBy: .recent, matching: "").count, 9)
    }

    func testSortByArtistPutsNamelessSongUnderUnknownArtist() {
        let library = Fixtures.library()
        let artists = library.songs(sortedBy: .artist).map(\.displayArtist)
        XCTAssertEqual(artists, artists.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
        XCTAssertTrue(artists.contains("Unknown Artist"))
    }

    func testHiddenAlbumAndArtistLeaveEveryList() {
        let path = Fixtures.database()
        let db = SQLiteDB(path: path)
        db.run("INSERT INTO hidden VALUES('album', 'tm_a1', 'Meteora')")
        db.run("INSERT INTO hidden VALUES('artist', '3', 'x')")
        let library = LibraryStore(path: path, readAllNow: true)
        XCTAssertEqual(library.albums.map(\.id), ["tm_a2"])
        XCTAssertEqual(library.artists.map(\.name), ["Linkin Park", "Кино"])
        XCTAssertNil(library.song(Fixtures.id(104)))
        XCTAssertNil(library.song(trackUid: "tr_301"))
        XCTAssertNotNil(library.song(Fixtures.id(401)))
    }

    func testSongsOfAnAlbumTakeItsCover() {
        let library = Fixtures.library()
        XCTAssertEqual(library.song(Fixtures.id(104))?.artworkURL, library.album("tm_a1")?.coverURL)
        XCTAssertNil(library.song(Fixtures.id(401))?.artworkURL)
    }

    func testEmptyLibrary() {
        let library = Fixtures.library(empty: true)
        XCTAssertTrue(library.songs.isEmpty)
        XCTAssertTrue(library.songs(sortedBy: .title, matching: "x").isEmpty)
        XCTAssertNil(library.storage)
    }
}

/// Small pure helpers the pages lean on.
final class FormatTests: XCTestCase {
    func testTime() {
        XCTAssertEqual(Format.time(0), "0:00")
        XCTAssertEqual(Format.time(-5), "0:00")
        XCTAssertEqual(Format.time(.nan), "0:00")
        XCTAssertEqual(Format.time(.infinity), "0:00")
        XCTAssertEqual(Format.time(59.9), "0:59")
        XCTAssertEqual(Format.time(3725), "1:02:05")
    }

    func testFileExtensionFromNameElseMime() {
        func song(_ name: String, _ mime: String) -> Song {
            Song(id: "x", chatId: 0, messageId: 0, title: "", artist: "", album: "", duration: 0, fileName: name, mime: mime,
                 size: 0, date: 0, addedAt: 0, artworkURL: nil, liked: false, likedAt: 0, localFile: nil)
        }
        XCTAssertEqual(song("a.FLAC", "audio/mp4").fileExtension, "flac")
        XCTAssertEqual(song("noext", "audio/x-m4a").fileExtension, "m4a")
        XCTAssertEqual(song("", "audio/x-flac").fileExtension, "flac")
        XCTAssertEqual(song("", "application/octet-stream").fileExtension, "mp3")
    }

    func testCatalogKeyKeepsCyrillicAndDropsEditionNoise() {
        XCTAssertEqual(CatalogMatch.key("Группа крови"), "группакрови")
        XCTAssertNotEqual(CatalogMatch.key("Кино"), CatalogMatch.key("Звери"))
        XCTAssertEqual(CatalogMatch.key("Numb (Remastered 2023)"), CatalogMatch.key("numb"))
        XCTAssertEqual(CatalogMatch.key("Beyoncé"), CatalogMatch.key("Beyonce"))
        XCTAssertNotEqual(CatalogMatch.exactKey("Meteora (Deluxe Edition)"), CatalogMatch.exactKey("Meteora"))
    }

    func testCatalogSameAllowsThreeSecondsAndPartOfTheArtist() {
        let song = Song(id: "x", chatId: 0, messageId: 0, title: "Numb", artist: "Linkin Park", album: "", duration: 185,
                        fileName: "", mime: "", size: 0, date: 0, addedAt: 0, artworkURL: nil, liked: false, likedAt: 0, localFile: nil)
        XCTAssertTrue(CatalogMatch.same(song, title: "Numb", artist: "Linkin Park", duration: 188))
        XCTAssertFalse(CatalogMatch.same(song, title: "Numb", artist: "Linkin Park", duration: 189))
        XCTAssertTrue(CatalogMatch.same(song, title: "Numb", artist: "Linkin Park & Jay-Z", duration: 0))
        XCTAssertFalse(CatalogMatch.same(song, title: "Numb", artist: "", duration: 185))
        XCTAssertFalse(CatalogMatch.same(song, title: "Faint", artist: "Linkin Park", duration: 185))
    }

    func testCleanTitle() {
        XCTAssertEqual(ArtworkService.clean("Numb (Official Video) [HD]"), "Numb")
        XCTAssertEqual(ArtworkService.clean("Song feat. Someone Else"), "Song")
        XCTAssertEqual(ArtworkService.clean("track.mp3"), "track")
    }
}

/// A shake's bug report: what it keeps, the note, and Cancel dropping it.
@MainActor
final class BugReportTests: XCTestCase {
    func testCaptureKeepsStateAndLogsThenNoteOrDiscard() throws {
        Log.info("test", "a line before the bug")
        let (number, report) = BugReport.capture()
        let files = try FileManager.default.contentsOfDirectory(atPath: report.path)
        XCTAssertTrue(files.contains("state.txt"), "\(files)")
        XCTAssertTrue(files.contains("app.log"), "\(files)")
        let log = try String(contentsOf: report.appendingPathComponent("app.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("bug: #\(number) marked"), "the mark is in the copy")
        XCTAssertTrue(report.lastPathComponent.hasPrefix(String(format: "%03d-", number)))

        BugReport.note("  плеер не переключил трек \n", number: number, in: report)
        XCTAssertEqual(try String(contentsOf: report.appendingPathComponent("note.txt"), encoding: .utf8), "плеер не переключил трек")

        let (next, second) = BugReport.capture()
        XCTAssertEqual(next, number + 1)
        BugReport.discard(next, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        try FileManager.default.removeItem(at: report)
    }
}
