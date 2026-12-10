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
