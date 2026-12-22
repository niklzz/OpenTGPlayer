import XCTest
@testable import OpenTGPlayer

/// Stage 1 (docs/v3-plan.md): dead ends and false actions.
@MainActor
final class StageOneTests: XCTestCase {
    private func titles(_ songs: [Song]) -> [String] { songs.map(\.title) }

    /// Playlist page: rows, Play and Shuffle share one filtered list; offline keeps only downloads.
    func testPlaylistOfflineFilterYieldsOnlyLocalTracks() {
        let library = Fixtures.library()
        let playlist = library.playlists[0]   // Road Trip: 4 songs, only Numb is downloaded
        let all = library.songs(in: .playlist(playlist.id), offline: false, query: "")
        XCTAssertEqual(all.count, 4)
        let offline = library.songs(in: .playlist(playlist.id), offline: true, query: "")
        XCTAssertEqual(titles(offline), ["Numb"])
        XCTAssertTrue(offline.allSatisfy(\.isDownloaded))
        XCTAssertEqual(titles(library.songs(in: .playlist(playlist.id), offline: true, query: "numb")), ["Numb"])
        XCTAssertTrue(library.songs(in: .playlist(playlist.id), offline: true, query: "кровь").isEmpty)
    }

    /// The button of a failed album order says what is left to get, not just "again".
    func testFailedOrderSaysWhatIsLeft() {
        func words(_ inTG: Int, _ total: Int) -> [String] {
            let counts = AlbumCounts(total: total, inTG: inTG, onPhone: 0)
            return [counts.retryTitle, counts.failedNote]
        }
        XCTAssertEqual(words(2, 13), ["Докачать 11", "Не скачалось 11 треков"])
        XCTAssertEqual(words(12, 13), ["Докачать 1", "Не скачался 1 трек"])
        XCTAssertEqual(words(0, 13), ["Добавить 13", "В прошлый раз альбом не скачался"])
        XCTAssertEqual(words(2, 0), ["Докачать", "Скачались не все треки"])
    }

    /// A late answer of query A must not be published once query Б has started.
    func testSearchAnswerOfAnOlderQueryIsDropped() {
        var gate = SearchGeneration()
        let a = gate.next()
        let b = gate.next()
        XCTAssertFalse(gate.accepts(a), "A's result, error or end of loading must be ignored under Б")
        XCTAssertTrue(gate.accepts(b))
        let c = gate.next()
        XCTAssertFalse(gate.accepts(b))
        XCTAssertTrue(gate.accepts(c))
    }

    /// First sync reports a failure (Telegram not ready) instead of letting the screen open an empty library.
    func testFirstSyncReportsFailureWhenTelegramIsNotReady() async {
        let library = Fixtures.library()
        let outcome = await library.syncAndWait()
        guard case .failure = outcome else {
            return XCTFail("expected a failure, got \(outcome)")
        }
    }

    /// A failed forum list is an error, not "no groups": it throws and picks nothing.
    func testForumListFailureThrowsAndPicksNoStorage() async {
        let empty = Fixtures.library(empty: true)
        do {
            _ = try await TGApi.loadForums()
            XCTFail("expected an error when Telegram isn't connected")
        } catch {
            // The error is kept as an error; it doesn't turn into an empty list.
        }
        await empty.pickStorageIfObvious()
        XCTAssertNil(empty.storage)
    }
}

extension StageOneTests {
    func testFailedAlbumLookupsNeverOrderASongAndAllowRetry() async {
        var sent: [String] = []
        let store = RequestStore(library: Fixtures.serverLibrary(),
                                 lookup: { _ in throw URLError(.timedOut) },
                                 resolve: { _, _ in nil },
                                 submit: { text, _, _ in sent.append(text); return 1 })
        let byID = await store.requestAlbum(itunesId: 99)
        let byName = await store.requestAlbum(foundByName: "Lost", artist: "Band")
        XCTAssertFalse(byID)
        XCTAssertFalse(byName)
        XCTAssertTrue(store.sending.isEmpty)
        XCTAssertTrue(store.requests.isEmpty)
        XCTAssertTrue(sent.isEmpty)
    }

    /// "Get Missing" was answered at once by the 👎 of the try before it.
    func testRetryIsNotAnsweredByTheOldThumbsDown() {
        let tapped = Date()
        XCTAssertTrue(RequestStore.isOldAnswer(.failed, retriedAt: tapped, now: tapped + 6))
        XCTAssertFalse(RequestStore.isOldAnswer(.failed, retriedAt: tapped, now: tapped + 61))
        XCTAssertFalse(RequestStore.isOldAnswer(.failed, retriedAt: nil))
        XCTAssertFalse(RequestStore.isOldAnswer(.working, retriedAt: tapped, now: tapped + 1))
    }

    func testRepeatedAlbumTapsDuringLookupSendAndAfterConfirmation() async {
        let album = Catalog.Album(id: 99, title: "Test", artist: "Band", artistId: 1,
                                  year: nil, count: 10, artwork: nil, link: nil)
        var lookups = 0
        var sent: [String] = []
        // Re-enter at both suspension points, without sleeps or a race between two tasks.
        weak var pending: RequestStore?
        let store = RequestStore(library: Fixtures.serverLibrary(), lookup: { id in
            lookups += 1
            if lookups == 1 { await pending?.requestAlbum(itunesId: id) }
            return album
        }, resolve: { _, _ in album }, submit: { text, chat, topic in
            sent.append(text)
            XCTAssertEqual(chat, Fixtures.chat)
            XCTAssertEqual(topic, 77)
            if sent.count == 1 { await pending?.requestAlbum(foundByName: album.title, artist: album.artist) }
            return 42
        })
        pending = store
        await store.requestAlbum(itunesId: album.id)
        XCTAssertEqual(store.requests.first?.id, 42)
        store.sendSucceeded(old: 42, new: 43)
        await store.requestAlbum(itunesId: album.id)
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.hasPrefix("#tmrequest\nalbum:") == true)
        XCTAssertEqual(store.requests.map(\.id), [43])
        XCTAssertTrue(store.sending.isEmpty)
    }
}
