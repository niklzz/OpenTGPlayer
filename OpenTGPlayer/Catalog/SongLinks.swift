import SwiftUI

// Samples: a catalog song's 30-second preview plays through the one player, like any song, marked СЭМПЛ.
// Links: from any song to its album and artist (docs/mockups/samples-and-links.html, decisions/018).

extension Song {
    /// A catalog song's preview as a song of the player; there's no Telegram message behind it.
    init(sample track: Catalog.Track) {
        self.init(id: "sample:\(track.id)", chatId: 0, messageId: 0, title: track.title, artist: track.artist, album: track.album,
                  duration: 30, fileName: "", mime: "audio/mp4", size: 0, date: 0, addedAt: 0, artworkURL: track.artwork,
                  liked: false, likedAt: 0, localFile: nil, sample: track)
    }
}

extension RequestStore {
    /// ♡ on a sample: ask your server for that song. A Deezer song (negative id) is found in iTunes first.
    func request(sample track: Catalog.Track) {
        guard track.id < 0 else { return request(track: track) }
        Task {
            guard let match = await Catalog.itunesTrack(title: track.title, artist: track.artist, duration: track.duration) else {
                ToastCenter.shared.show(.failed, String(localized: "Not found in the catalog"), "\(track.title) · \(track.artist)")
                return
            }
            request(track: match)
        }
    }
}

/// The yellow mark beside a sample's title.
struct SampleTag: View {
    var body: some View {
        Text("SAMPLE")
            .font(.system(size: 9.5, weight: .heavy))
            .tracking(0.5)
            .foregroundColor(.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color(red: 1, green: 0.82, blue: 0.37)))
            .fixedSize()
    }
}

/// Where "Go to Album" / "Go to Artist" lands.
enum SongLink: Identifiable, Hashable {
    case album(Catalog.Album)        // always whole: the catalog's tracklist, yours marked
    case libraryAlbum(String)        // a card the catalog doesn't know
    case artist(Int64)               // an artist topic of the storage
    case catalogArtist(String)       // no topic: the catalog's page, to request from

    var id: String {
        switch self {
        case .album(let album): return "a\(album.id)"
        case .libraryAlbum(let key): return "l\(key)"
        case .artist(let topic): return "t\(topic)"
        case .catalogArtist(let name): return "c\(name)"
        }
    }
}

/// Opens song links from lists: MainView shows `target` in a sheet. The player has its own sheet (it is a cover
/// itself). ponytail: a sheet, not a push into the tab's stack; push needs a path per tab.
@MainActor
final class SongLinks: ObservableObject {
    static let shared = SongLinks()
    @Published var target: SongLink?

    enum Kind { case album, artist }

    /// Finds where the song belongs, then `open`s it; a toast when the catalog doesn't have its album.
    static func go(_ kind: Kind, from song: Song, open: ((SongLink) -> Void)? = nil) {
        let open = open ?? { shared.target = $0 }
        if kind == .artist { return open(artist(of: song)) }
        Task {
            if let link = await album(of: song) {
                open(link)
            } else {
                ToastCenter.shared.show(.failed, String(localized: "Album not found in the catalog"), "\(song.title) · \(song.displayArtist)")
            }
        }
    }

    /// The song's card; else its iTunes id through our track id (links.json); else the catalog searched by artist + title.
    static func album(of song: Song) async -> SongLink? {
        let library = LibraryStore.shared
        if let sample = song.sample, sample.albumId > 0 {
            return (try? await Catalog.album(sample.albumId)).map { .album($0.0) }
        }
        if let key = song.albumKey, let mine = library.album(key) {
            if let itunes = mine.itunesId, let (album, _) = try? await Catalog.album(itunes) { return .album(album) }
            return .libraryAlbum(key)
        }
        if let uid = song.trackUid, let itunes = library.itunesUids.first(where: { $0.value == uid })?.key,
           let collection = (try? await Catalog.query(["id": String(itunes)], path: "lookup"))?.first?.int64("collectionId"),
           collection != 0, let (album, _) = try? await Catalog.album(collection) {
            return .album(album)
        }
        let duration = song.sample?.duration ?? song.duration
        guard let match = await Catalog.itunesTrack(title: song.title, artist: song.artist, duration: duration),
              let (album, _) = try? await Catalog.album(match.albumId) else { return nil }
        return .album(album)
    }

    /// Opens a catalog album by its iTunes id (a finished request leads here): the saved tracklist when
    /// the catalog can't be reached.
    @MainActor static func openAlbum(id: Int64) async {
        do {
            let (album, _, _) = try await Catalog.albumForViewing(id)
            shared.target = .album(album)
        } catch {
            ToastCenter.shared.show(.failed, String(localized: "Couldn't open the album"), TelegramService.friendly(error))
        }
    }

    /// The song's artist topic, else a topic with that name, else the catalog's page.
    static func artist(of song: Song) -> SongLink {
        let library = LibraryStore.shared
        if song.sample == nil, let artist = library.artist(song.topicId) { return .artist(artist.id) }
        let key = CatalogMatch.key(song.artist)
        if let artist = library.artists.first(where: { CatalogMatch.key($0.name) == key }) { return .artist(artist.id) }
        return .catalogArtist(song.artist)
    }
}

struct SongLinkView: View {
    let link: SongLink

    var body: some View {
        NavigationStack {
            switch link {
            case .album(let album): CatalogAlbumView(album: album)
            case .libraryAlbum(let key):
                if let album = LibraryStore.shared.album(key) { AlbumRouteView(album: album) }
                else { CollectionDetailView(collection: .album(key)) }
            case .artist(let topic): ArtistView(topicId: topic)
            case .catalogArtist(let name): CatalogArtistView(name: name)
            }
        }
    }
}
