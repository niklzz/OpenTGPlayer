import Foundation
import UIKit

/// The songs, playlists and synced chats, kept in SQLite and mirrored here for the UI.
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var songs: [Song] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var storage: SyncedChat?   // the one storage forum
    @Published private(set) var artists: [Artist] = []
    @Published private(set) var albums: [Album] = []
    @Published private(set) var syncStatus = ""
    @Published private(set) var isSyncing = false
    @Published private(set) var downloading: Set<String> = []
    @Published var downloadError: String?
    /// Albums liked from the catalog that aren't in the storage: they're in the library without a badge.
    @Published private(set) var likedCatalog: [Catalog.Album] = []
    @Published private(set) var likedCatalogTracks: Set<Int64> = []   // ♥ on samples: songs not in the storage yet
    /// Listening history for Home: read off the main thread, for the storage in use.
    @Published private(set) var listening = ListeningSummary()
    /// Albums and artists hidden on this phone (they stay in Telegram); Account lists them to bring back.
    @Published private(set) var hiddenItems: [HiddenItem] = []
    /// Album cards with a delete from Telegram running right now (a second tap must not send it again).
    @Published private(set) var deletingAlbums: Set<String> = []
    private var deletingArtists: Set<Int64> = []

    struct HiddenItem: Identifiable, Hashable {
        let kind: String   // "album" (its key) | "artist" (its topic id)
        let key: String
        let title: String
        var id: String { kind + ":" + key }
    }

    /// Writes (and the small reads next to them), from the main thread and from a sync.
    private let db: SQLiteDB
    /// A second connection for the loader: with WAL it reads while a sync writes through `db`.
    private let reader: SQLiteDB
    /// What the pages look things up by, built with `songs` off the main thread.
    private var index = LibraryIndex()

    /// Album covers taken from the cards, kept apart from TDLib's cache so they survive its trimming.
    static let coversFolder: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    static let musicFolder: URL = {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Music", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private convenience init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        self.init(path: support.appendingPathComponent("library.sqlite").path)
    }

    /// `readAllNow`: read everything, search lookups included, before returning (previews and tests: no async reload).
    init(path: String, readAllNow: Bool = false) {
        db = SQLiteDB(path: path)
        reader = SQLiteDB(path: path)
        createSchema()
        reloadChats()   // first: artists and albums are read for the storage chat
        reloadHidden()
        reloadLikedCatalog()
        // The first frame draws the library as it is: read here once, without the search lookups,
        // which the reload right after builds off the main thread.
        apply(LibraryIndex.read(db, chat: syncedChatId, search: readAllNow))
        playlists = Self.readPlaylists(db)
        if readAllNow { listening = Self.readListening(db, chat: syncedChatId) } else { reloadLibrary(); reloadListening() }
        reloadLinks()
    }

    private func createSchema() {
        db.exec("""
        CREATE TABLE IF NOT EXISTS songs(
            id TEXT PRIMARY KEY, chat_id INTEGER, message_id INTEGER, title TEXT, artist TEXT, album TEXT,
            duration INTEGER, file_name TEXT, mime TEXT, size INTEGER, date INTEGER, added_at REAL,
            artwork_url TEXT, artwork_checked INTEGER DEFAULT 0, liked INTEGER DEFAULT 0, liked_at REAL DEFAULT 0,
            local_file TEXT);
        CREATE INDEX IF NOT EXISTS songs_chat ON songs(chat_id);
        CREATE TABLE IF NOT EXISTS lyrics(song_id TEXT PRIMARY KEY, synced TEXT, plain TEXT, fetched_at REAL);
        CREATE TABLE IF NOT EXISTS playlists(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, created_at REAL);
        CREATE TABLE IF NOT EXISTS playlist_songs(playlist_id INTEGER, song_id TEXT, position INTEGER,
            PRIMARY KEY(playlist_id, song_id));
        CREATE TABLE IF NOT EXISTS chats(chat_id INTEGER PRIMARY KEY, title TEXT, last_sync REAL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS artists(chat_id INTEGER, topic_id INTEGER, name TEXT, PRIMARY KEY(chat_id, topic_id));
        CREATE TABLE IF NOT EXISTS albums(chat_id INTEGER, key TEXT, title TEXT, year INTEGER, kind TEXT, topic_id INTEGER,
            card_message_id INTEGER, cover_remote TEXT, cover_file TEXT, PRIMARY KEY(chat_id, key));
        """)
        // Libraries from before the storage forum: the columns are added once, the error after that is expected.
        for column in ["topic_id INTEGER DEFAULT 0", "reply_to INTEGER DEFAULT 0", "media_album_id INTEGER DEFAULT 0",
                       "tm_id TEXT", "file_unique_id TEXT", "track_no INTEGER DEFAULT 0", "album_key TEXT", "track_uid TEXT", "thumb_remote TEXT",
                       "live INTEGER DEFAULT 0",   // added by songArrived, no sync has been past it yet
                       "auto_saved INTEGER DEFAULT 0", "last_heard REAL DEFAULT 0"] {   // see "Saved by themselves"
            db.exec("ALTER TABLE songs ADD COLUMN \(column)")
        }
        db.exec("ALTER TABLE albums ADD COLUMN itunes_id INTEGER")
        db.exec("ALTER TABLE playlists ADD COLUMN ext_key TEXT")   // "pl_xxxxxx": mirrored from a playlist topic of the forum
        db.exec("ALTER TABLE chats ADD COLUMN orders_topic INTEGER DEFAULT 0")
        db.exec("ALTER TABLE chats ADD COLUMN service_topic INTEGER DEFAULT 0")
        db.exec("CREATE INDEX IF NOT EXISTS songs_album ON songs(album_key)")
        db.exec("ALTER TABLE albums ADD COLUMN liked INTEGER DEFAULT 0")
        db.exec("""
        CREATE TABLE IF NOT EXISTS liked_albums(itunes_id INTEGER PRIMARY KEY, title TEXT, artist TEXT, artwork TEXT,
            year INTEGER, count INTEGER, liked_at REAL);
        CREATE TABLE IF NOT EXISTS hidden(kind TEXT, key TEXT, title TEXT, PRIMARY KEY(kind, key));
        """)
        // Our tracks' ids on the services, from the helper's links.json: ("itunes", "528437514") -> "k3f9x2a".
        db.exec("CREATE TABLE IF NOT EXISTS track_links(service TEXT, sid TEXT, uid TEXT, PRIMARY KEY(service, sid))")
        db.exec("CREATE TABLE IF NOT EXISTS track_covers(uid TEXT PRIMARY KEY, url TEXT)")   // links.json "c"
        db.exec("CREATE TABLE IF NOT EXISTS track_albums(uid TEXT PRIMARY KEY, album TEXT)")   // links.json "a"
        // Full listens on this device (no samples, no quick skips): ids and times only, apart for each storage.
        db.exec("""
        CREATE TABLE IF NOT EXISTS listens(chat_id INTEGER, song_id TEXT, collection TEXT, at REAL);
        CREATE INDEX IF NOT EXISTS listens_chat ON listens(chat_id, collection);
        """)
        db.exec("ALTER TABLE chats ADD COLUMN links_remote TEXT")
        db.exec("ALTER TABLE chats ADD COLUMN liked_remote TEXT")
        // ♥ tapped here that the helper's liked.json may not have seen yet: they win over an older liked.json.
        // sent: when the #tmtracklike went out, 0 = not yet (sent again at the next sync, and stands till then).
        db.exec("CREATE TABLE IF NOT EXISTS like_pending(uid TEXT PRIMARY KEY, liked INTEGER, at REAL)")
        db.exec("ALTER TABLE like_pending ADD COLUMN sent REAL DEFAULT 1")
        // ♥ on a catalog song not in the storage (a sample): kept here, the helper keeps it too (#tmtracklike catalog:).
        db.exec("CREATE TABLE IF NOT EXISTS catalog_likes(track INTEGER PRIMARY KEY, liked INTEGER, at REAL, sent REAL DEFAULT 0, command TEXT)")
        // Other commands for the helper (an album's like) until Telegram took them: key = what a newer one replaces.
        db.exec("CREATE TABLE IF NOT EXISTS outbox(key TEXT PRIMARY KEY, at REAL, command TEXT)")
        db.exec("ALTER TABLE albums ADD COLUMN cover_uid TEXT")
        db.exec("ALTER TABLE albums ADD COLUMN hot TEXT")         // "3,7,13": the card's popular tracks   // the card photo's unique_id: stable, unlike cover_remote
        var version = 0
        db.query("PRAGMA user_version") { row in version = row.int(0) }
        if version < 2 {  // 1: syncs before stopped after 100 new songs; 2: songs get their thumbnail. Read all once.
            db.exec("UPDATE chats SET last_sync = 0, links_remote = NULL")
            db.exec("PRAGMA user_version = 2")
        }
    }

    // MARK: Reading

    /// Reads run on this queue, one at a time, never on the main thread.
    private static let loader = DispatchQueue(label: "library.loader", qos: .userInitiated)
    /// The newest read asked for, by kind: an older one that finishes later is dropped.
    private var tickets: [String: Int] = [:]
    /// The newest read already applied, by kind; behind `tickets` while one is on its way.
    private var applied: [String: Int] = [:]

    /// Reads off the main thread, then hands the result to `apply` on it, unless a newer read of the kind was asked for.
    private func load<T>(_ kind: String, _ read: @escaping (SQLiteDB) -> T, apply: @escaping @MainActor (T) -> Void) {
        let ticket = (tickets[kind] ?? 0) + 1
        tickets[kind] = ticket
        let reader = reader
        Self.loader.async {
            let value = read(reader)
            Task { @MainActor [weak self] in
                guard let self, self.tickets[kind] == ticket else { return }
                self.applied[kind] = ticket
                apply(value)
            }
        }
    }

    /// Artists, albums and songs, with their lookups, read again from the database.
    private func reloadLibrary() {
        let chat = syncedChatId
        load("library", { db in
            let started = Date()
            let loaded = LibraryIndex.read(db, chat: chat, search: true)
            Log.info("library", "read \(loaded.songs.count) songs, \(loaded.albums.count) albums in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            return loaded
        }) { [weak self] in self?.apply($0) }
    }

    /// `songs` before `index`: a subscriber of $songs runs in its willSet, and must find the old songs with the old
    /// positions, not new positions into old songs (which put other songs into the player's queue on every sync).
    private func apply(_ loaded: (artists: [Artist], albums: [Album], songs: [Song], index: LibraryIndex)) {
        artists = loaded.artists
        albums = loaded.albums
        songs = loaded.songs
        index = loaded.index
    }

    private var syncedChatId: Int64 { storage?.id ?? 0 }

    func album(_ key: String) -> Album? { albums.first { $0.id == key } }

    /// The storage's service topics, where the app sends requests and reads the server's heartbeat.
    var serverTopics: (chat: Int64, orders: Int64, service: Int64) {
        var topics: (Int64, Int64, Int64) = (0, 0, 0)
        db.query("SELECT chat_id, orders_topic, service_topic FROM chats LIMIT 1") { row in
            topics = (row.int64(0), row.int64(1), row.int64(2))
        }
        return topics
    }
    func artist(_ topicId: Int64) -> Artist? { artists.first { $0.id == topicId } }
    func albums(of topicId: Int64) -> [Album] { albums.filter { $0.topicId == topicId } }

    /// When the artist's last song was added; 0 without songs.
    func lastAdded(artist topicId: Int64) -> Double { index.newest[topicId] ?? 0 }

    private func reloadPlaylists() {
        load("playlists", Self.readPlaylists) { [weak self] in self?.playlists = $0 }
    }

    private nonisolated static func readPlaylists(_ db: SQLiteDB) -> [Playlist] {
        var lists: [Playlist] = []
        db.query("SELECT id, name, created_at FROM playlists ORDER BY created_at DESC") { row in
            lists.append(Playlist(id: row.int64(0), name: row.string(1) ?? "", songIds: [], createdAt: row.double(2)))
        }
        var songIds: [Int64: [String]] = [:]
        db.query("SELECT playlist_id, song_id FROM playlist_songs ORDER BY playlist_id, position") { row in
            if let id = row.string(1) { songIds[row.int64(0), default: []].append(id) }
        }
        for index in lists.indices { lists[index].songIds = songIds[lists[index].id] ?? [] }
        return lists
    }

    private func reloadChats() {
        var chat: SyncedChat?
        db.query("SELECT chat_id, title, last_sync FROM chats LIMIT 1") { row in
            chat = SyncedChat(id: row.int64(0), title: row.string(1) ?? "", lastSync: row.double(2))
        }
        storage = chat
        reloadListening()
    }

    // MARK: Listening history

    /// A song heard through (see ListenCounter), counted for the collection it played from.
    func recordListen(songId: String, collection: SongCollection?) {
        guard syncedChatId != 0 else { return }
        db.run("INSERT INTO listens(chat_id, song_id, collection, at) VALUES(?, ?, ?, ?)",
               [syncedChatId, songId, collection?.historyKey, Date().timeIntervalSince1970])
        reloadListening()
    }

    /// Forgets what this storage's listening history holds (the searches are the caller's).
    func clearListeningHistory() {
        db.run("DELETE FROM listens WHERE chat_id = ?", [syncedChatId])
        reloadListening()
    }

    private func reloadListening() {
        let chat = syncedChatId
        load("listening", { Self.readListening($0, chat: chat) }) { [weak self] in self?.listening = $0 }
    }

    nonisolated static func readListening(_ db: SQLiteDB, chat: Int64) -> ListeningSummary {
        var summary = ListeningSummary()
        db.query("""
        SELECT collection FROM listens WHERE chat_id = ? AND collection IS NOT NULL
        GROUP BY collection ORDER BY MAX(at) DESC LIMIT 50
        """, [chat]) { row in
            if let collection = row.string(0).flatMap(SongCollection.init(historyKey:)) { summary.recent.append(collection) }
        }
        db.query("""
        SELECT collection FROM listens WHERE chat_id = ? AND collection IS NOT NULL
        GROUP BY collection ORDER BY COUNT(*) DESC, MAX(at) DESC LIMIT 50
        """, [chat]) { row in
            if let collection = row.string(0).flatMap(SongCollection.init(historyKey:)) { summary.frequent.append(collection) }
        }
        return summary
    }

    func song(_ id: String) -> Song? {
        guard let index = index.positions[id], songs.indices.contains(index) else { return nil }
        return songs[index]
    }

    func song(trackUid uid: String) -> Song? {
        index.byTrackUid[uid].flatMap { songs.indices.contains($0) ? songs[$0] : nil }
    }

    func songs(in collection: SongCollection) -> [Song] {
        switch collection {
        case .all, .telegram:
            return songs
        case .liked:
            // A recording lies in its album and in playlist topics: it's listed once, the downloaded copy if any.
            var seen = Set<String>()
            return songs.filter { $0.liked }
                .sorted { ($0.likedAt, $0.isDownloaded ? 1 : 0, -$0.messageId) > ($1.likedAt, $1.isDownloaded ? 1 : 0, -$1.messageId) }
                .filter { song in song.trackUid.map { seen.insert($0).inserted } ?? true }
        case .downloaded:
            return songs.filter { $0.isDownloaded }
        case .playlist(let id):
            guard let playlist = playlists.first(where: { $0.id == id }) else { return [] }
            return playlist.songIds.compactMap { song($0) }
        case .album(let key):
            return pick(index.byAlbum[key])
        case .artist(let topicId):
            return pick(index.byArtist[topicId])
        }
    }

    private func pick(_ positions: [Int]?) -> [Song] {
        (positions ?? []).compactMap { songs.indices.contains($0) ? songs[$0] : nil }
    }

    /// The collection narrowed by the playlist page's filters: the one list its rows, Play and Shuffle use.
    /// `offline` keeps only downloads; `query` searches titles, artists and albums with every word.
    func songs(in collection: SongCollection, offline: Bool, query: String) -> [Song] {
        let all = songs(in: collection)
        let kept = offline ? all.filter(\.isDownloaded) : all
        return Self.filter(kept, query: query.trimmingCharacters(in: .whitespaces))
    }

    // MARK: Album counts

    /// A release's size and how many of its tracks are in Telegram and downloaded on this iPhone.
    /// With the catalog tracklist, tracks are counted by catalog ids (links table, then the card's numbering):
    /// a recording posted twice counts once. Without it, the card's songs are counted by #tr_ (else number/message).
    func albumCounts(tracks: [Catalog.Track], total: Int? = nil) -> AlbumCounts {
        let card = albums.first { $0.itunesId == tracks.first?.albumId }
        let cardSongs = card.map { songs(in: .album($0.id)) } ?? []
        var inTG = 0, onPhone = 0
        for track in tracks {
            guard let song = ownedSong(track) else { continue }
            inTG += 1
            // A duplicate message of the same recording may be the downloaded copy.
            if song.isKept || cardSongs.contains(where: { Self.sameRecording($0, song) && $0.isKept }) {
                onPhone += 1
            }
        }
        return AlbumCounts(total: max(total ?? tracks.count, inTG), inTG: inTG, onPhone: onPhone)
    }

    func albumCounts(album: Album, total: Int? = nil) -> AlbumCounts {
        var recordings: [String: Bool] = [:]   // recording key → downloaded
        for song in songs(in: .album(album.id)) {
            let key = song.trackUid.map { "u:\($0)" }
                ?? (song.trackNo > 0 ? "n:\(song.trackNo)" : "m:\(song.messageId)")
            recordings[key] = recordings[key, default: false] || song.isKept
        }
        let onPhone = recordings.values.filter { $0 }.count
        return AlbumCounts(total: max(total ?? 0, 0), inTG: recordings.count, onPhone: onPhone)
    }

    private static func sameRecording(_ a: Song, _ b: Song) -> Bool {
        if a.id == b.id { return true }
        if let ua = a.trackUid, let ub = b.trackUid { return ua == ub }
        return a.trackNo > 0 && a.trackNo == b.trackNo && a.albumKey != nil && a.albumKey == b.albumKey
    }

    /// The release size the app knows without the catalog tracklist at hand (Catalog.size).
    func knownAlbumTotal(catalogId: Int64?) -> Int {
        guard let catalogId else { return 0 }
        return Catalog.size(id: catalogId, stated: RequestStore.shared.latest(album: catalogId)?.total)
    }

    /// Whether this card is still the same album in the current storage (confirmed actions bind to it).
    func albumStillInStorage(_ album: Album) -> Bool {
        guard album.chatId != 0, album.chatId == syncedChatId else { return false }
        var found = false
        db.query("SELECT 1 FROM albums WHERE chat_id = ? AND key = ?", [syncedChatId, album.id]) { _ in found = true }
        return found
    }

    func isDeleting(_ album: Album) -> Bool { deletingAlbums.contains("\(album.chatId):\(album.id)") }

    /// Every song in this order, narrowed to the query, from the lookups built off the main thread.
    func songs(sortedBy sort: SongSort, matching query: String = "") -> [Song] {
        // A moment at launch before the lookups are built: newest first, unsorted.
        guard let search = index.search, search.text.count == songs.count else { return Self.filter(songs, query: query) }
        let order = sort == .title ? search.byTitle : sort == .artist ? search.byArtist : Array(songs.indices)
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return pick(order) }
        return pick(order.filter { position in words.allSatisfy { search.text[position].contains($0) } })
    }

    /// Library songs whose title has this CatalogMatch key, newest first.
    func songs(titleKey key: String) -> [Song] { pick(index.search?.titleKeys[key]) }

    /// The library song a catalog track is by name, artist and length (CatalogMatch.same): the one from the same album,
    /// else from any other (a collection), but never a concert in place of the studio song.
    func librarySong(title: String, artist: String, album: String, duration: Int) -> Song? {
        let found = songs(titleKey: CatalogMatch.key(title))
            .filter { CatalogMatch.same($0, title: title, artist: artist, duration: duration) }
        func source(_ song: Song) -> String { song.album.isEmpty ? song.recordedOn ?? "" : song.album }
        let key = CatalogMatch.key(album)
        if !key.isEmpty, let same = found.first(where: { CatalogMatch.key(source($0)) == key }) { return same }
        let concert = CatalogMatch.isConcert(title) || CatalogMatch.isConcert(album)
        return found.first { concert || !CatalogMatch.isConcert(source($0)) }
    }

    /// Track number first, then the order they were posted in.
    nonisolated static func trackOrder(_ a: Song, _ b: Song) -> Bool {
        let na = a.trackNo == 0 ? Int.max : a.trackNo, nb = b.trackNo == 0 ? Int.max : b.trackNo
        return na == nb ? a.messageId < b.messageId : na < nb
    }

    func playlist(_ id: Int64) -> Playlist? { playlists.first { $0.id == id } }

    nonisolated static func titleOrder(_ a: Song, _ b: Song) -> Bool {
        a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
    }

    nonisolated static func artistOrder(_ a: Song, _ b: Song) -> Bool {
        let order = a.displayArtist.localizedCaseInsensitiveCompare(b.displayArtist)
        return order == .orderedSame ? titleOrder(a, b) : order == .orderedAscending
    }

    nonisolated static func filter(_ songs: [Song], query: String) -> [Song] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return songs }
        return songs.filter { song in
            let haystack = "\(song.title) \(song.artist) \(song.album)".lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    /// Changes songs in memory as the database already has them, in one go: each change of `songs` redraws every tab.
    private func mutate(_ ids: [String], _ change: (inout Song) -> Void) {
        let positions = ids.compactMap { index.positions[$0] }.filter(songs.indices.contains)
        if !positions.isEmpty {
            var updated = songs
            for position in positions { change(&updated[position]) }
            songs = updated
        }
        // A read of the library on its way may have missed what was just written, and would put the old state back.
        if tickets["library"] != applied["library"] { reloadLibrary() }
    }
    private func mutate(_ id: String, _ change: (inout Song) -> Void) { mutate([id], change) }

    // MARK: Likes

    /// Sends a text into 📥 Заказы: how a ♥ reaches the helper and from there every connected service
    /// (docs/likes-playlists.md). Tests swap it to see what would be sent.
    var sendCommand: (_ chatId: Int64, _ topicId: Int64, _ text: String) async throws -> Void = { chat, topic, text in
        _ = try await TGApi.sendText(text, chatId: chat, topicId: topic)
    }

    /// ♥ on a song: every copy of the recording flips at once. A song of the storage (#tr_) sends #tmtracklike to the
    /// helper, which confirms it in liked.json. Not a ❤️ reaction: an album's tracks share one (decisions/034).
    func toggleLike(_ id: String) {
        guard let current = song(id) else { return }
        let liked = !current.liked
        let now = Date().timeIntervalSince1970
        var ids = [id]
        if let uid = current.trackUid {
            ids = []
            db.query("SELECT id FROM songs WHERE chat_id = ? AND track_uid = ?", [current.chatId, uid]) { row in
                if let songId = row.string(0) { ids.append(songId) }
            }
            db.run("INSERT OR REPLACE INTO like_pending(uid, liked, at, sent) VALUES(?, ?, ?, 0)", [uid, liked, now])
            Task { await sendTaps(olderThan: now + 1) }
        }
        db.transaction {
            for songId in ids { db.run("UPDATE songs SET liked = ?, liked_at = ? WHERE id = ?", [liked, now, songId]) }
        }
        for songId in ids {
            mutate(songId) {
                $0.liked = liked
                $0.likedAt = now
            }
        }
        ToastCenter.shared.show(.like, liked ? String(localized: "Added to Liked Songs") : String(localized: "Removed from Liked Songs"),
                                "\(current.title) · \(current.displayArtist)")
    }

    func isLiked(_ id: String) -> Bool { song(id)?.liked ?? false }

    /// ♥ taps not sent yet, as #tmtracklike, oldest first; each marked sent once Telegram took it. No server yet
    /// (no 📥 Заказы) or no network: they wait for the next call. The sync calls it for taps that failed earlier.
    func sendTaps(olderThan limit: Double) async {
        let topics = serverTopics
        guard topics.orders != 0 else { return }
        var taps: [(at: Double, text: String, sent: String, key: String)] = []
        db.query("SELECT uid, liked, at FROM like_pending WHERE sent = 0 AND at < ?", [limit]) { row in
            if let uid = row.string(0) {
                taps.append((row.double(2), ForumFormat.trackLike(uid: uid, like: row.bool(1), at: row.double(2)),
                             "UPDATE like_pending SET sent = ?1 WHERE uid = ?2 AND at = ?3", uid))
            }
        }
        db.query("SELECT track, at, command FROM catalog_likes WHERE sent = 0 AND at < ?", [limit]) { row in
            if let text = row.string(2) {
                taps.append((row.double(1), text, "UPDATE catalog_likes SET sent = ?1 WHERE track = ?2 AND at = ?3", String(row.int64(0))))
            }
        }
        db.query("SELECT key, at, command FROM outbox WHERE at < ?", [limit]) { row in
            if let key = row.string(0), let text = row.string(2) {
                taps.append((row.double(1), text, "DELETE FROM outbox WHERE ?1 > 0 AND key = ?2 AND at = ?3", key))
            }
        }
        for tap in taps.sorted(by: { $0.at < $1.at }) {
            do {
                try await sendCommand(topics.chat, topics.orders, tap.text)
                db.run(tap.sent, [Date().timeIntervalSince1970, tap.key, tap.at])
            } catch {
                Log.error("like", "♥ \(tap.key) not sent: \(error)")
                return
            }
        }
    }

    /// A command for the helper that must not be lost (an album's like): kept until Telegram takes it, sent now and
    /// again at each sync. A newer one with the same key replaces an unsent older one.
    func queueCommand(key: String, _ text: String) {
        let now = Date().timeIntervalSince1970
        db.run("INSERT OR REPLACE INTO outbox(key, at, command) VALUES(?, ?, ?)", [key, now, text])
        Task { await sendTaps(olderThan: now + 1) }
    }

    /// The library song a catalog song is (ownedSong); a Deezer one, with no iTunes ids, by its names.
    func song(of track: Catalog.Track) -> Song? {
        track.id < 0 ? librarySong(title: track.title, artist: track.artist, album: track.album, duration: track.duration) : ownedSong(track)
    }

    func isLiked(_ track: Catalog.Track) -> Bool { song(of: track)?.liked ?? likedCatalogTracks.contains(track.id) }

    /// ♥ on a catalog song: yours → as any song of the library. Not in the storage yet (a sample): kept here and by
    /// the helper, which likes it in your services and, once it can, brings the song into the storage already liked.
    /// ponytail: such a song isn't in Liked Songs until it arrives; list catalog_likes there if that's missed.
    func toggleLike(_ track: Catalog.Track) {
        if let mine = song(of: track) { return toggleLike(mine.id) }
        let liked = !likedCatalogTracks.contains(track.id), now = Date().timeIntervalSince1970
        db.run("INSERT OR REPLACE INTO catalog_likes(track, liked, at, sent, command) VALUES(?, ?, ?, 0, ?)",
               [track.id, liked, now, ForumFormat.catalogLike(id: track.id, artist: track.artist, title: track.title,
                                                             album: track.album, duration: track.duration, like: liked, at: now)])
        if liked { likedCatalogTracks.insert(track.id) } else { likedCatalogTracks.remove(track.id) }
        ToastCenter.shared.show(.like, liked ? String(localized: "Added to Liked Songs") : String(localized: "Removed from Liked Songs"),
                                "\(track.title) · \(track.artist)")
        Task { await sendTaps(olderThan: now + 1) }
    }

    // MARK: Playlists

    /// A new empty playlist; its id only once the row is really in SQLite (nil when the write failed), so a
    /// caller never opens a page for a playlist that isn't there. `playlists` catches up a moment later.
    @discardableResult
    func createPlaylist(_ name: String) -> Int64? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = db.locked { () -> Int64? in
            guard db.run("INSERT INTO playlists(name, created_at) VALUES(?, ?)",
                         [trimmed.isEmpty ? String(localized: "New Playlist") : trimmed, Date().timeIntervalSince1970]) else { return nil }
            let id = db.lastInsertId
            var found = false
            db.query("SELECT 1 FROM playlists WHERE id = ?", [id]) { _ in found = true }
            return found ? id : nil
        }
        if id == nil { Log.error("library", "couldn't create a playlist") }
        reloadPlaylists()
        return id
    }

    func importPlaylist(_ name: String, songIds: [String]) -> Bool {
        if playlists.contains(where: { $0.name == name && $0.songIds == songIds }) { return true }
        // Locked: a sync's writes on the same connection must not land inside this transaction.
        let saved = db.locked { () -> Bool in
            guard db.exec("BEGIN") else { return false }
            var saved = false
            defer { if !saved { db.exec("ROLLBACK") } }
            guard db.run("INSERT INTO playlists(name, created_at) VALUES(?, ?)", [name, Date().timeIntervalSince1970]) else {
                return false
            }
            let playlistId = db.lastInsertId
            for (position, songId) in songIds.enumerated() {
                guard db.run("INSERT INTO playlist_songs(playlist_id, song_id, position) VALUES(?, ?, ?)",
                             [playlistId, songId, position]) else { return false }
            }
            saved = db.exec("COMMIT")
            return saved
        }
        if saved { reloadPlaylists() }
        return saved
    }

    func renamePlaylist(_ id: Int64, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        db.run("UPDATE playlists SET name = ? WHERE id = ?", [trimmed, id])
        reloadPlaylists()
    }

    func deletePlaylist(_ id: Int64) {
        db.run("DELETE FROM playlist_songs WHERE playlist_id = ?", [id])
        db.run("DELETE FROM playlists WHERE id = ?", [id])
        reloadPlaylists()
    }

    func add(_ songIds: [String], to playlistId: Int64) {
        var position = 0
        db.query("SELECT COALESCE(MAX(position), -1) FROM playlist_songs WHERE playlist_id = ?", [playlistId]) { row in
            position = row.int(0) + 1
        }
        db.transaction {
            for id in songIds {
                if db.run("INSERT OR IGNORE INTO playlist_songs(playlist_id, song_id, position) VALUES(?, ?, ?)",
                          [playlistId, id, position]) {
                    position += 1
                }
            }
        }
        reloadPlaylists()
    }

    func remove(_ songId: String, from playlistId: Int64) {
        db.run("DELETE FROM playlist_songs WHERE playlist_id = ? AND song_id = ?", [playlistId, songId])
        reloadPlaylists()
    }

    // MARK: Chats and sync

    /// The storage forum. Another one picked instead: the old one's songs leave the library.
    func setStorage(_ chat: TGChat) {
        Log.info("library", "storage \(chat.id) \"\(chat.title)\"")
        let removed = [storage].compactMap { $0 }.filter { $0.id != chat.id }
        db.transaction {
            for chat in removed {
                removeSongFiles(chatId: chat.id)
                db.run("DELETE FROM playlist_songs WHERE song_id IN (SELECT id FROM songs WHERE chat_id = ?)", [chat.id])
                db.run("DELETE FROM lyrics WHERE song_id IN (SELECT id FROM songs WHERE chat_id = ?)", [chat.id])
                db.run("DELETE FROM songs WHERE chat_id = ?", [chat.id])
                db.run("DELETE FROM artists WHERE chat_id = ?", [chat.id])
                db.run("DELETE FROM albums WHERE chat_id = ?", [chat.id])
                db.run("DELETE FROM chats WHERE chat_id = ?", [chat.id])
            }
            db.run("INSERT INTO chats(chat_id, title, last_sync) VALUES(?, ?, 0) ON CONFLICT(chat_id) DO UPDATE SET title = excluded.title",
                   [chat.id, chat.title])
        }
        reloadChats()
        if !removed.isEmpty {
            reloadLibrary()
            reloadPlaylists()
        }
    }

    /// Right after sign-in with no storage picked: take the forum the helper made, if there is one.
    /// Only the one named OpenTGPlayer: some other lone group is never picked without the user's choice.
    /// A failed list request picks nothing (the picker shows the error and offers Retry).
    func pickStorageIfObvious() async {
        guard storage == nil else { return }
        guard let forums = try? await TGApi.loadForums() else { return }
        let named = forums.filter { $0.title.localizedCaseInsensitiveContains("OpenTGPlayer") }
        guard named.count == 1 else { return }
        setStorage(named[0])
        syncAll()
    }

    private func removeSongFiles(chatId: Int64) {
        for song in songs where song.chatId == chatId {
            if let file = song.localFile {
                try? FileManager.default.removeItem(at: Self.musicFolder.appendingPathComponent(file))
            }
        }
    }

    /// Reads new audio from every synced chat.
    private var lastSyncStart = Date.distantPast
    private var resyncAfter = false
    private var pendingSync: Task<Void, Never>?

    /// Something new arrived in the storage: sync a few seconds later, once for the whole batch
    /// (an album lands as groups of ten), and again after the current sync if one is running.
    func scheduleSync(after seconds: Double = 5, because reason: String) {
        pendingSync?.cancel()
        pendingSync = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            Log.info("sync", "wanted: \(reason)\(isSyncing ? ", after the current one" : "")")
            if isSyncing { resyncAfter = true } else { syncAll() }
        }
    }

    /// A song of an album we know, just posted into the storage (the server sends an ordered album track by track):
    /// in the library at once, from the message itself, without reading the forum. Anything else is left to a sync.
    func songArrived(_ audio: TGAudio) {
        guard let storage, storage.id == audio.chatId, storage.lastSync > 0,
              let key = audio.tmId.map({ "tm_" + $0 }) else { return scheduleSync(because: "new music") }
        var hasCard = false, known = false
        db.query("SELECT 1 FROM albums WHERE chat_id = ? AND key = ?", [audio.chatId, key]) { _ in hasCard = true }
        guard hasCard else { return scheduleSync(because: "new music") }
        let id = Song.makeId(chatId: audio.chatId, messageId: audio.messageId)
        db.query("SELECT 1 FROM songs WHERE id = ?", [id]) { _ in known = true }
        guard !known else { return }
        Log.info("library", "arrived \(id) \"\(audio.title)\"")
        insert([audio], arrivedInto: key)
        showArrived()
    }

    /// A new album's card, posted before its first song: saved at once too, or that song would wait for a sync.
    /// The sync still follows, for the artist.
    func cardArrived(_ message: TDObject) {
        scheduleSync(because: "new album")
        let topic = TGApi.topicId(of: message), service = serverTopics
        guard let storage, storage.lastSync > 0, topic != service.orders, topic != service.service,
              let card = ForumFormat.parseCard(TGApi.caption(of: message), topicId: topic, messageId: message.int64("id")) else { return }
        save(card, cover: TGApi.photoRemote(of: message), liked: false, chatId: storage.id)
        showArrived()
    }

    private func showArrived() {
        arrivals?.cancel()
        arrivals = Task {   // a group of ten comes as ten messages: one reload for them
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { reloadLibrary() }
        }
    }
    private var arrivals: Task<Void, Never>?

    /// Each topic's info as TDLib last sent it. TDLib sends a topic's info whenever it loads the topic into memory
    /// (the first read of the forum after launch sends all of them), not only when it changes: only a change syncs.
    private var topicInfos: [Int64: NSDictionary] = [:]

    func topicInfoArrived(_ info: NSDictionary) {
        let id = (info["forum_topic_id"] as? NSNumber)?.int64Value ?? 0
        if let seen = topicInfos.updateValue(info, forKey: id), seen != info {
            scheduleSync(because: "topic \(id) changed")
        }
    }

    /// Back in the app: catch up with what came while it was away, at most once a minute.
    func syncIfStale() {
        if Date().timeIntervalSince(lastSyncStart) > 60 { syncAll() }
    }

    /// How a sync ended; a failed read or a timeout is not "done".
    enum SyncOutcome: Equatable {
        case success(added: Int)
        case failure(String)
        case timeout
    }
    private var lastSyncOutcome: SyncOutcome?

    /// Sync and wait for it to finish (pull to refresh, first launch).
    @discardableResult
    func syncAndWait() async -> SyncOutcome {
        guard storage != nil, TelegramService.shared.isReady else {
            return .failure(String(localized: "Telegram isn't connected."))
        }
        syncAll()
        guard isSyncing else {
            return lastSyncOutcome ?? .failure(syncStatus.isEmpty ? String(localized: "Couldn't read the storage.") : syncStatus)
        }
        var waited = 0
        while isSyncing && waited < 600 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }
        if isSyncing { return .timeout }
        return lastSyncOutcome ?? .failure(syncStatus.isEmpty ? String(localized: "Couldn't read the storage.") : syncStatus)
    }

    /// The storage chat, for telling its new messages from the rest of Telegram.
    var storageChatId: Int64? { storage?.id }

    func syncAll() {
        guard !isSyncing, TelegramService.shared.isReady, let chat = storage else { return }
        isSyncing = true
        lastSyncStart = Date()
        lastSyncOutcome = nil
        syncStatus = "Reading \(chat.title)…"
        Task {
            let background = UIApplication.shared.beginBackgroundTask(withName: "library-sync")
            Log.info("sync", "start, \(chat.lastSync > 0 ? "after the last one" : "full read"), \(songs.count) songs now")
            let started = Date()
            // syncChat is nonisolated: Telegram reads and database writes run off the main thread, only the result comes here.
            let added: Int?
            do {
                added = try await syncChat(chat)
                Log.info("sync", "done in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, \(added ?? 0) new")
            } catch {
                added = nil
                Log.error("sync", "failed after \(String(format: "%.1f", Date().timeIntervalSince(started))) s: \(error)")
            }
            if added != nil { storage?.lastSync = Date().timeIntervalSince1970 }
            // The outcome and status come before isSyncing clears, so `syncAndWait` never sees a stale result.
            if let added {
                let message = added == 0 ? "Up to date" : "Added \(Format.songCount(added))"
                syncStatus = message
                lastSyncOutcome = .success(added: added)
            } else {
                let message = String(localized: "The storage couldn't be read. Try again later.")
                syncStatus = message
                lastSyncOutcome = .failure(message)
            }
            isSyncing = false
            if resyncAfter {
                resyncAfter = false
                scheduleSync(after: 1, because: "something arrived during the sync")
            }
            reloadLibrary()
            reloadPlaylists()
            reloadLinks()
            fetchCovers()
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    private func setStatus(_ text: String) { syncStatus = text }

    private nonisolated func syncChat(_ chat: SyncedChat) async throws -> Int {
        let hiddenTopics = try await readForumLayout(chat)
        await reloadLibrary()   // artists and albums show before all the songs are read
        // Songs added on arrival don't say that everything older is here too: an incremental read doesn't stop at them.
        var known = Set<Int64>(), arrived = Set<Int64>()
        db.query("SELECT message_id, live FROM songs WHERE chat_id = ?", [chat.id]) { row in
            known.insert(row.int64(0))
            if row.bool(1) { arrived.insert(row.int64(0)) }
        }
        // A new links.json means the helper changed the forum (it may have deleted or re-sent songs): read it all.
        let links = try await linksMessage(chat)
        let incremental = chat.lastSync > 0 && !(links.map { linksChanged($0, chat: chat) } ?? false)
        var added = 0
        // An incremental read stops at the first songs it knows, so it keeps its pages until it has them all: the first
        // page saved without the next ones (connection lost, app closed) would hide them from every later sync.
        var held: [TGAudio] = []
        var statusShown = Date.distantPast
        for documents in [false, true] {
            var from: Int64 = 0
            while true {
                let page = try await TGApi.audioPage(chatId: chat.id, from: from, documents: documents)
                if page.rawCount == 0 { break }
                let reachedKnown = page.items.contains { known.contains($0.messageId) && !arrived.contains($0.messageId) }  // before this page joins known
                let fresh = page.items.filter { !known.contains($0.messageId) && !hiddenTopics.contains($0.topicId) }
                if !incremental {
                    let thumbs = page.items.filter { known.contains($0.messageId) && $0.thumbRemote != nil }
                    db.transaction {
                        for item in thumbs {
                            db.run("UPDATE songs SET thumb_remote = ? WHERE chat_id = ? AND message_id = ? AND thumb_remote IS NULL",
                                   [item.thumbRemote, item.chatId, item.messageId])
                        }
                    }
                }
                if !fresh.isEmpty {
                    if incremental { held += fresh } else { insert(fresh) }
                    fresh.forEach { known.insert($0.messageId) }
                    added += fresh.count
                    // At most once a second: every change of the status redraws each page that watches the library.
                    if Date().timeIntervalSince(statusShown) > 1 {
                        statusShown = Date()
                        await setStatus("\(chat.title): \(Format.songCount(added)) new")
                    }
                }
                // After the first full read, stop once we reach songs we already have.
                if incremental && reachedKnown { break }
                if page.next == 0 || page.next == from { break }
                from = page.next
            }
        }
        insert(held)
        if let links { try await readLinks(chat, message: links) }
        await sendTaps(olderThan: Date().timeIntervalSince1970 - 60)   // a tap of the last minute may still be on its way
        try await readLiked(chat)
        try await readMissingCards(chat)
        relink(chatId: chat.id)
        try await readForumPlaylists(chat)
        db.transaction {
            for id in arrived { db.run("UPDATE songs SET live = 0 WHERE chat_id = ? AND message_id = ?", [chat.id, id]) }
        }
        db.run("UPDATE chats SET last_sync = ? WHERE chat_id = ?", [Date().timeIntervalSince1970, chat.id])
        return added
    }

    /// `arrivedInto`: the album of songs added on arrival (`songArrived`); a sync links its songs itself (`relink`).
    private nonisolated func insert(_ items: [TGAudio], arrivedInto album: String? = nil) {
        db.transaction {
            for item in items {
                db.run("""
                INSERT OR IGNORE INTO songs(id, chat_id, message_id, title, artist, album, duration, file_name, mime, size, date,
                    added_at, topic_id, reply_to, media_album_id, tm_id, file_unique_id, track_no, track_uid, thumb_remote)
                VALUES(?, ?, ?, ?, ?, '', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [Song.makeId(chatId: item.chatId, messageId: item.messageId), item.chatId, item.messageId,
                      item.title, item.artist, item.duration, item.fileName, item.mime, item.size, item.date,
                      Double(item.date), item.topicId, item.replyTo, item.mediaAlbumId, item.tmId, item.fileUniqueId,
                      ForumFormat.trackNumber(fileName: item.fileName) ?? 0, item.trackUid, item.thumbRemote])
                if let album {
                    db.run("UPDATE songs SET album_key = ?, live = 1 WHERE chat_id = ? AND message_id = ?", [album, item.chatId, item.messageId])
                }
            }
        }
    }

    // MARK: Storage forum

    /// Artists (topics) and albums (cards) as the forum has them now. Returns the service topics,
    /// whose messages aren't music.
    private nonisolated func readForumLayout(_ chat: SyncedChat) async throws -> Set<Int64> {
        await setStatus("Reading artists…")
        var topics = try await TGApi.forumTopics(chatId: chat.id)
        var hidden = Set<Int64>()
        var serviceTopics: [String: Int64] = [:]
        for tag in [ForumFormat.ordersTag, ForumFormat.serviceTag] {
            for message in try await TGApi.tagged(tag, chatId: chat.id) {
                let topic = TGApi.topicId(of: message)
                hidden.insert(topic)
                if topic != 0 { serviceTopics[tag] = topic }
            }
        }
        hidden.remove(0)
        // Songs of topics that aren't listed. General (1) may not be listed as a topic.
        func orphans() -> [String] {
            let alive = Set(topics.map(\.id))
            var ids: [String] = []
            db.query("SELECT id, topic_id FROM songs WHERE chat_id = ? AND topic_id > 1", [chat.id]) { row in
                if !alive.contains(row.int64(1)), let id = row.string(0) { ids.append(id) }
            }
            return ids
        }
        if !orphans().isEmpty {
            // Topics come by their last message, 100 a page: one the helper posts into meanwhile moves to the top and
            // is on neither page. By the second read it's at the top: only a topic missing from both is gone.
            let again = try await TGApi.forumTopics(chatId: chat.id)
            topics += again.filter { topic in !topics.contains { $0.id == topic.id } }
            // An empty list is a failed read, not an empty forum.
            if !again.isEmpty { removeSongs(orphans()) }
        }
        // A playlist topic's songs are music, but the topic is not an artist.
        let playlistTopics = Set(try await TGApi.tagged(ForumFormat.playlistTag, chatId: chat.id).map { TGApi.topicId(of: $0) })
        db.run("UPDATE chats SET orders_topic = ?, service_topic = ? WHERE chat_id = ?",
               [serviceTopics[ForumFormat.ordersTag] ?? 0, serviceTopics[ForumFormat.serviceTag] ?? 0, chat.id])
        await setStatus("Reading albums…")
        var cards: [(ForumFormat.Card, (id: String, uid: String?)?, Bool)] = []
        let tagged = try await TGApi.tagged(ForumFormat.cardTag, chatId: chat.id)
        // The search is behind: a card it doesn't show may have been posted a minute ago. Gone is what isn't there by id.
        let shown = Set(tagged.map { $0.int64("id") })
        var unseen: [Int64] = []
        db.query("SELECT card_message_id FROM albums WHERE chat_id = ?", [chat.id]) { row in
            if !shown.contains(row.int64(0)) { unseen.append(row.int64(0)) }
        }
        for message in tagged + (try await TGApi.messages(chatId: chat.id, ids: unseen)) {
            let topic = TGApi.topicId(of: message)
            guard !hidden.contains(topic),
                  let card = ForumFormat.parseCard(TGApi.caption(of: message), topicId: topic, messageId: message.int64("id"))
            else { continue }
            cards.append((card, TGApi.photoRemote(of: message), TGApi.chosen(LibraryStore.heart, in: message)))
        }
        db.transaction {
            db.run("DELETE FROM artists WHERE chat_id = ?", [chat.id])
            for topic in topics where !hidden.contains(topic.id) && !playlistTopics.contains(topic.id) {
                db.run("INSERT OR REPLACE INTO artists(chat_id, topic_id, name) VALUES(?, ?, ?)", [chat.id, topic.id, topic.name])
            }
            let keys = Set(cards.map { $0.0.key })
            var stale: [String] = []
            db.query("SELECT key FROM albums WHERE chat_id = ?", [chat.id]) { row in
                if let key = row.string(0), !keys.contains(key) { stale.append(key) }
            }
            for key in stale { db.run("DELETE FROM albums WHERE chat_id = ? AND key = ?", [chat.id, key]) }
            for (card, cover, liked) in cards {
                save(card, cover: cover, liked: liked, chatId: chat.id)
            }
        }
        return hidden
    }

    private nonisolated func save(_ card: ForumFormat.Card, cover: (id: String, uid: String?)?, liked: Bool, chatId: Int64) {
        // A new photo on the card drops the cover kept for the old one. Compared by unique_id: the remote id
        // differs on every read, comparing it wiped the cover at each sync and the card blinked.
        // A row from before cover_uid keeps its cover and just takes the uid.
        db.run("""
        INSERT INTO albums(chat_id, key, title, year, kind, topic_id, card_message_id, cover_remote, cover_uid, itunes_id, liked, hot)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(chat_id, key) DO UPDATE SET title = excluded.title, year = excluded.year, kind = excluded.kind,
            topic_id = excluded.topic_id, card_message_id = excluded.card_message_id, itunes_id = excluded.itunes_id,
            cover_file = CASE WHEN cover_uid IS NULL OR cover_uid IS excluded.cover_uid THEN cover_file ELSE NULL END,
            cover_remote = excluded.cover_remote, cover_uid = excluded.cover_uid, liked = excluded.liked, hot = excluded.hot
        """, [chatId, card.key, card.title, card.year, card.kind, card.topicId, card.messageId, cover?.id, cover?.uid, card.itunesId, liked,
              card.hot.map(String.init).joined(separator: ",")])
    }

    /// The forum's playlist topics as local playlists, matched by their #pl_ key: the topic's songs in the order
    /// they were posted. A playlist that changed in the forum replaces its songs here.
    // ponytail: local edits to a mirrored playlist are overwritten on the next sync; make them read-only if it bites
    private nonisolated func readForumPlaylists(_ chat: SyncedChat) async throws {
        for message in try await TGApi.tagged(ForumFormat.playlistTag, chatId: chat.id) {
            let topic = TGApi.topicId(of: message)
            guard topic != 0, let (key, name) = ForumFormat.parsePlaylist(TGApi.caption(of: message)) else { continue }
            var songIds: [String] = []
            db.query("SELECT id FROM songs WHERE chat_id = ? AND topic_id = ? ORDER BY message_id", [chat.id, topic]) { row in
                if let id = row.string(0) { songIds.append(id) }
            }
            var playlistId: Int64?
            db.query("SELECT id FROM playlists WHERE ext_key = ?", [key]) { row in playlistId = row.int64(0) }
            db.transaction {
                if let id = playlistId {
                    db.run("UPDATE playlists SET name = ? WHERE id = ?", [name, id])
                    db.run("DELETE FROM playlist_songs WHERE playlist_id = ?", [id])
                } else {
                    db.run("INSERT INTO playlists(name, created_at, ext_key) VALUES(?, ?, ?)",
                           [name, Date().timeIntervalSince1970, key])
                    playlistId = db.lastInsertId
                }
                for (position, songId) in songIds.enumerated() {
                    db.run("INSERT OR IGNORE INTO playlist_songs(playlist_id, song_id, position) VALUES(?, ?, ?)",
                           [playlistId!, songId, position])
                }
            }
        }
    }

    /// links.json from ⚙ Сервис, when the helper has changed it: our tracks' ids on the services. The helper
    /// rewrites it after every change in the forum, so that is also when songs deleted from Telegram are dropped.
    private nonisolated func linksMessage(_ chat: SyncedChat) async throws -> TDObject? {
        try await TGApi.tagged(ForumFormat.linksTag, chatId: chat.id).max(by: { $0.int64("id") < $1.int64("id") })
    }

    private nonisolated func linksChanged(_ message: TDObject, chat: SyncedChat) -> Bool {
        var stored: String?
        db.query("SELECT links_remote FROM chats WHERE chat_id = ?", [chat.id]) { row in stored = row.string(0) }
        return TGApi.fileOf(message: message)?.object("remote")?.string("id") != stored
    }

    private nonisolated func readLinks(_ chat: SyncedChat, message: TDObject) async throws {
        guard linksChanged(message, chat: chat), let remote = TGApi.fileOf(message: message)?.object("remote")?.string("id") else { return }
        let path = try await TGApi.downloadRemote(remote, type: "fileTypeDocument")
        guard let data = FileManager.default.contents(atPath: path), let links = ForumFormat.links(data) else { return }
        db.transaction {
            db.run("DELETE FROM track_links")
            for link in links {
                db.run("INSERT OR REPLACE INTO track_links(service, sid, uid) VALUES(?, ?, ?)", [link.service, link.sid, link.uid])
            }
            db.run("DELETE FROM track_covers")
            for (uid, url) in ForumFormat.covers(data) {
                db.run("INSERT OR REPLACE INTO track_covers(uid, url) VALUES(?, ?)", [uid, url])
            }
            db.run("DELETE FROM track_albums")
            for (uid, album) in ForumFormat.recordedOn(data) {
                db.run("INSERT OR REPLACE INTO track_albums(uid, album) VALUES(?, ?)", [uid, album])
            }
        }
        var ids: [Int64] = []
        db.query("SELECT message_id FROM songs WHERE chat_id = ?", [chat.id]) { row in ids.append(row.int64(0)) }
        let alive = try await TGApi.existing(chatId: chat.id, ids: ids)
        removeSongs(ids.filter { !alive.contains($0) }.map { Song.makeId(chatId: chat.id, messageId: $0) })
        db.run("UPDATE chats SET links_remote = ? WHERE chat_id = ?", [remote, chat.id])
    }

    /// liked.json from the helper: which songs have your ❤️. Read when it changes, at every sync, incremental or not:
    /// the helper puts ❤️ on songs read long ago (a like from Yandex), which an incremental read never sees again.
    private nonisolated func readLiked(_ chat: SyncedChat) async throws {
        guard let message = try await TGApi.tagged(ForumFormat.likedTag, chatId: chat.id).max(by: { $0.int64("id") < $1.int64("id") }),
              let remote = TGApi.fileOf(message: message)?.object("remote")?.string("id") else { return }
        var stored: String?
        db.query("SELECT liked_remote FROM chats WHERE chat_id = ?", [chat.id]) { row in stored = row.string(0) }
        guard remote != stored else { return }
        let path = try await TGApi.downloadRemote(remote, type: "fileTypeDocument")
        guard let data = FileManager.default.contents(atPath: path), let liked = ForumFormat.liked(data) else { return }
        applyLiked(liked, chatId: chat.id)
        db.run("UPDATE chats SET liked_remote = ? WHERE chat_id = ?", [remote, chat.id])
    }

    /// Marks the storage's songs as liked.json says, in its order (newest first). A ♥ tapped (or sent) here less
    /// than `pendingFor` before liked.json was written may be missing from it: such a tap still stands, and so does
    /// one not sent yet.
    /// Songs without our id (#tr_) aren't in the helper's world and keep their own flag.
    nonisolated func applyLiked(_ liked: (at: Double, uids: [String]), chatId: Int64, pendingFor: Double = 900) {
        var pending: [String: (liked: Bool, at: Double)] = [:]
        db.query("SELECT uid, liked, at FROM like_pending WHERE sent = 0 OR max(at, sent) > ?", [liked.at - pendingFor]) { row in
            if let uid = row.string(0) { pending[uid] = (row.bool(1), row.double(2)) }
        }
        var rank: [String: Int] = [:]
        for (position, uid) in liked.uids.enumerated() where rank[uid] == nil { rank[uid] = position }
        var rows: [(id: String, uid: String)] = []
        db.query("SELECT id, track_uid FROM songs WHERE chat_id = ? AND track_uid IS NOT NULL", [chatId]) { row in
            if let id = row.string(0), let uid = row.string(1) { rows.append((id, uid)) }
        }
        db.transaction {
            db.run("DELETE FROM like_pending WHERE sent > 0 AND max(at, sent) <= ?", [liked.at - pendingFor])
            for row in rows {
                if let tap = pending[row.uid] {
                    db.run("UPDATE songs SET liked = ?, liked_at = ? WHERE id = ?", [tap.liked, tap.at, row.id])
                } else if let position = rank[row.uid] {
                    db.run("UPDATE songs SET liked = 1, liked_at = ? WHERE id = ?", [liked.at - Double(position), row.id])
                } else {
                    db.run("UPDATE songs SET liked = 0 WHERE id = ? AND liked = 1", [row.id])
                }
            }
        }
    }

    /// iTunes track id → our track id: how the catalog knows a song is in your library.
    @Published private(set) var itunesUids: [Int64: String] = [:]

    func reloadLinks() {
        load("links", { db in
            var map: [Int64: String] = [:]
            db.query("SELECT sid, uid FROM track_links WHERE service = 'itunes'") { row in
                if let sid = row.string(0).flatMap(Int64.init), let uid = row.string(1) { map[sid] = uid }
            }
            return map
        }) { [weak self] in self?.itunesUids = $0 }
    }

    private nonisolated func removeSongs(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        Log.info("library", "removing \(ids.count) songs gone from the storage")
        for id in ids {
            db.query("SELECT local_file FROM songs WHERE id = ?", [id]) { row in
                if let file = row.string(0) { try? FileManager.default.removeItem(at: Self.musicFolder.appendingPathComponent(file)) }
            }
        }
        db.transaction {
            for id in ids {
                db.run("DELETE FROM playlist_songs WHERE song_id = ?", [id])
                db.run("DELETE FROM lyrics WHERE song_id = ?", [id])
                db.run("DELETE FROM songs WHERE id = ?", [id])
            }
        }
    }

    /// Songs whose album we don't know: its card was just posted and the search doesn't show it yet. They reply to it.
    private nonisolated func readMissingCards(_ chat: SyncedChat) async throws {
        var ids: [Int64] = []
        db.query("""
        SELECT DISTINCT reply_to FROM songs s WHERE chat_id = ? AND tm_id IS NOT NULL AND reply_to != 0
            AND NOT EXISTS (SELECT 1 FROM albums a WHERE a.chat_id = s.chat_id AND a.key = 'tm_' || s.tm_id)
        """, [chat.id]) { row in ids.append(row.int64(0)) }
        for message in try await TGApi.messages(chatId: chat.id, ids: ids) {
            guard let card = ForumFormat.parseCard(TGApi.caption(of: message), topicId: TGApi.topicId(of: message),
                                                   messageId: message.int64("id")) else { continue }
            save(card, cover: TGApi.photoRemote(of: message), liked: TGApi.chosen(LibraryStore.heart, in: message), chatId: chat.id)
        }
    }

    /// Puts every song of the forum into its album (or its artist's Singles) by the forum rules.
    /// Writes only the songs whose album changed: rewriting all of them took the longest part of every sync.
    private nonisolated func relink(chatId: Int64) {
        var items: [ForumFormat.Item] = []
        var current: [Int64: String] = [:]
        db.query("SELECT message_id, topic_id, reply_to, media_album_id, tm_id, album_key FROM songs WHERE chat_id = ?", [chatId]) { row in
            items.append(ForumFormat.Item(messageId: row.int64(0), topicId: row.int64(1), replyTo: row.int64(2),
                                          mediaAlbumId: row.int64(3), tmId: row.string(4)))
            if let key = row.string(5) { current[row.int64(0)] = key }
        }
        var cards: [ForumFormat.Card] = []
        db.query("SELECT key, title, year, kind, topic_id, card_message_id FROM albums WHERE chat_id = ?", [chatId]) { row in
            cards.append(ForumFormat.Card(key: row.string(0) ?? "", title: row.string(1) ?? "", year: row.isNull(2) ? nil : row.int(2),
                                          kind: row.string(3) ?? "album", topicId: row.int64(4), messageId: row.int64(5)))
        }
        let links = ForumFormat.link(items, cards: cards)
        let changed = items.filter { links[$0.messageId] != current[$0.messageId] }
        guard !changed.isEmpty else { return }
        db.transaction {
            for item in changed {
                db.run("UPDATE songs SET album_key = ? WHERE chat_id = ? AND message_id = ?",
                       [links[item.messageId], chatId, item.messageId])
            }
        }
    }

    /// Downloads the card photos that have no cover file yet, one at a time.
    private var fetchingCovers = false

    func fetchCovers() {
        guard !fetchingCovers else { return }
        var pending: [(String, String)] = []
        db.query("SELECT key, cover_remote FROM albums WHERE chat_id = ? AND cover_remote IS NOT NULL AND cover_file IS NULL",
                 [syncedChatId]) { row in
            if let key = row.string(0), let remote = row.string(1) { pending.append((key, remote)) }
        }
        guard !pending.isEmpty else { return }
        fetchingCovers = true
        let chat = syncedChatId
        Task {
            await downloadCovers(pending, chat: chat)
            fetchingCovers = false
            reloadLibrary()
        }
    }

    /// Off the main thread: the downloads, the file copies and the rows.
    private nonisolated func downloadCovers(_ pending: [(String, String)], chat: Int64) async {
        for (key, remote) in pending {
            guard let path = try? await TGApi.downloadRemote(remote, priority: 1) else {
                Log.warn("covers", "album \(key): the card photo didn't download")
                continue
            }
            let name = key.replacingOccurrences(of: ":", with: "_") + ".jpg"
            let target = Self.coversFolder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            guard (try? FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: target)) != nil else { continue }
            db.run("UPDATE albums SET cover_file = ? WHERE chat_id = ? AND key = ?", [name, chat, key])
        }
    }

    func removeFromLibrary(_ id: String) {
        if let file = song(id)?.localFile {
            try? FileManager.default.removeItem(at: Self.musicFolder.appendingPathComponent(file))
        }
        db.run("DELETE FROM playlist_songs WHERE song_id = ?", [id])
        db.run("DELETE FROM lyrics WHERE song_id = ?", [id])
        db.run("DELETE FROM songs WHERE id = ?", [id])
        reloadLibrary()
        reloadPlaylists()
    }

    // MARK: Downloads

    func localURL(for song: Song) -> URL? {
        guard let file = song.localFile else { return nil }
        let url = Self.musicFolder.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func download(_ id: String) {
        guard let song = song(id), !song.isKept, !downloading.contains(id) else { return }
        if localURL(for: song) != nil { return keep(id) }   // it had saved itself: the file is here already
        downloading.insert(id)
        Log.info("download", "start \(id) \"\(song.title)\"")
        Task {
            defer { downloading.remove(id) }
            do {
                // Being saved by itself this very moment: that file will do.
                while saving.contains(id) { try await Task.sleep(nanoseconds: 100_000_000) }
                if let now = self.song(id), localURL(for: now) != nil { return keep(id) }
                let file = try await TGApi.audioFile(chatId: song.chatId, messageId: song.messageId)
                try await store(song, fileId: file.int("id"), auto: false)
                Log.info("download", "done \(id)")
            } catch {
                downloadError = "Couldn't download \(song.title): \(TelegramService.friendly(error))"
                Log.error("download", "\(id) failed: \(error)")
            }
        }
    }

    /// Puts Telegram's copy of a song into Music, then into the database: closed in between, the next time does both again.
    private func store(_ song: Song, fileId: Int, auto: Bool) async throws {
        let path = try await TGApi.downloadWhole(fileId: fileId)
        let id = song.id, name = "\(id).\(song.fileExtension)"
        let target = Self.musicFolder.appendingPathComponent(name)
        try await Self.place(URL(fileURLWithPath: path), at: target)
        // A download asked for meanwhile stays a download; a song deleted meanwhile leaves no file.
        db.run("UPDATE songs SET auto_saved = CASE WHEN ? AND (local_file IS NULL OR auto_saved) THEN 1 ELSE 0 END, local_file = ? WHERE id = ?",
               [auto, name, id])
        var saved: Bool?
        db.query("SELECT auto_saved FROM songs WHERE id = ?", [id]) { row in saved = row.bool(0) }
        guard let saved else {
            try? FileManager.default.removeItem(at: target)
            return
        }
        Self.setBackup(target, !saved)
        mutate(id) { $0.localFile = name; $0.autoSaved = saved }
        // The song now lives in Music; Telegram's copy would only take the space twice.
        // Not while it's playing from that copy: the cache limit removes it later.
        let player = PlayerController.shared
        if player.current?.id != id, player.streamingPath != path {
            await TGApi.deleteLocalFile(fileId: fileId)
        }
    }

    /// Off the main thread. A copy beside, then a rename: the file in Music is always whole, whoever else writes it.
    private nonisolated static func place(_ source: URL, at target: URL) async throws {
        let part = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: part) }
        try FileManager.default.copyItem(at: source, to: part)
        guard rename(part.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Downloads go into the iPhone's backup; what saved itself doesn't.
    private nonisolated static func setBackup(_ file: URL, _ included: Bool) {
        var file = file, values = URLResourceValues()
        values.isExcludedFromBackup = !included
        try? file.setResourceValues(values)
    }

    func removeDownload(_ id: String) { removeFromPhone([id]) }

    /// Takes the files off this iPhone; the songs stay in the library and play from Telegram. The file that is playing
    /// goes once the player has left it (`playerLeft`).
    func removeFromPhone(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let playing = PlayerController.shared.current?.id
        var files: [String] = []
        db.transaction {
            for id in ids {
                db.query("SELECT local_file FROM songs WHERE id = ?", [id]) { row in
                    guard let file = row.string(0) else { return }
                    if id == playing { removeLater[id] = file } else { files.append(file) }
                }
                db.run("UPDATE songs SET local_file = NULL, auto_saved = 0 WHERE id = ?", [id])
            }
        }
        for file in files { try? FileManager.default.removeItem(at: Self.musicFolder.appendingPathComponent(file)) }
        mutate(ids) { $0.localFile = nil; $0.autoSaved = false }
    }

    /// Files of songs taken off the phone while they played, by song.
    // ponytail: in memory only, the app closed before the song ends leaves one file behind till the song is saved again
    private var removeLater: [String: String] = [:]

    /// The player has let go of what it played: `playing` is the song it is on now.
    func playerLeft(playing: String?) {
        for (id, file) in removeLater where id != playing {
            removeLater[id] = nil
            var saved = false   // again, meanwhile
            db.query("SELECT 1 FROM songs WHERE id = ? AND local_file IS NOT NULL", [id]) { _ in saved = true }
            if !saved { try? FileManager.default.removeItem(at: Self.musicFolder.appendingPathComponent(file)) }
        }
    }

    // MARK: Saved by themselves (decisions/2026-12-23-047)
    // A song heard to its end stays on the phone (auto_saved = 1) till the room for such songs is over; then those not
    // heard for the longest go (last_heard). Downloads are apart: never counted, never removed by themselves.

    /// Free room on the iPhone (tests set it). nil: unknown.
    var freeSpace: () -> Int64? = {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return free.flatMap { $0 > 0 ? $0 : nil }   // the simulator says 0
    }
    /// Below this much free room songs go whatever the limit is.
    static let roomToLeave: Int64 = 1_000_000_000
    /// Songs being saved right now: their Telegram download must not be cancelled.
    private(set) var saving: Set<String> = []

    /// Heard to its end, just now. Not in `listens`: that counts from half a song, and Clear History empties it.
    func markHeard(_ id: String) {
        db.run("UPDATE songs SET last_heard = ? WHERE id = ?", [Date().timeIntervalSince1970, id])
    }

    /// Keeps a song that was streamed to its end, once the player has left it: its file is Telegram's already.
    func autoSave(_ id: String, fileId: Int) {
        guard AutoSaveLimit.current != .off, let song = song(id), !downloading.contains(id), !saving.contains(id),
              localURL(for: song) == nil else { return }
        saving.insert(id)
        Task {
            let background = UIApplication.shared.beginBackgroundTask(withName: "auto-save")
            defer {
                saving.remove(id)
                UIApplication.shared.endBackgroundTask(background)
            }
            do {
                try await store(song, fileId: fileId, auto: true)
                Log.info("autosave", "saved \(id) \"\(song.title)\", \(Format.bytes(song.size))")
                trimAutoSaved()
            } catch {
                Log.warn("autosave", "\(id) not saved: \(error)")   // heard again, it's tried again
            }
        }
    }

    /// A song that saved itself becomes a download: the same file, nothing to fetch.
    private func keep(_ id: String) {
        guard let file = song(id)?.localFile else { return }
        db.run("UPDATE songs SET auto_saved = 0 WHERE id = ?", [id])
        Self.setBackup(Self.musicFolder.appendingPathComponent(file), true)
        mutate(id) { $0.autoSaved = false }
        Log.info("autosave", "kept \(id)")
    }

    /// The songs over `limit` (or needed to leave the iPhone some room), those not heard for the longest first. Never the
    /// one playing, nor the one a sample returns to.
    func autoSavedExcess(limit: AutoSaveLimit) -> [(id: String, size: Int64)] {
        var files: [(id: String, size: Int64)] = []
        db.query("SELECT id, size FROM songs WHERE local_file IS NOT NULL AND auto_saved = 1 ORDER BY last_heard, id") { row in
            files.append((row.string(0) ?? "", row.int64(1)))
        }
        guard !files.isEmpty else { return [] }
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        var over = total - limit.bytes
        if let free = freeSpace() { over = max(over, Self.roomToLeave - free) }
        let player = PlayerController.shared
        let busy = [player.current?.id, player.returnSong?.id]
        var excess: [(id: String, size: Int64)] = []
        for file in files where !busy.contains(file.id) {
            guard over > 0 else { break }
            excess.append(file)
            over -= file.size
        }
        return excess
    }

    func trimAutoSaved() {
        let excess = autoSavedExcess(limit: .current)
        guard !excess.isEmpty else { return }
        Log.info("autosave", "removing \(excess.count) not heard for the longest, \(Format.bytes(excess.reduce(0) { $0 + $1.size }))")
        removeFromPhone(excess.map(\.id))
    }

    /// The Clear buttons: what saved itself, what you downloaded, or both.
    func clearPhone(auto: Bool, kept: Bool) {
        let ids = songs.filter { $0.isDownloaded && ($0.autoSaved ? auto : kept) }.map(\.id)
        Log.info("autosave", "clearing \(ids.count) songs, auto \(auto), downloads \(kept)")
        removeFromPhone(ids)
    }

    // MARK: Lyrics

    struct LyricsRecord {
        let synced: String?
        let plain: String?
    }

    func cachedLyrics(_ id: String) -> LyricsRecord? {
        var record: LyricsRecord?
        db.query("SELECT synced, plain FROM lyrics WHERE song_id = ?", [id]) { row in
            record = LyricsRecord(synced: row.string(0), plain: row.string(1))
        }
        return record
    }

    func saveLyrics(_ id: String, synced: String?, plain: String?) {
        db.run("INSERT OR REPLACE INTO lyrics(song_id, synced, plain, fetched_at) VALUES(?, ?, ?, ?)",
               [id, synced, plain, Date().timeIntervalSince1970])
    }

    func forgetLyrics(_ id: String) {
        db.run("DELETE FROM lyrics WHERE song_id = ?", [id])
    }
}

// MARK: Album likes, hiding, deleting

extension LibraryStore {
    /// The reaction that is an album's like: ❤️ on its card, which the server reads and anyone sees in Telegram.
    static let heart = "❤"

    private func reloadHidden() {
        var items: [HiddenItem] = []
        db.query("SELECT kind, key, title FROM hidden ORDER BY title COLLATE NOCASE") { row in
            items.append(HiddenItem(kind: row.string(0) ?? "", key: row.string(1) ?? "", title: row.string(2) ?? ""))
        }
        hiddenItems = items
    }

    private func reloadLikedCatalog() {
        var albums: [Catalog.Album] = []
        db.query("SELECT itunes_id, title, artist, artwork, year, count FROM liked_albums ORDER BY liked_at DESC") { row in
            albums.append(Catalog.Album(id: row.int64(0), title: row.string(1) ?? "", artist: row.string(2) ?? "", artistId: 0,
                                        year: row.isNull(4) ? nil : row.int(4), count: row.int(5), artwork: row.string(3), link: nil))
        }
        likedCatalog = albums
        var tracks: Set<Int64> = []
        db.query("SELECT track FROM catalog_likes WHERE liked = 1") { row in tracks.insert(row.int64(0)) }
        likedCatalogTracks = tracks
    }

    func isLiked(_ album: Catalog.Album) -> Bool {
        ownedAlbum(album)?.liked ?? likedCatalog.contains { $0.id == album.id }
    }

    /// ♡ on an album of the storage: ❤️ on its card, and the server likes it in your services.
    func toggleLike(_ album: Album) {
        let liked = !album.liked
        var card: Int64 = 0
        db.query("SELECT card_message_id FROM albums WHERE chat_id = ? AND key = ?", [syncedChatId, album.id]) { row in card = row.int64(0) }
        db.run("UPDATE albums SET liked = ? WHERE chat_id = ? AND key = ?", [liked, syncedChatId, album.id])
        if let position = albums.firstIndex(where: { $0.id == album.id }) { albums[position].liked = liked }
        // The artist topic's name; an album without one in the list (a single put elsewhere) by its songs' artist.
        let chat = syncedChatId
        let artist = artist(album.topicId)?.name ?? songs(in: .album(album.id)).first?.artist ?? ""
        Task {
            if card != 0 { try? await TGApi.react(chatId: chat, messageId: card, emoji: Self.heart, on: liked) }
        }
        RequestStore.shared.sendLike(artist: artist, album: album.title, year: album.year, itunes: album.itunesId, like: liked)
        likedToast(liked, album.title, artist)
    }

    /// ♡ on a catalog album: yours → as above; otherwise it joins the library as liked (no files) and the server likes it.
    func toggleLike(_ album: Catalog.Album) {
        if let mine = ownedAlbum(album) { return toggleLike(mine) }
        let liked = !likedCatalog.contains { $0.id == album.id }
        if liked {
            db.run("INSERT OR REPLACE INTO liked_albums VALUES(?, ?, ?, ?, ?, ?, ?)",
                   [album.id, album.shortTitle, album.artist, album.artwork, album.year, album.count, Date().timeIntervalSince1970])
        } else {
            db.run("DELETE FROM liked_albums WHERE itunes_id = ?", [album.id])
        }
        reloadLikedCatalog()
        RequestStore.shared.sendLike(artist: album.artist, album: album.shortTitle, year: album.year, itunes: album.id, like: liked)
        likedToast(liked, album.shortTitle, album.artist)
    }

    private func likedToast(_ liked: Bool, _ title: String, _ artist: String) {
        ToastCenter.shared.show(.like, liked ? String(localized: "Added to your likes") : String(localized: "Removed from your likes"),
                                "\(title) · \(artist)")
    }

    /// Off this phone only: the album (or the whole artist) stays in Telegram; Account → Hidden brings it back.
    /// Hiding deletes the album's downloads; it isn't offered while a request for the album is still at work.
    @discardableResult
    func hide(_ album: Album) -> Bool {
        guard albumStillInStorage(album) else {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't hide the album"),
                                    String(localized: "It is no longer in the current storage."))
            return false
        }
        guard !RequestStore.shared.isActive(album: album.itunesId) else {
            ToastCenter.shared.show(.failed, String(localized: "The request is still in progress"),
                                    String(localized: "Hiding and deleting are available after it finishes."))
            return false
        }
        let songs = songs(in: .album(album.id))
        removeFromPhone(songs.filter(\.isDownloaded).map(\.id))
        PlayerController.shared.dropFromQueue(Set(songs.map(\.id)))
        db.run("INSERT OR REPLACE INTO hidden VALUES('album', ?, ?)", [album.id, album.title])
        reloadAfterHiding()
        ToastCenter.shared.show(.done, String(localized: "Album hidden"), album.title,
                                action: String(localized: "Show")) { [weak self] in
            guard let self else { return }
            self.unhide(HiddenItem(kind: "album", key: album.id, title: album.title))
        }
        return true
    }

    /// Off this iPhone only: the local files go, the album stays in Telegram and the library.
    @discardableResult
    func removeAlbumDownloads(_ album: Album) -> Bool {
        guard albumStillInStorage(album) else {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't remove downloads"),
                                    String(localized: "The album is no longer in the current storage."))
            return false
        }
        let songs = songs(in: .album(album.id))
        let kept = songs.filter(\.isKept).map(\.id)   // what saved itself stays, Account → iPhone Storage clears it
        guard !kept.isEmpty else { return false }
        removeFromPhone(kept)
        ToastCenter.shared.show(.done, String(localized: "Downloads removed"), album.title)
        return true
    }

    func hide(_ artist: Artist) {
        let songs = songs(in: .artist(artist.id))
        removeFromPhone(songs.filter(\.isDownloaded).map(\.id))
        PlayerController.shared.dropFromQueue(Set(songs.map(\.id)))
        db.run("INSERT OR REPLACE INTO hidden VALUES('artist', ?, ?)", [String(artist.id), artist.name])
        reloadAfterHiding()
    }

    func unhide(_ item: HiddenItem) {
        db.run("DELETE FROM hidden WHERE kind = ? AND key = ?", [item.kind, item.key])
        reloadAfterHiding()
    }

    private func reloadAfterHiding() {
        reloadHidden()
        reloadLibrary()
    }

    /// For good: the album's card and songs are deleted from the storage, for every device. Songs that also sit in a
    /// playlist topic are other messages there, so playlists keep them. A second tap while the delete is running is
    /// ignored; the card and its downloads stay until Telegram confirms the delete.
    func deleteFromTelegram(_ album: Album) async -> Bool {
        guard albumStillInStorage(album) else {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't delete"),
                                    String(localized: "The album is no longer in the current storage."))
            return false
        }
        guard !RequestStore.shared.isActive(album: album.itunesId) else {
            ToastCenter.shared.show(.failed, String(localized: "The request is still in progress"),
                                    String(localized: "Hiding and deleting are available after it finishes."))
            return false
        }
        let chat = album.chatId
        let key = "\(chat):\(album.id)"
        guard deletingAlbums.insert(key).inserted else { return false }
        defer { deletingAlbums.remove(key) }
        var messages: [Int64] = [], songIds: [String] = []
        db.query("SELECT card_message_id FROM albums WHERE chat_id = ? AND key = ?", [chat, album.id]) { row in messages.append(row.int64(0)) }
        db.query("SELECT id, message_id FROM songs WHERE chat_id = ? AND album_key = ?", [chat, album.id]) { row in
            songIds.append(row.string(0) ?? "")
            messages.append(row.int64(1))
        }
        do {
            try await TGApi.deleteMessages(chatId: chat, ids: messages.filter { $0 != 0 })
        } catch {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't delete"), TelegramService.friendly(error))
            return false
        }
        PlayerController.shared.dropFromQueue(Set(songIds))
        removeSongs(songIds)
        db.run("DELETE FROM albums WHERE chat_id = ? AND key = ?", [chat, album.id])
        reloadLibrary()
        reloadPlaylists()
        ToastCenter.shared.show(.done, String(localized: "Album deleted from Telegram"), album.title)
        return true
    }

    /// For good: the artist's topic with everything in it, under the same conditions as an album.
    func deleteFromTelegram(_ artist: Artist, requests: RequestStore? = nil) async -> Bool {
        let chat = syncedChatId, requests = requests ?? .shared
        var inStorage = false
        db.query("SELECT 1 FROM artists WHERE chat_id = ? AND topic_id = ? AND name = ?", [chat, artist.id, artist.name]) { _ in inStorage = true }
        guard inStorage else {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't delete"),
                                    String(localized: "It is no longer in the current storage."))
            return false
        }
        guard !requests.isActive(artist: artist.name), !albums(of: artist.id).contains(where: { requests.isActive(album: $0.itunesId) }) else {
            ToastCenter.shared.show(.failed, String(localized: "The request is still in progress"),
                                    String(localized: "Hiding and deleting are available after it finishes."))
            return false
        }
        guard deletingArtists.insert(artist.id).inserted else { return false }
        defer { deletingArtists.remove(artist.id) }
        do {
            try await TGApi.deleteTopic(chatId: chat, topicId: artist.id)
        } catch {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't delete"), TelegramService.friendly(error))
            return false
        }
        var songIds: [String] = []
        db.query("SELECT id FROM songs WHERE chat_id = ? AND topic_id = ?", [chat, artist.id]) { row in songIds.append(row.string(0) ?? "") }
        PlayerController.shared.dropFromQueue(Set(songIds))
        removeSongs(songIds)
        db.run("DELETE FROM albums WHERE chat_id = ? AND topic_id = ?", [chat, artist.id])
        db.run("DELETE FROM artists WHERE chat_id = ? AND topic_id = ?", [chat, artist.id])
        reloadLibrary()
        reloadPlaylists()
        return true
    }
}

// MARK: Lookups

/// What the pages look songs up by, built once per read of the library and off the main thread,
/// so a page never scans or sorts every song while it draws. Positions are indexes into `songs`.
struct LibraryIndex {
    var positions: [String: Int] = [:]      // song id
    var byAlbum: [String: [Int]] = [:]      // track order
    var byArtist: [Int64: [Int]] = [:]      // albums newest first (the order of their cards), each in track order, then Singles
    var newest: [Int64: Double] = [:]       // when an artist's last song was added
    var byTrackUid: [String: Int] = [:]     // the newest song with this #tr_ id
    var search: Search?                     // nil only for the first frame at launch

    struct Search {
        let byTitle: [Int]
        let byArtist: [Int]
        let text: [String]                  // "title artist album", lowercased, as LibraryStore.filter reads it
        let titleKeys: [String: [Int]]      // CatalogMatch.key(title), newest first

        init(_ songs: [Song]) {
            byTitle = songs.indices.sorted { LibraryStore.titleOrder(songs[$0], songs[$1]) }
            byArtist = songs.indices.sorted { LibraryStore.artistOrder(songs[$0], songs[$1]) }
            text = songs.map { "\($0.title) \($0.artist) \($0.album)".lowercased() }
            var keys: [String: [Int]] = [:]
            for (position, song) in songs.enumerated() { keys[CatalogMatch.key(song.title), default: []].append(position) }
            titleKeys = keys
        }
    }

    /// Artists, albums and songs of the storage chat as the library shows them (hidden ones left out), with their lookups.
    static func read(_ db: SQLiteDB, chat: Int64, search: Bool) -> (artists: [Artist], albums: [Album], songs: [Song], index: LibraryIndex) {
        var hiddenTopics = Set<Int64>(), hiddenAlbums = Set<String>()
        db.query("SELECT kind, key FROM hidden") { row in
            let key = row.string(1) ?? ""
            switch row.string(0) {
            case "artist": if let topic = Int64(key) { hiddenTopics.insert(topic) }
            case "album": hiddenAlbums.insert(key)
            default: break
            }
        }
        var artists: [Artist] = []
        db.query("SELECT topic_id, name FROM artists WHERE chat_id = ? ORDER BY name COLLATE NOCASE", [chat]) { row in
            let id = row.int64(0)
            if !hiddenTopics.contains(id) { artists.append(Artist(id: id, name: row.string(1) ?? "")) }
        }
        var albums: [Album] = []
        db.query("SELECT key, title, year, kind, topic_id, cover_file, itunes_id, liked, hot, chat_id FROM albums WHERE chat_id = ? ORDER BY card_message_id DESC", [chat]) { row in
            let album = Album(id: row.string(0) ?? "", title: row.string(1) ?? "", year: row.isNull(2) ? nil : row.int(2),
                              kind: row.string(3) ?? "album", topicId: row.int64(4), coverFile: row.string(5),
                              itunesId: row.isNull(6) ? nil : row.int64(6), liked: row.bool(7),
                              hot: Set((row.string(8) ?? "").split(separator: ",").compactMap { Int($0) }),
                              chatId: row.int64(9))
            if !hiddenAlbums.contains(album.id) && !hiddenTopics.contains(album.topicId) { albums.append(album) }
        }
        var songs: [Song] = []
        // A song of an album takes the album's title and cover from its card.
        db.query("""
        SELECT s.id, s.chat_id, s.message_id, s.title, s.artist, COALESCE(a.title, s.album), s.duration, s.file_name, s.mime,
               s.size, s.date, s.added_at, s.artwork_url, s.artwork_checked, s.liked, s.liked_at, s.local_file,
               s.topic_id, s.album_key, s.track_no, a.cover_file, s.track_uid, s.thumb_remote, tc.url, ta.album, s.auto_saved
        FROM songs s LEFT JOIN albums a ON a.chat_id = s.chat_id AND a.key = s.album_key
        LEFT JOIN track_covers tc ON tc.uid = s.track_uid
        LEFT JOIN track_albums ta ON ta.uid = s.track_uid
        ORDER BY s.added_at DESC, s.message_id DESC
        """) { row in
            let topic = row.int64(17), albumKey = row.string(18)
            if hiddenTopics.contains(topic) || albumKey.map(hiddenAlbums.contains) == true { return }
            let cover = row.string(20).map { LibraryStore.coversFolder.appendingPathComponent($0).absoluteString }
            songs.append(Song(
                id: row.string(0) ?? "", chatId: row.int64(1), messageId: row.int64(2),
                title: row.string(3) ?? "", artist: row.string(4) ?? "", album: row.string(5) ?? "",
                duration: row.int(6), fileName: row.string(7) ?? "", mime: row.string(8) ?? "",
                size: row.int64(9), date: row.int(10), addedAt: row.double(11),
                // The album card's cover, else the big cover the helper found for this very recording (links.json),
                // else Telegram's thumbnail of the audio (320 px). Never a lookup by the song's name: another edition.
                artworkURL: cover ?? row.string(23) ?? row.string(22).map { ImageCache.telegramThumb + $0 },
                liked: row.bool(14), likedAt: row.double(15), localFile: row.string(16),
                autoSaved: row.bool(25), topicId: topic, albumKey: albumKey, trackNo: row.int(19), trackUid: row.string(21),
                recordedOn: row.string(24)))
        }

        var index = LibraryIndex()
        for (position, song) in songs.enumerated() {
            index.positions[song.id] = position
            if let key = song.albumKey { index.byAlbum[key, default: []].append(position) }
            index.byArtist[song.topicId, default: []].append(position)
            if index.newest[song.topicId] == nil { index.newest[song.topicId] = song.addedAt }   // the newest come first
            if let uid = song.trackUid, index.byTrackUid[uid] == nil { index.byTrackUid[uid] = position }
        }
        let trackOrder = { (a: Int, b: Int) in LibraryStore.trackOrder(songs[a], songs[b]) }
        for key in index.byAlbum.keys { index.byAlbum[key]?.sort(by: trackOrder) }
        let albumOrder = Dictionary(albums.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        for topic in index.byArtist.keys {
            index.byArtist[topic]?.sort { a, b in
                let ra = songs[a].albumKey.flatMap { albumOrder[$0] } ?? Int.max
                let rb = songs[b].albumKey.flatMap { albumOrder[$0] } ?? Int.max
                return ra == rb ? trackOrder(a, b) : ra < rb
            }
        }
        if search { index.search = Search(songs) }
        return (artists, albums, songs, index)
    }
}
