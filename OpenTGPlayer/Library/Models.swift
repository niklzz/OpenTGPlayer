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
    // In a storage forum: the artist's topic, the album (nil: the artist's Singles), track number (0: none).
    var topicId: Int64 = 0
    var albumKey: String? = nil
    var trackNo: Int = 0
    var trackUid: String? = nil   // our id of the recording (#tr_), from the caption
    var sample: Catalog.Track? = nil   // a catalog song's 30-second preview (Song(sample:)), not a Telegram message

    var isSample: Bool { sample != nil }

    static func makeId(chatId: Int64, messageId: Int64) -> String { "\(chatId)_\(messageId)" }

    var displayArtist: String { artist.isEmpty ? "Unknown Artist" : artist }

    var isDownloaded: Bool { localFile != nil }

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
}

enum SongSort: String, CaseIterable, Identifiable {
    case recent = "Recently Added"
    case title = "Title"
    case artist = "Artist"
    var id: String { rawValue }
}
