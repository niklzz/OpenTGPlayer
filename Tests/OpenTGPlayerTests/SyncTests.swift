import XCTest
@testable import OpenTGPlayer

/// A forum that answers the sync's requests the way TDLib does (td/telegram/ForumTopicManager.cpp): topics by their
/// last message, newest first, 100 a page, each page with the offset of its last topic, the end is an empty page;
/// messages newest first; what is deleted comes back as null. Answers go through JSON, 64-bit ids as strings.
private final class FakeForum {
    struct Topic { var id: Int64, name: String, lastDate: Int }
    var topics: [Topic] = []
    var messages: [Int64: TDObject] = [:]
    var files: [String: String] = [:]          // remote id → path
    var requests: [TDObject] = []
    var unindexed: Set<Int64> = []             // just posted: the search doesn't find them yet
    /// Runs before each answer: to fail it, or to change the forum between two pages.
    var before: (TDObject) throws -> Void = { _ in }

    func add(_ id: Int64, topic: Int64, text: String, content: TDObject? = nil, group: Int64 = 0, replyTo: Int64 = 0) {
        var message: TDObject = ["@type": "message", "id": id, "date": Int(id), "media_album_id": String(group),
                                 "topic_id": ["@type": "messageTopicForum", "forum_topic_id": topic],
                                 "content": content ?? ["@type": "messageText", "text": ["text": text]]]
        if replyTo != 0 { message["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": Fixtures.chat, "message_id": replyTo] }
        messages[id] = message
        if let at = topics.firstIndex(where: { $0.id == topic }) { topics[at].lastDate = max(topics[at].lastDate, Int(id)) }
    }

    func addSong(_ id: Int64, topic: Int64, title: String? = nil, caption: String = "", replyTo: Int64 = 0) {
        add(id, topic: topic, text: "", content: [
            "@type": "messageAudio", "caption": ["text": caption],
            "audio": ["title": title ?? "Song \(id)", "performer": "Artist", "duration": 180, "file_name": "\(id).m4a",
                      "mime_type": "audio/mp4", "audio": ["id": id, "size": 1000, "remote": ["id": "r\(id)", "unique_id": "u\(id)"]]],
        ], replyTo: replyTo)
    }

    /// links.json, as the helper posts it anew after a change in the forum.
    func addLinks(_ id: Int64, topic: Int64, _ json: String) throws {
        let path = NSTemporaryDirectory() + "links-\(UUID().uuidString).json"
        try Data(json.utf8).write(to: URL(fileURLWithPath: path))
        files["links\(id)"] = path
        add(id, topic: topic, text: "", content: [
            "@type": "messageDocument", "caption": ["text": "#tmlinks"],
            "document": ["file_name": "links.json", "document": ["id": id, "remote": ["id": "links\(id)"]]],
        ])
    }

    func answer(_ request: TDObject) throws -> TDObject {
        try before(request)
        requests.append(request)
        let data = try JSONSerialization.data(withJSONObject: try reply(request))
        return try JSONSerialization.jsonObject(with: data) as! TDObject
    }

    private func reply(_ request: TDObject) throws -> TDObject {
        switch request.tdType {
        case "getForumTopics":
            let sorted = topics.sorted { ($0.lastDate, $0.id) > ($1.lastDate, $1.id) }
            let offset = (request.int("offset_date"), request.int64("offset_forum_topic_id"))
            let page = sorted.filter { offset.1 == 0 || ($0.lastDate, $0.id) < offset }.prefix(request.int("limit"))
            return ["@type": "forumTopics", "total_count": topics.count,
                    "topics": page.map { ["info": ["forum_topic_id": $0.id, "name": $0.name, "is_general": false]] },
                    "next_offset_date": page.last?.lastDate ?? 0, "next_offset_message_id": page.last.map { Int64($0.lastDate) } ?? 0,
                    "next_offset_forum_topic_id": page.last?.id ?? 0]
        case "searchChatMessages":
            let from = request.int64("from_message_id"), query = request.string("query")
            let type = ["searchMessagesFilterAudio": "messageAudio", "searchMessagesFilterDocument": "messageDocument"][request.object("filter")?.tdType ?? ""]
            let found = messages.keys.sorted(by: >).filter { id in
                (from == 0 || id < from) && !(type == nil && unindexed.contains(id)) && (type == nil || messages[id]!.object("content")?.tdType == type)
                    && (query.isEmpty || TGApi.caption(of: messages[id]!).contains(query))
            }
            let page = found.prefix(request.int("limit"))
            return ["@type": "foundChatMessages", "messages": page.map { messages[$0]! },
                    "next_from_message_id": found.count > page.count ? page.last! : 0]
        case "getMessages":
            return ["@type": "messages", "messages": request.int64s("message_ids").map { messages[$0] as Any? ?? NSNull() }]
        case "getRemoteFile":
            guard let path = files[request.string("remote_file_id")] else { throw TDError(code: 404, message: "no file") }
            return ["@type": "file", "id": 1, "local": ["path": path, "is_downloading_completed": true]]
        case "deleteForumTopic":
            let topic = request.int64("forum_topic_id")
            topics.removeAll { $0.id == topic }
            messages = messages.filter { $0.value.object("topic_id")?.int64("forum_topic_id") != topic }
            return ["@type": "ok"]
        default:
            throw TDError(code: 400, message: "unexpected \(request.tdType)")
        }
    }
}

/// Reading the storage forum: what comes in, and above all what is allowed to remove songs from the phone.
@MainActor
final class SyncTests: XCTestCase {
    private let forum = FakeForum()
    private var path = ""
    private var db: SQLiteDB { SQLiteDB(path: path) }

    override func setUp() async throws {
        path = Fixtures.database(empty: true)
        db.run("INSERT INTO chats(chat_id, title) VALUES(?, 'Music')", [Fixtures.chat])
        TGApi.fakeAnswer = { [forum] in try forum.answer($0) }
    }

    override func tearDown() async throws {
        TGApi.fakeAnswer = nil
        PlayerController.shared.stage([])
    }

    /// One sync of a store opened anew, as after a launch.
    private func sync() async -> LibraryStore.SyncOutcome { await LibraryStore(path: path, readAllNow: true).syncAndWait() }

    /// An ordered album comes track by track: each is in its album at once, without reading the forum. A sync after it
    /// still finds everything that was missed below it (it stops at songs it knows, and must not stop at this one).
    func testSongIsInItsAlbumOnArrivalAndHidesNothingFromTheNextSync() async throws {
        forum.topics = [.init(id: 50, name: "Artist", lastDate: 0)]
        forum.add(100, topic: 50, text: "Album · 2020\n#tmalbum #tm_abc123\ntm: v=1; type=album; it=777")
        forum.addSong(101, topic: 50, caption: "#tm_abc123", replyTo: 100)
        _ = await sync()
        let library = LibraryStore(path: path, readAllNow: true)
        for id in Int64(200)..<350 { forum.addSong(id, topic: 50, caption: "#tm_abc123", replyTo: 100) }   // missed: two pages
        forum.addSong(400, topic: 50, title: "Fresh", caption: "#tm_abc123 #tr_abcdefg", replyTo: 100)
        forum.requests = []
        library.songArrived(try XCTUnwrap(TGApi.parseAudio(forum.messages[400]!, chatId: Fixtures.chat)))
        for _ in 0..<40 where library.songs.count < 2 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(library.songs(in: .album("tm_abc123")).map(\.title), ["Song 101", "Fresh"])
        XCTAssertTrue(forum.requests.isEmpty)
        _ = await sync()
        XCTAssertEqual(rows("SELECT count(*) || '/' || sum(live) FROM songs"), ["152/0"])
    }

    /// A new album: its card and then its first song are there without a sync, and the catalog's album finds the card.
    func testNewAlbumsCardAndFirstSongAreThereOnArrival() async throws {
        forum.topics = [.init(id: 50, name: "Artist", lastDate: 0)]
        _ = await sync()
        let library = LibraryStore(path: path, readAllNow: true)
        forum.add(100, topic: 50, text: "Album · 2020\n#tmalbum #tm_abc123\ntm: v=1; type=album; it=777")
        forum.addSong(101, topic: 50, caption: "#tm_abc123", replyTo: 100)
        forum.requests = []
        library.cardArrived(forum.messages[100]!)
        library.songArrived(try XCTUnwrap(TGApi.parseAudio(forum.messages[101]!, chatId: Fixtures.chat)))
        for _ in 0..<40 where library.songs.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(library.album("tm_abc123")?.itunesId, 777)
        XCTAssertEqual(library.songs(in: .album("tm_abc123")).map(\.title), ["Song 101"])
        XCTAssertTrue(forum.requests.isEmpty)
    }

    /// 2026-12-23, "Back In Black": a sync right after the card's arrival didn't find it by the search, dropped the album,
    /// and its songs went to the card above, another album.
    func testNewCardTheSearchDoesNotShowYetStays() async throws {
        forum.topics = [.init(id: 50, name: "Artist", lastDate: 0)]
        forum.add(90, topic: 50, text: "Older · 1983\n#tmalbum #tm_old123\ntm: v=1; type=album; it=776")
        forum.addSong(91, topic: 50, caption: "#tm_old123", replyTo: 90)
        _ = await sync()
        forum.add(100, topic: 50, text: "Album · 2020\n#tmalbum #tm_abc123\ntm: v=1; type=album; it=777")
        forum.unindexed = [100]
        let library = LibraryStore(path: path, readAllNow: true)
        library.cardArrived(forum.messages[100]!)
        _ = await sync()
        XCTAssertEqual(rows("SELECT key FROM albums ORDER BY key"), ["tm_abc123", "tm_old123"], "arrived, then a sync")
        db.run("DELETE FROM albums WHERE key = 'tm_abc123'")   // the app was closed when the card came
        forum.addSong(101, topic: 50, caption: "#tm_abc123", replyTo: 100)
        _ = await sync()
        XCTAssertEqual(rows("SELECT album_key FROM songs ORDER BY message_id"), ["tm_old123", "tm_abc123"])
        forum.messages[100] = nil
        forum.messages[101] = nil
        _ = await sync()
        XCTAssertEqual(rows("SELECT key FROM albums"), ["tm_old123"], "a deleted card still goes")
    }

    private func rows(_ sql: String) -> [String] {
        var out: [String] = []
        db.query(sql) { row in out.append(row.string(0) ?? "") }
        return out
    }

    private var songCount: Int { rows("SELECT message_id FROM songs").count }

    private func addArtists(_ count: Int) {
        for n in 1...count {
            forum.topics.append(.init(id: Int64(n), name: "Artist \(n)", lastDate: n))
            forum.addSong(Int64(1_000 + n), topic: Int64(n))
        }
    }

    func testFullReadBuildsTheLibraryAndLeavesServiceTopicsOut() async throws {
        forum.topics = [.init(id: 10, name: "📥 Заказы", lastDate: 1), .init(id: 11, name: "⚙ Сервис", lastDate: 1),
                        .init(id: 12, name: "Кино", lastDate: 1), .init(id: 13, name: "Playlist · Mix", lastDate: 1)]
        forum.add(100, topic: 10, text: "#tmorders")
        forum.add(101, topic: 11, text: "#tmservice")
        forum.add(102, topic: 12, text: "Группа крови · 1988\n#tmalbum #tm_abc123\ntm: v=1; type=album; it=528")
        forum.add(103, topic: 13, text: "Mix\n#tmplaylist #pl_abc123\ntm: v=1; src=yandex; ext=1")
        forum.addSong(104, topic: 12, title: "Группа крови", caption: "#tm_abc123 #tr_aaaaaa1", replyTo: 102)
        forum.addSong(105, topic: 12, title: "Без альбома")
        forum.addSong(107, topic: 13, title: "Second", caption: "#tr_aaaaaa3")
        forum.addSong(106, topic: 13, title: "First", caption: "#tr_aaaaaa2")
        try forum.addLinks(108, topic: 11, #"{"v":1,"tracks":[{"id":"aaaaaa1","itunes":["777"],"m":[104]}]}"#)

        let outcome = await sync()
        XCTAssertEqual(outcome, .success(added: 4))
        XCTAssertEqual(rows("SELECT name FROM artists"), ["Кино"])
        XCTAssertEqual(rows("SELECT title || itunes_id FROM albums"), ["Группа крови528"])
        XCTAssertEqual(rows("SELECT title FROM songs WHERE album_key = 'tm_abc123' ORDER BY message_id"), ["Группа крови", "Без альбома"])
        XCTAssertEqual(rows("SELECT s.title FROM playlist_songs p JOIN songs s ON s.id = p.song_id ORDER BY position"), ["First", "Second"])
        XCTAssertEqual(rows("SELECT uid FROM track_links WHERE sid = '777'"), ["aaaaaa1"])
        XCTAssertEqual(rows("SELECT orders_topic || ',' || service_topic FROM chats"), ["10,11"])

        let again = await sync()
        XCTAssertEqual(again, .success(added: 0))
        XCTAssertEqual(songCount, 4)
        XCTAssertEqual(rows("SELECT name FROM playlists"), ["Mix"])
    }

    /// 2026-12-07: a sync after the first one stopped after a hundred new songs.
    func testMoreThanAHundredNewSongsAllComeIn() async {
        addArtists(2)
        _ = await sync()
        for n in 1...250 { forum.addSong(Int64(5_000 + n), topic: 1) }
        let outcome = await sync()
        XCTAssertEqual(outcome, .success(added: 250))
        XCTAssertEqual(songCount, 252)
    }

    /// The connection drops between two pages of new songs: the next sync must not take the first page for the end.
    func testInterruptedSyncIsCaughtUpByTheNextOne() async {
        addArtists(2)
        _ = await sync()
        for n in 1...250 { forum.addSong(Int64(5_000 + n), topic: 1) }
        forum.before = { request in
            if request.object("filter")?.tdType == "searchMessagesFilterAudio", request.int64("from_message_id") != 0 {
                throw TDError(code: 500, message: "connection lost")
            }
        }
        guard case .failure = await sync() else { return XCTFail("the sync must say it failed") }
        forum.before = { _ in }
        _ = await sync()
        XCTAssertEqual(songCount, 252)
    }

    /// The helper posts into a topic of the second page while the phone reads the first: the topic moves to the top
    /// and is on neither page. Its songs, their files and their places in your playlists stay.
    func testTopicMovingBetweenPagesLosesNoSongs() async throws {
        addArtists(130)
        _ = await sync()
        XCTAssertEqual(songCount, 130)
        let file = LibraryStore.musicFolder.appendingPathComponent("sync-test-\(UUID().uuidString).m4a")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let song = Fixtures.id(1_005)
        db.run("UPDATE songs SET local_file = ? WHERE id = ?", [file.lastPathComponent, song])
        db.run("INSERT INTO playlists(id, name, created_at) VALUES(1, 'Mine', 1)")
        db.run("INSERT INTO playlist_songs VALUES(1, ?, 0)", [song])

        var moved = false
        forum.before = { [forum] request in
            if request.tdType == "getForumTopics", request.int64("offset_forum_topic_id") != 0, !moved {
                moved = true
                forum.addSong(9_000, topic: 5)
            }
        }
        let outcome = await sync()
        XCTAssertTrue(moved)
        XCTAssertEqual(outcome, .success(added: 1))
        XCTAssertEqual(rows("SELECT message_id FROM songs WHERE topic_id = 5 ORDER BY message_id"), ["1005", "9000"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the downloaded file")
        XCTAssertEqual(rows("SELECT song_id FROM playlist_songs"), [song])
        XCTAssertEqual(rows("SELECT name FROM artists WHERE topic_id = 5"), ["Artist 5"])
        XCTAssertEqual(songCount, 131)
    }

    func testDeletedTopicTakesItsSongsAway() async {
        addArtists(130)
        _ = await sync()
        forum.topics.removeAll { $0.id == 5 }
        forum.messages[1_005] = nil
        _ = await sync()
        XCTAssertEqual(songCount, 129)
        XCTAssertEqual(rows("SELECT message_id FROM songs WHERE topic_id = 5"), [])
        XCTAssertEqual(rows("SELECT name FROM artists WHERE topic_id = 5"), [])
    }

    func testEmptyTopicListRemovesNothing() async {
        addArtists(3)
        _ = await sync()
        forum.topics = []
        _ = await sync()
        XCTAssertEqual(songCount, 3)
    }

    /// A song deleted in Telegram goes when the helper posts a new links.json, and only then is everything reread.
    func testDeletedSongGoesWithTheNextLinksFile() async throws {
        addArtists(3)
        forum.topics.append(.init(id: 11, name: "⚙ Сервис", lastDate: 1))
        forum.add(101, topic: 11, text: "#tmservice")
        try forum.addLinks(2_000, topic: 11, #"{"v":1,"tracks":[]}"#)
        _ = await sync()
        forum.messages[1_002] = nil
        _ = await sync()
        XCTAssertEqual(songCount, 3)
        try forum.addLinks(2_001, topic: 11, #"{"v":1,"tracks":[]}"#)
        forum.before = { if $0.tdType == "getMessages" { throw TDError(code: 500, message: "connection lost") } }
        _ = await sync()
        XCTAssertEqual(songCount, 3, "couldn't check: nothing removed")
        forum.before = { _ in }
        _ = await sync()
        XCTAssertEqual(rows("SELECT message_id FROM songs ORDER BY message_id"), ["1001", "1003"])
    }

    // MARK: The player during a sync

    /// 2026-12-08: a sync that brought new songs put other songs into the queue: the title in the player changed by
    /// itself. The player takes fresh data inside the willSet of `songs`, when the library still has the old ones.
    func testSyncWithNewSongsKeepsTheQueue() async {
        let library = await storeWithQueue()
        let player = PlayerController.shared
        let queue = player.queue.map { [$0.id, $0.title] }, entries = player.entries.map(\.id)
        var mixedUp: [String] = [], updates = 0
        let watching = library.$songs.dropFirst().sink { songs in   // as RootView does
            updates += 1
            for (id, title) in queue.map({ ($0[0], $0[1]) }) where library.song(id)?.title != title { mixedUp.append(title) }
            player.refresh(from: songs)
        }
        defer { watching.cancel() }
        for n in 1...5 { forum.addSong(Int64(4_000 + n), topic: 2) }   // newest first: every position shifts by five
        _ = await library.syncAndWait()
        for _ in 0..<200 where library.songs.count < 8 { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(library.songs.count, 8)
        XCTAssertGreaterThan(updates, 0)
        XCTAssertEqual(mixedUp, [], "a song looked up by its id is that song at every moment")
        XCTAssertEqual(player.queue.map { [$0.id, $0.title] }, queue)
        XCTAssertEqual(player.entries.map(\.id), entries)
        XCTAssertEqual(player.current?.id, Fixtures.id(1_001))
    }

    /// … and what did change in the storage reaches the player.
    func testRenamedSongIsRenamedInTheQueue() async {
        let library = await storeWithQueue()
        let player = PlayerController.shared
        let watching = library.$songs.dropFirst().sink { player.refresh(from: $0) }
        defer { watching.cancel() }
        db.run("UPDATE songs SET title = 'Renamed' WHERE id = ?", [Fixtures.id(1_002)])
        forum.addSong(4_001, topic: 2)
        _ = await library.syncAndWait()
        for _ in 0..<200 where library.songs.count < 4 { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(player.queue.map(\.title), ["Song 1001", "Renamed", "Song 3000"])
    }

    // MARK: Deleting an artist

    private var deletions: Int { forum.requests.filter { $0.tdType == "deleteForumTopic" }.count }
    private let idle = RequestStore(library: Fixtures.serverLibrary(), lookup: { _ in throw TDError(code: 404, message: "") },
                                    resolve: { _, _ in nil }, submit: { _, _, _ in 0 })

    /// Artist 1 has two songs, a third one of theirs lies in artist 2's topic; the player plays the first of the three.
    private func storeWithQueue() async -> LibraryStore {
        PlayerController.loadsMedia = false
        addArtists(2)
        forum.addSong(3_000, topic: 1)
        let library = LibraryStore(path: path, readAllNow: true)
        _ = await library.syncAndWait()
        for _ in 0..<200 where library.songs.count < 3 { try? await Task.sleep(nanoseconds: 20_000_000) }
        PlayerController.shared.stage([1_001, 1_002, 3_000].compactMap { library.song(Fixtures.id($0)) }, at: 0)
        XCTAssertEqual(PlayerController.shared.queue.count, 3)
        return library
    }

    func testDeletedArtistLeavesTheLibraryAndTheQueue() async throws {
        let library = await storeWithQueue()
        let deleted = await library.deleteFromTelegram(try XCTUnwrap(library.artist(1)), requests: idle)
        XCTAssertTrue(deleted)
        XCTAssertEqual(PlayerController.shared.queue.map(\.id), [Fixtures.id(1_002)])
        XCTAssertEqual(rows("SELECT message_id FROM songs"), ["1002"])
        XCTAssertEqual(rows("SELECT name FROM artists"), ["Artist 2"])
        _ = await sync()
        XCTAssertEqual(rows("SELECT message_id FROM songs"), ["1002"], "nothing comes back")
    }

    func testRefusedArtistDeletionChangesNothingAndCanBeTriedAgain() async throws {
        let library = await storeWithQueue(), artist = try XCTUnwrap(library.artist(1))
        forum.before = { if $0.tdType == "deleteForumTopic" { throw TDError(code: 400, message: "CHAT_ADMIN_REQUIRED") } }
        let refused = await library.deleteFromTelegram(artist, requests: idle)
        XCTAssertFalse(refused)
        XCTAssertEqual(songCount, 3)
        XCTAssertEqual(PlayerController.shared.queue.count, 3)
        forum.before = { _ in }
        let deleted = await library.deleteFromTelegram(artist, requests: idle)
        XCTAssertTrue(deleted)
    }

    func testSecondTapWhileTheArtistIsBeingDeletedIsIgnored() async throws {
        let library = await storeWithQueue(), artist = try XCTUnwrap(library.artist(1)), idle = idle
        let answered = DispatchSemaphore(value: 0)
        var asked = 0, second: Bool?
        forum.before = { request in   // off the main thread, so the second tap runs while Telegram thinks
            guard request.tdType == "deleteForumTopic" else { return }
            asked += 1
            guard asked == 1 else { return }
            Task { @MainActor in
                second = await library.deleteFromTelegram(artist, requests: idle)
                answered.signal()
            }
            XCTAssertEqual(answered.wait(timeout: .now() + 5), .success)
        }
        let first = await library.deleteFromTelegram(artist, requests: idle)
        XCTAssertTrue(first)
        XCTAssertEqual(second, false)
        XCTAssertEqual(asked, 1)
    }

    /// The server is still writing into the topic: deleted now, the artist would come back with half an album.
    func testArtistWithAnOpenRequestIsNotDeleted() async throws {
        let library = await storeWithQueue()
        let ordered = Catalog.Album(id: 77, title: "New", artist: "artist 1", artistId: 1, year: 2020, count: 9, artwork: nil, link: nil)
        let busy = RequestStore(library: Fixtures.serverLibrary(), lookup: { _ in ordered }, resolve: { _, _ in nil },
                                submit: { _, _, _ in 500 })
        _ = await busy.requestAlbum(itunesId: 77)
        XCTAssertTrue(busy.isActive(album: 77))
        let deleted = await library.deleteFromTelegram(try XCTUnwrap(library.artist(1)), requests: busy)
        XCTAssertFalse(deleted)
        XCTAssertEqual(deletions, 0)
        XCTAssertEqual(songCount, 3)
        let other = await library.deleteFromTelegram(try XCTUnwrap(library.artist(2)), requests: busy)
        XCTAssertTrue(other, "someone else's request doesn't matter")
    }

    /// Hidden on this iPhone: nothing of theirs plays on, nothing is asked of Telegram, and Show brings them back.
    func testHiddenArtistLeavesTheQueueAndComesBack() async throws {
        let library = await storeWithQueue()
        library.hide(try XCTUnwrap(library.artist(1)))
        XCTAssertEqual(PlayerController.shared.queue.map(\.id), [Fixtures.id(1_002)])
        XCTAssertFalse(PlayerController.shared.isPlaying)
        for _ in 0..<200 where library.artist(1) != nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(library.artist(1))
        XCTAssertEqual(deletions, 0)
        XCTAssertEqual(songCount, 3)
        library.unhide(LibraryStore.HiddenItem(kind: "artist", key: "1", title: "Artist 1"))
        for _ in 0..<200 where library.artist(1) == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(library.songs(in: .artist(1)).count, 2)
    }

    /// The page stayed open while the storage changed: the same topic number there is somebody else.
    func testArtistOfAnotherStorageIsNotDeleted() async {
        let library = await storeWithQueue()
        let deleted = await library.deleteFromTelegram(Artist(id: 1, name: "Somebody Else"), requests: idle)
        XCTAssertFalse(deleted)
        XCTAssertEqual(deletions, 0)
        XCTAssertEqual(songCount, 3)
    }
}
