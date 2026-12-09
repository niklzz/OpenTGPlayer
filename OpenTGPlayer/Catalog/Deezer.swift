import Foundation

/// Search and artist photos from Deezer's open API (no key): it searches by the start of words and ranks by
/// popularity ("meta" → Metallica), which iTunes doesn't, and it has artist pictures, which iTunes lacks.
/// Requests to the server still carry iTunes ids: an item is matched to iTunes when it's asked for (decisions/007).
enum Deezer {
    struct Artist: Identifiable, Hashable {
        let id: Int64
        let name: String
        let picture: String?   // 1000 px; ArtworkService.small makes a 250 px one
        let fans: Int
    }

    struct Album: Identifiable, Hashable {
        let id: Int64
        let title: String
        let artist: String
        let cover: String?
        let kind: String       // album | single | ep | compile
    }

    struct Track: Identifiable, Hashable, Codable {
        let id: Int64
        let title: String
        let artist: String
        let album: String
        let cover: String?
        let duration: Int
        let preview: URL?

        /// For the preview player, which plays catalog tracks. A negative id keeps it apart from iTunes ids.
        var catalogTrack: Catalog.Track {
            Catalog.Track(id: -id, albumId: 0, title: title, artist: artist, album: album, number: 0, disc: 1,
                          duration: duration, preview: preview, artwork: cover, link: nil, year: nil)
        }
    }

    struct Results {
        var artists: [Artist] = []
        var albums: [Album] = []
        var tracks: [Track] = []

        /// What the user is probably typing, Spotify style: names that start with the query, most popular first.
        func suggestions(for query: String) -> [String] {
            let typed = query.lowercased()
            var seen = Set<String>()
            let names = artists.map(\.name) + tracks.map { $0.artist } + tracks.map { $0.title } + albums.map(\.title)
            return names.map { $0.lowercased() }
                .filter { $0.hasPrefix(typed) && $0 != typed && seen.insert($0).inserted }
                .prefix(5).map { $0 }
        }
    }

    static func search(_ term: String) async throws -> Results {
        async let artists = get("search/artist", ["q": term, "limit": "8"])
        async let albums = get("search/album", ["q": term, "limit": "10"])
        async let tracks = get("search", ["q": term, "limit": "20"])
        let (a, b, c) = try await (artists, albums, tracks)
        return Results(artists: a.compactMap(artist), albums: b.compactMap(album), tracks: c.compactMap(track))
    }

    /// The artist with exactly this name (ignoring case and marks), else nil.
    static func artist(named name: String) async -> Artist? {
        guard let found = try? await get("search/artist", ["q": name, "limit": "5"]).compactMap(artist) else { return nil }
        let key = CatalogMatch.key(name)
        return found.first { CatalogMatch.key($0.name) == key }
    }

    static func artistPicture(named name: String) async -> String? { await artist(named: name)?.picture }

    /// The artist's most played songs.
    static func top(artistId: Int64, limit: Int = 5) async -> [Track] {
        ((try? await get("artist/\(artistId)/top", ["limit": String(limit)])) ?? []).compactMap(track)
    }

    /// The most played songs of the artist with exactly this name; nil when Deezer didn't answer or doesn't know them.
    static func top(artistNamed name: String) async -> [Track]? {
        guard let artist = await artist(named: name) else { return nil }
        let tracks = await top(artistId: artist.id)
        return tracks.isEmpty ? nil : tracks
    }

    /// Fans of each of the artist's releases, by `AlbumSort.key` of the title: how popular an album is (iTunes doesn't
    /// say). Saved like the Popular list, so sorting by popularity shows at once and doesn't jump on each visit.
    @MainActor static func albumFans(artistNamed name: String) async -> [String: Int] {
        let saved = savedAlbumFans.value(name)
        if let saved, savedAlbumFans.isFresh(name) { return saved }
        guard let artist = await artist(named: name),
              let rows = try? await get("artist/\(artist.id)/albums", ["limit": "200"]), !rows.isEmpty else { return saved ?? [:] }
        var fans: [String: Int] = [:]
        for row in rows {
            let key = AlbumSort.key(row.string("title"))
            fans[key] = max(fans[key] ?? 0, row.int("fans"))
        }
        savedAlbumFans.save(fans, for: name)
        return fans
    }

    static let savedTop = Saved<[Track]>("popular-tracks.json")
    static let savedAlbumFans = Saved<[String: Int]>("album-fans.json")

    /// What Deezer said about an artist, saved by artist name, so a page shows it at once; asked again after a week.
    /// Main thread only. ponytail: one JSON file rewritten whole on each save; fine for hundreds of artists.
    final class Saved<Value: Codable> {
        private struct Entry: Codable { let at: Date; let value: Value }
        private let maxAge: TimeInterval = 7 * 24 * 3600
        private let file: URL
        private var entries: [String: Entry]

        init(_ name: String) {
            file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
            entries = (try? JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: file))) ?? [:]
        }

        func value(_ artist: String) -> Value? { entries[CatalogMatch.key(artist)]?.value }

        func isFresh(_ artist: String) -> Bool {
            entries[CatalogMatch.key(artist)].map { Date().timeIntervalSince($0.at) < maxAge } ?? false
        }

        func save(_ value: Value, for artist: String) {
            entries[CatalogMatch.key(artist)] = Entry(at: Date(), value: value)
            try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
        }
    }

    private static func get(_ path: String, _ parameters: [String: String]) async throws -> [TDObject] {
        var components = URLComponents(string: "https://api.deezer.com/\(path)")!
        components.queryItems = parameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        guard let body = JSON.object(data) else { throw URLError(.cannotParseResponse) }
        if body.object("error") != nil { throw URLError(.badServerResponse) }
        return body.objects("data")
    }

    private static func picture(_ text: String) -> String? {
        // Deezer's stand-in for "no picture" has an empty hash in the path.
        text.isEmpty || text.contains("/artist//") || text.contains("/cover//") ? nil : text
    }

    private static func artist(_ row: TDObject) -> Artist? {
        guard row.int64("id") != 0 else { return nil }
        return Artist(id: row.int64("id"), name: row.string("name"), picture: picture(row.string("picture_xl")), fans: row.int("nb_fan"))
    }

    private static func album(_ row: TDObject) -> Album? {
        guard row.int64("id") != 0 else { return nil }
        return Album(id: row.int64("id"), title: row.string("title"), artist: row.object("artist")?.string("name") ?? "",
                     cover: picture(row.string("cover_xl")), kind: row.string("record_type"))
    }

    private static func track(_ row: TDObject) -> Track? {
        guard row.int64("id") != 0 else { return nil }
        let album = row.object("album")
        return Track(id: row.int64("id"), title: row.string("title"), artist: row.object("artist")?.string("name") ?? "",
                     album: album?.string("title") ?? "", cover: picture(album?.string("cover_xl") ?? ""),
                     duration: row.int("duration"), preview: URL(string: row.string("preview")))
    }
}

/// Artist photos by name, remembered on the phone so a picture shows from the first frame next time
/// (the image itself is kept by ImageCache). A name Deezer doesn't know is remembered too, as "".
@MainActor
final class ArtistPhotos: ObservableObject {
    static let shared = ArtistPhotos()

    @Published private var urls: [String: String] = UserDefaults.standard.dictionary(forKey: "artistPhotos") as? [String: String] ?? [:]
    private var asking = Set<String>()

    /// The photo if known; otherwise nil now, and it's looked up for next time.
    func url(for name: String) -> String? {
        let key = CatalogMatch.key(name)
        guard !key.isEmpty else { return nil }
        if let known = urls[key] { return known.isEmpty ? nil : known }
        guard asking.insert(key).inserted else { return nil }
        Task {
            let found = await Deezer.artistPicture(named: name)
            asking.remove(key)
            urls[key] = found ?? ""
            UserDefaults.standard.set(urls, forKey: "artistPhotos")
        }
        return nil
    }
}

extension Catalog {
    /// Stores to look in: the US first — the server looks albums up by id there, and an album's id differs between
    /// stores — then the phone's own, for what only it sells.
    private static var stores: [String] { region == "us" ? ["us"] : ["us", region] }

    /// "Master Of Puppets (Remastered 2021)" → "Master Of Puppets": edition words make iTunes search find nothing.
    private static func bare(_ title: String) -> String {
        let range = NSRange(title.startIndex..., in: title)
        return CatalogMatch.noise.stringByReplacingMatches(in: title, range: range, withTemplate: "").trimmingCharacters(in: .whitespaces)
    }

    /// The iTunes album a Deezer album is, found in the artist's discography (search buries originals under covers):
    /// the same title, else the same title without edition words.
    static func itunesAlbum(title: String, artist: String) async -> Album? {
        let artistKey = CatalogMatch.key(artist)
        func best(_ albums: [Album]) -> Album? {
            albums.first { CatalogMatch.exactKey($0.shortTitle) == CatalogMatch.exactKey(title) }
                ?? albums.first { CatalogMatch.key($0.shortTitle) == CatalogMatch.key(title) }
        }
        for store in stores {
            let artists = ((try? await query(["term": artist, "entity": "musicArtist", "limit": "5", "country": store])) ?? [])
                .compactMap(Catalog.artist)
            guard let found = artists.first(where: { CatalogMatch.key($0.name) == artistKey }) else { continue }
            let albums = ((try? await lookup(id: found.id, entity: "album")) ?? []).compactMap(album)
            if let match = best(albums) { return match }
        }
        for store in stores {
            let albums = ((try? await query(["term": "\(artist) \(bare(title))", "entity": "album", "limit": "25", "country": store])) ?? [])
                .compactMap(album).filter { CatalogMatch.key($0.artist) == artistKey }
            if let match = best(albums) { return match }
        }
        return nil
    }

    /// The iTunes song a Deezer track is: same title and artist, length within 3 seconds.
    static func itunesTrack(title: String, artist: String, duration: Int) async -> Track? {
        let titleKey = CatalogMatch.key(title), artistKey = CatalogMatch.key(artist)
        for store in stores {
            let found = ((try? await query(["term": "\(artist) \(bare(title))", "entity": "song", "limit": "25", "country": store])) ?? [])
                .compactMap(track)
            let same = found.filter { CatalogMatch.key($0.title) == titleKey && CatalogMatch.key($0.artist).contains(artistKey) }
            if let match = same.first(where: { abs($0.duration - duration) <= 3 }) ?? same.first { return match }
        }
        return nil
    }
}
