import Foundation

/// How the storage forum is laid out (docs/telegram-storage.md): a topic per artist, a photo card
/// "#tmalbum #tm_xxxxxx" per album, its songs captioned with the same #tm_ id and sent as replies
/// to the card. Pure: no TDLib, no UI, so it can be checked on its own (Tests/ForumFormatCheck).
enum ForumFormat {
    static let cardTag = "#tmalbum"
    static let ordersTag = "#tmorders"
    static let serviceTag = "#tmservice"
    static let linksTag = "#tmlinks"           // ⚙ Сервис: links.json, our tracks and their ids on the services
    static let likedTag = "#tmliked"           // ⚙ Сервис: liked.json, our tracks with your ❤️, newest first
    static let playlistTag = "#tmplaylist"     // first message of a playlist topic: its songs follow, in order (docs/likes-playlists.md)
    static let trackLikeTag = "#tmtracklike"   // 📥 Заказы: ♥ on a track, for the helper (helper/app/fmt.py parse_track_like)

    /// The command a ♥ tap sends: our id of the recording, add or remove, and when it was tapped (the latest tap wins).
    static func trackLike(uid: String, like: Bool, at: Double) -> String {
        "\(trackLikeTag)\ntrack: \(uid)\naction: \(like ? "add" : "remove")\nat: \(at)"
    }

    /// The same for a song not in the storage yet (a sample): its catalog id and names, so the helper can keep the
    /// like and find the song on the services (helper/app/fmt.py parse_track_like).
    static func catalogLike(id: Int64, artist: String, title: String, album: String, duration: Int, like: Bool, at: Double) -> String {
        let line = { (s: String) in s.replacingOccurrences(of: "\n", with: " ") }
        return "\(trackLikeTag)\ncatalog: \(id)\nsong: \(line(artist)) — \(line(title))\nalbum: \(line(album))\nduration: \(duration)"
            + "\naction: \(like ? "add" : "remove")\nat: \(at)"
    }

    /// A playlist topic's marker: "Name\n#tmplaylist #pl_xxxxxx\ntm: v=1; src=yandex; ext=…" → ("pl_xxxxxx", "Name").
    static func parsePlaylist(_ caption: String) -> (key: String, name: String)? {
        guard caption.contains(playlistTag + " "),
              let range = caption.range(of: #"#pl_[a-z0-9]{6}(?![a-z0-9])"#, options: .regularExpression) else { return nil }
        let name = caption.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return (String(caption[range].dropFirst()), name.isEmpty ? "Playlist" : name)
    }

    struct Card: Equatable {
        let key: String          // "tm_xxxxxx", or "card:<message id>" for a card without an id
        let title: String
        let year: Int?
        let kind: String         // album | ep | single
        let topicId: Int64
        let messageId: Int64
        var itunesId: Int64? = nil   // "it=" on the tm: line: how the catalog recognises the album
        var hot: [Int] = []          // "hot=3,7,13": the popular tracks' numbers (helper/app/popular.py)
    }

    /// What linking needs to know about one audio message.
    struct Item {
        let messageId: Int64
        let topicId: Int64
        let replyTo: Int64
        let mediaAlbumId: Int64
        let tmId: String?
    }

    /// Our id of the recording, "xxxxxxx" from "#tr_xxxxxxx" (7 lowercase letters or digits): what "it's in your
    /// library" is decided by, through links.json, never by names.
    static func trackUid(in text: String) -> String? {
        guard let range = text.range(of: #"#tr_[a-z0-9]{7}(?![a-z0-9])"#, options: .regularExpression) else { return nil }
        return String(text[range].dropFirst(4))
    }

    /// links.json from the helper → (service, id on the service, our id), e.g. ("itunes", "528437514", "k3f9x2a").
    static func links(_ json: Data) -> [(service: String, sid: String, uid: String)]? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tracks = root["tracks"] as? [[String: Any]] else { return nil }
        return tracks.flatMap { track -> [(String, String, String)] in
            guard let uid = track["id"] as? String else { return [] }
            return track.compactMap { key, value in
                ["id", "m", "c", "a"].contains(key) ? nil : (value as? [Any])?.map { (key, "\($0)", uid) }
            }.flatMap { $0 }
        }
    }

    /// links.json's big covers (helper/app/items.py snapshot, "c"): our id → the cover's URL, for a track with no
    /// album card, whose own Telegram thumbnail is 320 px at most.
    static func covers(_ json: Data) -> [String: String] { trackField("c", json) }

    /// The album each recording is from ("a"): Telegram keeps none, and a concert is told from the studio song by it.
    static func recordedOn(_ json: Data) -> [String: String] { trackField("a", json) }

    private static func trackField(_ field: String, _ json: Data) -> [String: String] {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tracks = root["tracks"] as? [[String: Any]] else { return [:] }
        var out: [String: String] = [:]
        for track in tracks { if let uid = track["id"] as? String, let value = track[field] as? String { out[uid] = value } }
        return out
    }

    /// The helper's liked.json (helper/app/__main__.py publish_liked): when it read the ❤️ in the forum, and the
    /// ids of our tracks that have one, newest like first.
    static func liked(_ json: Data) -> (at: Double, uids: [String])? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let at = root["at"] as? Double, let uids = root["liked"] as? [String] else { return nil }
        return (at, uids)
    }

    /// "xxxxxx" from "#tm_xxxxxx" (6 lowercase letters or digits).
    static func albumId(in text: String) -> String? {
        guard let range = text.range(of: #"#tm_[a-z0-9]{6}(?![a-z0-9])"#, options: .regularExpression) else { return nil }
        return String(text[range].dropFirst(4))
    }

    static func parseCard(_ caption: String, topicId: Int64, messageId: Int64) -> Card? {
        guard caption.contains(cardTag) else { return nil }
        var head = caption.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) ?? ""
        var year: Int?
        if let range = head.range(of: #"\s*(·\s*(\d{4})|\((\d{4})\))\s*$"#, options: .regularExpression) {
            year = Int(head[range].filter(\.isNumber))
            head.removeSubrange(range)
        }
        var kind = "album"
        var itunesId: Int64?
        var hot: [Int] = []
        if let line = caption.components(separatedBy: "\n").first(where: { $0.hasPrefix("tm:") }) {
            for part in line.dropFirst(3).split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard pair.count == 2, !pair[1].isEmpty else { continue }
                if pair[0] == "type" { kind = pair[1] }
                if pair[0] == "it" { itunesId = Int64(pair[1]) }
                if pair[0] == "hot" { hot = pair[1].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
            }
        }
        let key = albumId(in: caption).map { "tm_" + $0 } ?? "card:\(messageId)"
        return Card(key: key, title: head.isEmpty ? "Untitled" : head, year: year, kind: kind, topicId: topicId,
                    messageId: messageId, itunesId: itunesId, hot: hot)
    }

    /// "03 Numb.m4a" → 3, "1-12 Song.flac" → 12, "Numb.m4a" → nil.
    static func trackNumber(fileName: String) -> Int? {
        guard let range = fileName.range(of: #"^(\d{1,2}-)?\d{1,3}(?=[ ._-])"#, options: .regularExpression) else { return nil }
        let digits = fileName[range].split(separator: "-").last.map(String.init) ?? ""
        return Int(digits)
    }

    /// The album key of every message, by the first rule that holds: its #tm_ id (or its media
    /// group's), a reply to a card, the nearest card above it in the same topic (only without a #tm_ id: a song that
    /// names its album is never another's). No key: the artist's Singles.
    static func link(_ items: [Item], cards: [Card]) -> [Int64: String] {
        let byKey = Dictionary(cards.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let byMessage = Dictionary(cards.map { ($0.messageId, $0) }, uniquingKeysWith: { first, _ in first })
        let cardsByTopic = Dictionary(grouping: cards, by: \.topicId).mapValues { $0.sorted { $0.messageId < $1.messageId } }
        var groupIds: [Int64: String] = [:]
        for item in items where item.mediaAlbumId != 0 {
            if let id = item.tmId { groupIds[item.mediaAlbumId] = id }
        }
        var result: [Int64: String] = [:]
        for item in items {
            let tmId = item.tmId ?? (item.mediaAlbumId != 0 ? groupIds[item.mediaAlbumId] : nil)
            if let tmId, byKey["tm_" + tmId] != nil {
                result[item.messageId] = "tm_" + tmId
            } else if let card = byMessage[item.replyTo], card.topicId == item.topicId {
                result[item.messageId] = card.key
            } else if tmId == nil, let card = cardsByTopic[item.topicId]?.last(where: { $0.messageId < item.messageId }) {
                result[item.messageId] = card.key
            }
        }
        return result
    }
}
