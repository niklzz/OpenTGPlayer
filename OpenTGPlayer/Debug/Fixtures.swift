#if DEBUG
import SwiftUI

/// A small library with the awkward cases in it (long names, Cyrillic, no artist, no length, over an hour),
/// for SwiftUI previews and snapshot tests. It lives in its own SQLite file and is read by the real LibraryStore.
@MainActor
enum Fixtures {
    static let chat: Int64 = -1001
    static func id(_ message: Int64) -> String { Song.makeId(chatId: chat, messageId: message) }

    static let longTitle = "A Song With An Extraordinarily Long Title That Will Not Fit (Live at the Very Long Venue Name) [Remastered 2026]"
    static let longArtist = "The Very Long Artist Name That Never Ends Philharmonic Orchestra"

    /// A fresh store over a new database: the full library, or nothing at all (a new user).
    static func library(empty: Bool = false) -> LibraryStore {
        LibraryStore(path: database(empty: empty), readAllNow: true)
    }

    /// The full library with two songs on the phone that saved themselves, next to the three downloaded ones.
    static func autoSavedLibrary() -> LibraryStore {
        let path = database()
        SQLiteDB(path: path).run("UPDATE songs SET local_file = message_id || '.m4a', auto_saved = 1, last_heard = message_id WHERE message_id IN (101, 201)")
        return LibraryStore(path: path, readAllNow: true)
    }

    /// A new database file with the library's schema, filled unless `empty`; tests may add rows before reading it.
    static func database(empty: Bool = false) -> String {
        let path = NSTemporaryDirectory() + "fixture-\(UUID().uuidString).sqlite"
        _ = LibraryStore(path: path)   // creates the schema
        if !empty { fill(SQLiteDB(path: path)) }
        return path
    }

    /// Covers are files, read off the main thread: load them into memory so the first frame has them.
    static func warmCovers(_ library: LibraryStore) async {
        for url in Set(library.songs.compactMap(\.artworkURL) + library.albums.compactMap(\.coverURL)) {
            _ = await ImageCache.shared.load(url)
            _ = await ImageCache.shared.load(ArtworkService.small(url))
            _ = await ImageCache.shared.tint(url)   // pages coloured from the cover
        }
    }

    /// Linkin Park's "Numb" playing, for the mini player and Now Playing; `long`: the song whose names don't fit.
    static func stagePlayer(_ library: LibraryStore, long: Bool = false, playing: Bool = true) {
        let playlist = library.playlists.first
        let songs = library.songs(in: .playlist(playlist?.id ?? 0))
        let start = songs.firstIndex { $0.title == (long ? longTitle : "Numb") } ?? 0
        PlayerController.shared.stage(songs, at: start, playing: playing, time: 61, from: playlist?.name)
    }

    /// Home's listening history: Road Trip last, Meteora most (three full listens), then Группа крови and Liked Songs.
    private static func fillListens(_ db: SQLiteDB) {
        let listens: [(String, Int64, Double)] = [
            ("liked", 102, 1_765_000_100), ("album:tm_a2", 201, 1_765_000_200),
            ("album:tm_a1", 101, 1_765_000_300), ("album:tm_a1", 103, 1_765_000_400), ("album:tm_a1", 104, 1_765_000_500),
            ("playlist:1", 104, 1_765_000_600), ("playlist:1", 201, 1_765_000_700),
        ]
        for (collection, message, at) in listens {
            db.run("INSERT INTO listens(chat_id, song_id, collection, at) VALUES(?, ?, ?, ?)", [chat, id(message), collection, at])
        }
    }

    /// Examples for the Recommended shelf (no source exists yet; the reasons are made up for the layout).
    static let recommendations: [HomeRecommendation] = [
        HomeRecommendation(album: .init(id: 528_437_514, title: "Living Things", artist: "Linkin Park", artistId: 1, year: 2012,
                                        count: 12, artwork: nil, link: nil),
                           reason: "More from Linkin Park", tint: Color(red: 0.49, green: 0.56, blue: 0.67)),
        HomeRecommendation(album: .init(id: 1_109_714_933, title: "In Rainbows", artist: "Radiohead", artistId: 2, year: 2007,
                                        count: 10, artwork: nil, link: nil),
                           reason: "If you like Группа крови", tint: Color(red: 0.93, green: 0.39, blue: 0.20)),
        HomeRecommendation(album: .init(id: 1_440_765_580, title: "Mezzanine", artist: "Massive Attack", artistId: 3, year: 1998,
                                        count: 11, artwork: nil, link: nil),
                           reason: "In the spirit of your evenings", tint: Color(red: 0.69, green: 0.15, blue: 0.30)),
        HomeRecommendation(album: .init(id: 617_154_241, title: "Random Access Memories", artist: "Daft Punk", artistId: 4, year: 2013,
                                        count: 13, artwork: nil, link: nil),
                           reason: "After Meteora", tint: Color(red: 0.86, green: 0.29, blue: 0.16)),
    ]

    /// Popular Now, pinned: what the chart would say.
    static let charts: [Catalog.Album] = [
        .init(id: 9_001, title: "Chart Album One", artist: "Some Band", artistId: 0, year: 2026, count: 10, artwork: nil, link: nil),
        .init(id: 9_002, title: "Альбом с длинным названием из чарта", artist: "Группа", artistId: 0, year: 2026, count: 12,
              artwork: nil, link: nil),
        .init(id: 9_003, title: "Third", artist: "Someone Else", artistId: 0, year: 2025, count: 8, artwork: nil, link: nil),
    ]

    /// A catalog song you don't have, with a preview.
    static let sampleTrack = Catalog.Track(id: 7_001, albumId: 7_000, title: "In the End", artist: "Linkin Park",
                                           album: "Hybrid Theory", number: 8, disc: 1, duration: 216,
                                           preview: URL(string: "https://example.invalid/in-the-end.m4a"), artwork: nil,
                                           link: nil, year: 2000, sequence: 8)

    /// The sample over Road Trip: Numb at 1:01 waits to come back.
    static func stageSample(_ library: LibraryStore) {
        stagePlayer(library)
        PlayerController.shared.playSample(sampleTrack)
    }

    private static func fill(_ db: SQLiteDB) {
        db.run("INSERT INTO chats(chat_id, title, last_sync) VALUES(?, 'Music', 0)", [chat])
        let artists: [(Int64, String)] = [(1, "Linkin Park"), (2, "Кино"), (3, longArtist)]
        for (topic, name) in artists {
            db.run("INSERT INTO artists(chat_id, topic_id, name) VALUES(?, ?, ?)", [chat, topic, name])
        }
        // key, title, year, topic, card message, cover colours (nil: no cover), popular tracks
        let albums: [(String, String, Int, Int64, Int64, (UInt32, UInt32)?, String)] = [
            ("tm_a1", "Meteora", 2003, 1, 100, (0x3A4A5C, 0xC9A66B), "4"),
            ("tm_a2", "Группа крови", 1988, 2, 200, (0x7A1E1E, 0x1C1C1C), "1,3"),
            ("tm_a3", "An Album Whose Title Goes On and On Until Something Gives", 2026, 3, 300, nil, ""),
        ]
        for (key, title, year, topic, card, colours, hot) in albums {
            let cover = colours.flatMap { coverFile(key, $0.0, $0.1) }
            db.run("""
            INSERT INTO albums(chat_id, key, title, year, kind, topic_id, card_message_id, cover_file, hot)
            VALUES(?, ?, ?, ?, 'album', ?, ?, ?, ?)
            """, [chat, key, title, year, topic, card, cover, hot])
        }
        // message, title, artist, album key, track no, seconds, liked, downloaded
        let songs: [(Int64, String, String, String?, Int, Int, Bool, Bool)] = [
            (101, "Foreword", "Linkin Park", "tm_a1", 1, 13, false, false),
            (102, "Don't Stay", "Linkin Park", "tm_a1", 2, 187, true, false),
            (103, "Somewhere I Belong", "Linkin Park", "tm_a1", 3, 213, false, true),
            (104, "Numb", "Linkin Park", "tm_a1", 13, 185, true, true),
            (201, "Группа крови", "Кино", "tm_a2", 1, 286, true, false),
            (202, "Закрой за мной дверь, я ухожу", "Кино", "tm_a2", 2, 258, false, false),
            (203, "Звезда по имени Солнце", "Кино", "tm_a2", 3, 225, false, true),
            (301, longTitle, longArtist, "tm_a3", 1, 3725, true, false),
            (401, "Track 07", "", nil, 0, 0, false, false),
        ]
        for (offset, song) in songs.enumerated() {
            let (message, title, artist, album, trackNo, seconds, liked, downloaded) = song
            let topic: Int64 = album == nil ? 0 : message / 100
            db.run("""
            INSERT INTO songs(id, chat_id, message_id, title, artist, album, duration, file_name, mime, size, date, added_at,
                liked, liked_at, local_file, topic_id, album_key, track_no, track_uid)
            VALUES(?, ?, ?, ?, ?, '', ?, ?, 'audio/mp4', 8000000, 1765000000, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [id(message), chat, message, title, artist, seconds, "\(message).m4a", Double(1_765_000_000 + offset * 60),
                  liked, liked ? Double(1_765_000_000 + offset) : 0, downloaded ? "\(message).m4a" : nil,
                  topic, album, trackNo, "tr_\(message)"])
        }
        let playlists: [(String, [Int64])] = [
            ("Road Trip 🚗", [104, 201, 301, 401]),
            ("Плейлист с очень длинным названием, который не помещается в одну строку", [202, 203]),
        ]
        for (offset, (name, members)) in playlists.enumerated() {
            db.run("INSERT INTO playlists(name, created_at) VALUES(?, ?)", [name, Double(1_765_000_000 - offset)])   // newest first: Road Trip is playlists[0]
            let playlist = db.lastInsertId
            for (position, message) in members.enumerated() {
                db.run("INSERT INTO playlist_songs(playlist_id, song_id, position) VALUES(?, ?, ?)", [playlist, id(message), position])
            }
        }
        fillListens(db)
    }

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// A two-colour square cover in LibraryStore.coversFolder; returns its file name.
    private static func coverFile(_ key: String, _ top: UInt32, _ bottom: UInt32) -> String? {
        let name = "fixture-\(key).png"
        let url = LibraryStore.coversFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return name }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300), format: format).image { context in
            hex(top).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
            hex(bottom).setFill()
            context.fill(CGRect(x: 0, y: 180, width: 300, height: 120))
        }
        guard let data = image.pngData(), (try? data.write(to: url)) != nil else { return nil }
        return name
    }
}
extension View {
    /// What every screen finds in its environment, from a fixture library.
    func fixtureEnvironment(_ library: LibraryStore) -> some View {
        environmentObject(library)
            .environmentObject(PlayerController.shared)
            .environmentObject(TelegramService.shared)
            .tint(.accent)
    }
}
#endif
