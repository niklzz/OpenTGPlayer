import Foundation

/// The open catalog the app searches: Apple's iTunes Search API (no key). Only metadata and the
/// 30-second previews Apple offers for promotion — streamed, never stored (docs/catalog-search.md).
enum Catalog {
    struct Track: Identifiable, Hashable {
        let id: Int64          // trackId
        let albumId: Int64     // collectionId
        let title: String
        let artist: String
        let album: String
        let number: Int
        let disc: Int
        let duration: Int
        let preview: URL?
        let artwork: String?
        let link: URL?
        let year: Int?
        var sequence: Int? = nil   // place in its album counted straight through the discs (how the server numbers)
    }

    struct Album: Identifiable, Hashable {
        let id: Int64          // collectionId
        let title: String
        let artist: String
        let artistId: Int64
        let year: Int?
        let count: Int
        let artwork: String?
        let link: URL?

        /// iTunes names singles and EPs "Name - Single" / "Name - EP".
        var kind: String {
            if title.hasSuffix(" - Single") { return "single" }
            if title.hasSuffix(" - EP") { return "ep" }
            return "album"
        }

        var shortTitle: String {
            for suffix in [" - Single", " - EP"] where title.hasSuffix(suffix) { return String(title.dropLast(suffix.count)) }
            return title
        }
    }

    struct Artist: Identifiable, Hashable {
        let id: Int64
        let name: String
    }

    struct Results {
        var songs: [Track] = []
        var albums: [Album] = []
        var artists: [Artist] = []
    }

    // MARK: Requests

    static func search(_ term: String) async throws -> Results {
        async let songs = query(["term": term, "entity": "song", "limit": "25"])
        async let albums = query(["term": term, "entity": "album", "limit": "25"])
        async let artists = query(["term": term, "entity": "musicArtist", "limit": "8"])
        let (s, a, r) = try await (songs, albums, artists)
        return Results(songs: s.compactMap(track), albums: deduplicated(a.compactMap(album)), artists: r.compactMap(artist))
    }

    /// The catalog artist a storage topic is about: same name, else the first the catalog offers.
    static func findArtist(named name: String) async -> Artist? {
        guard let found = try? await query(["term": name, "entity": "musicArtist", "limit": "5"]).compactMap(artist) else { return nil }
        return found.first { CatalogMatch.key($0.name) == CatalogMatch.key(name) } ?? found.first
    }

    /// One entry per album: iTunes often lists an explicit and a clean edition side by side.
    private static func deduplicated(_ albums: [Album]) -> [Album] {
        var seen = Set<String>()
        return albums.filter { seen.insert("\(CatalogMatch.key($0.title))|\($0.artistId)").inserted }
    }

    /// The album and its songs in order, numbered straight through the discs.
    static func album(_ id: Int64) async throws -> (Album, [Track]) {
        var rows = try await lookup(id: id, entity: "song")
        if rows.isEmpty, region != "us" {
            rows = try await query(["id": String(id), "entity": "song", "limit": "200", "country": region], path: "lookup")
        }
        guard let head = rows.first(where: { $0.string("wrapperType") == "collection" }).flatMap(album) else {
            throw URLError(.resourceUnavailable)
        }
        var tracks = rows.filter { $0.string("wrapperType") == "track" }.compactMap(track)
            .sorted { ($0.disc, $0.number) < ($1.disc, $1.number) }
        for index in tracks.indices { tracks[index].sequence = index + 1 }
        return (head, tracks)
    }

    /// Albums most played in this country's Apple Music right now (Apple's free RSS feed), for Home and Search.
    static func charts(limit: Int = 25) async -> [Album] {
        for country in [region, "us"] {
            guard let url = URL(string: "https://rss.marketingtools.apple.com/api/v2/\(country)/music/most-played/\(limit)/albums.json"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let rows = JSON.object(data)?.object("feed")?.objects("results"), !rows.isEmpty else { continue }
            return rows.compactMap { row in
                guard let id = Int64(row.string("id")) else { return nil }
                let art = row.string("artworkUrl100")
                return Album(id: id, title: row.string("name"), artist: row.string("artistName"), artistId: Int64(row.string("artistId")) ?? 0,
                             year: Int(row.string("releaseDate").prefix(4)), count: 0,
                             artwork: art.isEmpty ? nil : art.replacingOccurrences(of: "100x100bb", with: "600x600bb"),
                             link: URL(string: row.string("url")))
            }
        }
        return []
    }

    /// The phone's App Store country, for the chart and for albums only sold there.
    static var region: String { (Locale.current.region?.identifier ?? "us").lowercased() }

    static func artistAlbums(_ id: Int64) async throws -> [Album] {
        deduplicated(try await lookup(id: id, entity: "album", limit: 200).compactMap(album)
            .sorted { ($0.year ?? 0) > ($1.year ?? 0) })
    }

    static func lookup(id: Int64, entity: String, limit: Int = 200) async throws -> [TDObject] {
        try await query(["id": String(id), "entity": entity, "limit": String(limit)], path: "lookup")
    }

    private static let cache = NSCache<NSString, NSArray>()

    static func query(_ parameters: [String: String], path: String = "search") async throws -> [TDObject] {
        var components = URLComponents(string: "https://itunes.apple.com/\(path)")!
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let url = components.url!
        if let kept = cache.object(forKey: url.absoluteString as NSString) as? [TDObject] { return kept }
        let (data, _) = try await URLSession.shared.data(from: url)
        let rows = JSON.object(data)?.objects("results") ?? []
        cache.setObject(rows as NSArray, forKey: url.absoluteString as NSString)
        return rows
    }

    // MARK: Parsing

    private static func artwork(_ row: TDObject, size: Int) -> String? {
        let small = row.string("artworkUrl100")
        return small.isEmpty ? nil : small.replacingOccurrences(of: "100x100bb", with: "\(size)x\(size)bb")
    }

    private static func year(_ row: TDObject) -> Int? { Int(row.string("releaseDate").prefix(4)) }

    static func track(_ row: TDObject) -> Track? {
        guard row.string("kind") == "song", row.int64("trackId") != 0 else { return nil }
        return Track(id: row.int64("trackId"), albumId: row.int64("collectionId"), title: row.string("trackName"),
                     artist: row.string("artistName"), album: row.string("collectionName"),
                     number: row.int("trackNumber"), disc: max(row.int("discNumber"), 1),
                     duration: row.int("trackTimeMillis") / 1000, preview: URL(string: row.string("previewUrl")),
                     artwork: artwork(row, size: 600), link: URL(string: row.string("trackViewUrl")), year: year(row))
    }

    static func artist(_ row: TDObject) -> Artist? {
        guard row.int64("artistId") != 0, !row.string("artistName").isEmpty else { return nil }
        return Artist(id: row.int64("artistId"), name: row.string("artistName"))
    }

    static func album(_ row: TDObject) -> Album? {
        guard row.int64("collectionId") != 0 else { return nil }
        return Album(id: row.int64("collectionId"), title: row.string("collectionName"), artist: row.string("artistName"),
                     artistId: row.int64("artistId"), year: year(row), count: row.int("trackCount"),
                     artwork: artwork(row, size: 1200), link: URL(string: row.string("collectionViewUrl")))
    }
}

/// Is this catalog song or album already in the storage? By the card's iTunes id first, then by names.
enum CatalogMatch {
    static let noise = try! NSRegularExpression(
        pattern: #"\s*[(\[][^)\]]*\b(remaster(ed)?|deluxe|bonus|explicit|mono|stereo|feat\.?|ft\.?)\b[^)\]]*[)\]]"#,
        options: .caseInsensitive)

    static func key(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let clean = noise.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return clean.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Like key, but the edition words stay: for telling "Meteora" from "Meteora (Deluxe Edition)".
    static func exactKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    static func same(_ song: Song, title: String, artist: String, duration: Int) -> Bool {
        guard key(song.title) == key(title) else { return false }
        let a = key(song.artist), b = key(artist)
        guard !a.isEmpty, !b.isEmpty, a.contains(b) || b.contains(a) else { return false }
        return song.duration == 0 || duration == 0 || abs(song.duration - duration) <= 3
    }
}

extension LibraryStore {
    /// The library album a catalog album is: its card carries the album's iTunes id, or exactly the same name by
    /// the same artist (a card without an id). "Meteora (Deluxe Edition)" is not "Meteora": editions differ.
    func ownedAlbum(_ album: Catalog.Album) -> Album? {
        if let byId = albums.first(where: { $0.itunesId == album.id }) { return byId }
        let title = CatalogMatch.exactKey(album.title), artist = CatalogMatch.key(album.artist)
        return albums.first { $0.itunesId == nil && CatalogMatch.exactKey($0.title) == title
            && CatalogMatch.key(self.artist($0.topicId)?.name ?? "") == artist }
    }

    /// The library song a catalog song is, by ids only: our track id the helper linked to this iTunes track
    /// (links.json), else its number in the album card that carries the album's iTunes id. Never by name:
    /// a remaster of the same song is another recording.
    func ownedSong(_ track: Catalog.Track) -> Song? {
        if let uid = itunesUids[track.id], let song = song(trackUid: uid) { return song }
        if let sequence = track.sequence, let album = albums.first(where: { $0.itunesId == track.albumId }) {
            return songs(in: .album(album.id)).first { $0.trackNo == sequence }
        }
        return nil
    }
}
