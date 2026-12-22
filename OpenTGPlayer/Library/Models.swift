import Foundation

struct Song: Identifiable, Hashable {
    let id: String
    let chatId: Int64
    let messageId: Int64
    var title: String
    var artist: String
    var album: String
    var duration: Int
    var fileName: String
    var mime: String
    var size: Int64
    var date: Int
    var addedAt: Double
    var artworkURL: String?
    var liked: Bool
    var likedAt: Double
    var localFile: String?
    var autoSaved = false        // the file is here because you heard the song to its end: it may go by itself
    // In a storage forum: the artist's topic, the album (nil: the artist's Singles), track number (0: none).
    var topicId: Int64 = 0
    var albumKey: String? = nil
    var trackNo: Int = 0
    var trackUid: String? = nil   // our id of the recording (#tr_), from the caption
    var recordedOn: String? = nil // the album this recording is from (links.json "a"): known for playlist songs too, not shown
    var sample: Catalog.Track? = nil   // a catalog song's 30-second preview (Song(sample:)), not a Telegram message

    var isSample: Bool { sample != nil }

    static func makeId(chatId: Int64, messageId: Int64) -> String { "\(chatId)_\(messageId)" }

    var displayArtist: String { artist.isEmpty ? "Unknown Artist" : artist }

    /// On this iPhone, downloaded or saved by itself: plays without a connection.
    var isDownloaded: Bool { localFile != nil }

    /// Downloaded by you: never removed by itself. What the "iPhone n/m" counters and the download buttons go by.
    var isKept: Bool { localFile != nil && !autoSaved }

    /// The file extension the audio is in.
    var fileExtension: String {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if !ext.isEmpty { return ext }
        switch mime.lowercased() {
        case "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/aac": return "m4a"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return "mp3"
        }
    }
}

struct Playlist: Identifiable, Hashable {
    let id: Int64
    var name: String
    var songIds: [String]
    var createdAt: Double
}

struct SyncedChat: Identifiable, Hashable {
    let id: Int64
    var title: String
    var lastSync: Double
}

/// An artist: a topic of the storage forum.
struct Artist: Identifiable, Hashable {
    let id: Int64        // forum topic id
    var name: String
}

/// An album: a #tmalbum card in an artist's topic.
struct Album: Identifiable, Hashable {
    let id: String       // ForumFormat.Card.key
    var title: String
    var year: Int?
    var kind: String
    var topicId: Int64
    var coverFile: String?   // in LibraryStore.coversFolder
    var itunesId: Int64? = nil
    var liked = false        // your ❤️ on the album's card in the storage
    var hot: Set<Int> = []   // track numbers marked popular (⚡ on the album page)
    var chatId: Int64 = 0    // the storage chat the card lives in (confirmations bind to it)

    var coverURL: String? {
        coverFile.map { LibraryStore.coversFolder.appendingPathComponent($0).absoluteString }
    }
}

enum SongCollection: Hashable {
    case all
    case telegram
    case liked
    case downloaded
    case playlist(Int64)
    case album(String)
    case artist(Int64)

    /// How the listening history names a collection ("album:tm_a1", "playlist:3", "liked", "artist:2");
    /// the lists of everything (all, downloaded) aren't collections you come back to.
    var historyKey: String? {
        switch self {
        case .liked: return "liked"
        case .playlist(let id): return "playlist:\(id)"
        case .album(let key): return "album:\(key)"
        case .artist(let id): return "artist:\(id)"
        case .all, .telegram, .downloaded: return nil
        }
    }

    init?(historyKey key: String) {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first, parts.count > 1 ? parts[1] : nil) {
        case ("liked", nil): self = .liked
        case ("album", let value?): self = .album(value)
        case ("playlist", let value?): guard let id = Int64(value) else { return nil }; self = .playlist(id)
        case ("artist", let value?): guard let id = Int64(value) else { return nil }; self = .artist(id)
        default: return nil
        }
    }
}

/// What you came back to (newest first) and what you play most, as collections, for this storage only.
struct ListeningSummary: Equatable {
    var recent: [SongCollection] = []
    var frequent: [SongCollection] = []
}

enum SongSort: String, CaseIterable, Identifiable {
    case recent = "Recently Added"
    case title = "Title"
    case artist = "Artist"
    var id: String { rawValue }
}

/// How much room the songs heard to their end may take (docs/mockups/auto-cache.html): the stops of the slider.
enum AutoSaveLimit: Int, CaseIterable {
    case off, gb1, gb2, gb5, gb10, unlimited

    static let key = "autoSaveLimit"
    static let standard = AutoSaveLimit.gb2
    static var current: AutoSaveLimit {
        (UserDefaults.standard.object(forKey: key) as? Int).flatMap(AutoSaveLimit.init) ?? standard
    }

    var bytes: Int64 {
        switch self {
        case .off: return 0
        case .gb1: return 1_000_000_000   // decimal, as Format.bytes and iOS Settings count
        case .gb2: return 2_000_000_000
        case .gb5: return 5_000_000_000
        case .gb10: return 10_000_000_000
        case .unlimited: return .max
        }
    }
}

/// What the songs on this iPhone take, downloaded and saved by themselves apart.
struct PhoneUse: Equatable {
    var kept = 0, keptBytes: Int64 = 0
    var auto = 0, autoBytes: Int64 = 0

    init(_ songs: [Song] = []) {
        for song in songs where song.isDownloaded {
            if song.autoSaved { auto += 1; autoBytes += song.size } else { kept += 1; keptBytes += song.size }
        }
    }
}

/// How many tracks a release has and how many of them are in Telegram and downloaded on this iPhone (`Song.isKept`).
/// `total` is 0 when the release size isn't known: counts then show without a denominator.
struct AlbumCounts: Equatable, Hashable {
    var total: Int
    var inTG: Int
    var onPhone: Int

    /// "8 of 13", or "8" when the release size is unknown.
    func text(_ value: Int) -> String {
        total > 0 ? "\(value)/\(total)" : "\(value)"   // 1/16, as in the mockups: short enough for one row
    }

    /// The button of an order that failed says what it will do (docs/mockups/album-get-missing.html): the server gets
    /// only what is missing. "Get 11" when some came, "Add 13" as for a new album when none did.
    var retryTitle: String {
        let missing = max(total - inTG, 0)
        if inTG > 0 { return missing > 0 ? String(localized: "Get \(missing)") : String(localized: "Get Missing") }
        return missing > 0 ? String(localized: "Add \(missing)") : String(localized: "Add to TG")
    }

    /// The line under it: what the warning signs in the list mean.
    var failedNote: String {
        if inTG == 0 { return String(localized: "The album didn't download last time") }
        return total > inTG ? String(localized: "\(total - inTG) songs didn't download") : String(localized: "Some songs didn't download")
    }
}
