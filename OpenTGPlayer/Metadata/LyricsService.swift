import Foundation

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let time: Double
    let text: String
}

enum Lyrics: Equatable {
    case synced([LyricLine])
    case plain(String)
    case disabled
    case none
}

/// Lyrics from LRCLIB, cached in the library database.
enum LyricsService {
    @MainActor
    static func lyrics(for song: Song, refresh: Bool = false) async -> Lyrics {
        let library = LibraryStore.shared
        if let cached = library.cachedLyrics(song.id), !refresh || !MetadataPrivacy.lyricsAllowed {
            return make(synced: cached.synced, plain: cached.plain)
        }
        guard MetadataPrivacy.lyricsAllowed else { return .disabled }
        if refresh { library.forgetLyrics(song.id) }
        guard let found = await fetch(title: ArtworkService.clean(song.title), artist: song.artist,
                                      album: song.album, duration: song.duration) else {
            return .none
        }
        library.saveLyrics(song.id, synced: found.synced, plain: found.plain)
        return make(synced: found.synced, plain: found.plain)
    }

    private static func make(synced: String?, plain: String?) -> Lyrics {
        if let synced, !synced.isEmpty {
            let lines = parse(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .plain(plain) }
        return .none
    }

    /// Returns nil only when the request failed (so nothing gets cached); a song with no lyrics
    /// comes back as two nils.
    private static func fetch(title: String, artist: String, album: String, duration: Int) async -> (synced: String?, plain: String?)? {
        var get = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        if duration > 0 { items.append(URLQueryItem(name: "duration", value: String(duration))) }
        get.queryItems = items
        if !artist.isEmpty, let url = get.url {
            switch await request(url) {
            case .found(let data):
                if let object = JSON.object(data) {
                    let synced = object["syncedLyrics"] as? String
                    let plain = object["plainLyrics"] as? String
                    if synced != nil || plain != nil { return (synced, plain) }
                }
            case .notFound: break
            case .failed: return nil
            }
        }

        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [URLQueryItem(name: "track_name", value: title)]
            + (artist.isEmpty ? [] : [URLQueryItem(name: "artist_name", value: artist)])
        guard let url = search.url else { return nil }
        switch await request(url) {
        case .found(let data):
            let results = JSON.array(data) ?? []
            let close = results.filter { result in
                guard duration > 0 else { return true }
                let length = result.double("duration")
                return length == 0 || abs(length - Double(duration)) < 4
            }
            let best = close.first { ($0["syncedLyrics"] as? String)?.isEmpty == false } ?? close.first
            return (best?["syncedLyrics"] as? String, best?["plainLyrics"] as? String)
        case .notFound:
            return (nil, nil)
        case .failed:
            return nil
        }
    }

    private enum Response {
        case found(Data)
        case notFound
        case failed
    }

    private static func request(_ url: URL) async -> Response {
        guard MetadataPrivacy.lyricsAllowed else { return .failed }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("TeleMusic-iOS/0.1", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: request),
              let http = result.1 as? HTTPURLResponse else { return .failed }
        if http.statusCode == 200 { return .found(result.0) }
        if http.statusCode == 404 { return .notFound }
        return .failed
    }

    /// Parses "[mm:ss.xx] text" lines. A line may carry several time tags.
    static func parse(_ lrc: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d{1,3}):(\\d{1,2}(?:[.:]\\d{1,3})?)\\]") else { return [] }
        var entries: [(Double, String)] = []
        for raw in lrc.components(separatedBy: .newlines) {
            let line = raw as NSString
            let matches = regex.matches(in: raw, range: NSRange(location: 0, length: line.length))
            guard let last = matches.last else { continue }
            let text = line.substring(from: last.range.location + last.range.length)
                .trimmingCharacters(in: .whitespaces)
            for match in matches {
                let minutes = Double(line.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(line.substring(with: match.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                entries.append((minutes * 60 + seconds, text))
            }
        }
        entries.sort { $0.0 < $1.0 }
        return entries.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    /// The index of the line being sung at `time`.
    static func activeIndex(in lines: [LyricLine], at time: Double) -> Int? {
        var low = 0, high = lines.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return found
    }
}
