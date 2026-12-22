// Run: swiftc OpenTGPlayer/Library/ForumFormat.swift Tests/ForumFormatCheck/main.swift -o /tmp/forumcheck && /tmp/forumcheck
// The same card format the helper writes (helper/app/fmt.py, test_fmt.py).

func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { print("FAIL line \(line): \(what)"); exit(1) }
}

import Foundation

// Cards, as the helper captions them.
let card = ForumFormat.parseCard("Meteora · 2003\n#tmalbum #tm_k3f9x2\ntm: v=1; type=album; yt=OLAK5uy_abc", topicId: 17, messageId: 120)!
check(card == .init(key: "tm_k3f9x2", title: "Meteora", year: 2003, kind: "album", topicId: 17, messageId: 120), "card \(card)")
let catalogued = ForumFormat.parseCard("Meteora · 2003\n#tmalbum #tm_k3f9x2\ntm: v=1; type=album; it=528435845", topicId: 17, messageId: 121)!
check(catalogued.itunesId == 528435845, "it= on the card")
let marked = ForumFormat.parseCard("Meteora · 2003\n#tmalbum #tm_k3f9x2\ntm: v=1; type=album; it=528435845; hot=3,7,13", topicId: 17, messageId: 122)!
check(marked.hot == [3, 7, 13] && marked.itunesId == 528435845, "hot= on the card \(marked.hot)")
check(catalogued.hot.isEmpty, "no hot=")
let single = ForumFormat.parseCard("Numb (2003)\n#tmalbum #tm_p81zqa\ntm: v=1; type=single", topicId: 17, messageId: 300)!
check(single.title == "Numb" && single.year == 2003 && single.kind == "single", "single \(single)")
let bare = ForumFormat.parseCard("Hybrid Theory\n#tmalbum", topicId: 17, messageId: 50)!
check(bare.key == "card:50" && bare.year == nil, "card without id")
check(ForumFormat.parseCard("just text", topicId: 1, messageId: 1) == nil, "not a card")
check(ForumFormat.albumId(in: "x #tm_toolongid") == nil && ForumFormat.albumId(in: "#tm_ab12cd") == "ab12cd", "album id")

// Playlist topics, as the helper marks them (helper/app/fmt.py playlist_caption, forum.playlist_topic).
let playlist = ForumFormat.parsePlaylist("Yandex Music Offline\n#tmplaylist #pl_k3f9x2\ntm: v=1; src=yandex; ext=offline")
check(playlist?.key == "pl_k3f9x2" && playlist?.name == "Yandex Music Offline", "playlist \(String(describing: playlist))")
check(ForumFormat.parsePlaylist("tm: ym=19343403") == nil, "a track in the topic is not a playlist")

// A ♥ tap, as the helper reads it (helper/test_fmt.py test_track_like: the same text).
check(ForumFormat.trackLike(uid: "k3f9x2a", like: true, at: 1766236000.5) == "#tmtracklike\ntrack: k3f9x2a\naction: add\nat: 1766236000.5", "track like")
check(ForumFormat.trackLike(uid: "k3f9x2a", like: false, at: 1766236000).hasSuffix("action: remove\nat: 1766236000.0"), "track unlike")
check(ForumFormat.catalogLike(id: 1590025474, artist: "Кино", title: "Война", album: "Группа крови", duration: 248, like: true, at: 1766236000.5)
      == "#tmtracklike\ncatalog: 1590025474\nsong: Кино — Война\nalbum: Группа крови\nduration: 248\naction: add\nat: 1766236000.5", "catalog like")

// Track numbers, as the helper names files.
check(ForumFormat.trackNumber(fileName: "03 Numb.m4a") == 3, "03")
check(ForumFormat.trackNumber(fileName: "1-12 Song.flac") == 12, "disc-track")
check(ForumFormat.trackNumber(fileName: "Numb.m4a") == nil, "no number")
check(ForumFormat.trackNumber(fileName: "2025 Remaster.mp3") == nil, "a year is not a track number")

// Linking: topic 17 = Linkin Park with Hybrid Theory (card 50, no id), Meteora (120), Numb single (300).
typealias I = ForumFormat.Item
let items = [
    I(messageId: 51, topicId: 17, replyTo: 0, mediaAlbumId: 0, tmId: nil),        // under the bare card
    I(messageId: 121, topicId: 17, replyTo: 120, mediaAlbumId: 9, tmId: "k3f9x2"), // group 9, captioned
    I(messageId: 122, topicId: 17, replyTo: 120, mediaAlbumId: 9, tmId: nil),      // same group, no caption
    I(messageId: 400, topicId: 17, replyTo: 0, mediaAlbumId: 0, tmId: "k3f9x2"),   // added later, below other cards
    I(messageId: 401, topicId: 17, replyTo: 120, mediaAlbumId: 0, tmId: nil),      // later, reply only
    I(messageId: 301, topicId: 17, replyTo: 300, mediaAlbumId: 0, tmId: "p81zqa"),
    I(messageId: 10, topicId: 17, replyTo: 0, mediaAlbumId: 0, tmId: nil),         // above every card → Singles
    I(messageId: 600, topicId: 99, replyTo: 0, mediaAlbumId: 0, tmId: nil),        // another artist, no cards
    I(messageId: 601, topicId: 17, replyTo: 0, mediaAlbumId: 0, tmId: "zzzzzz"),   // unknown id: its card isn't read yet
]
let links = ForumFormat.link(items, cards: [bare, card, single])
check(links[51] == "card:50", "nearest card above")
check(links[121] == "tm_k3f9x2" && links[122] == "tm_k3f9x2", "id and its media group")
check(links[400] == "tm_k3f9x2", "id wins over position")
check(links[401] == "tm_k3f9x2", "reply to card")
check(links[301] == "tm_p81zqa", "single card")
check(links[10] == nil && links[600] == nil, "singles")
check(links[601] == nil, "a song that names its album is never put into another: \(String(describing: links[601]))")
// Our track ids and the helper's links.json (helper/app/items.py snapshot).
check(ForumFormat.trackUid(in: "#tm_abc123 #tr_k3f9x2a") == "k3f9x2a" && ForumFormat.trackUid(in: "#tm_abc123") == nil, "track uid")
check(ForumFormat.albumId(in: "#tm_abc123 #tr_k3f9x2a") == "abc123", "album id next to a track uid")
let linksJSON = Data(#"{"v":1,"tracks":[{"id":"k3f9x2a","itunes":["528437514"],"yandex":["1710"],"m":[4500],"a":"River Plate 1996","c":"https://avatars.yandex.net/get-music-content/1/x/1000x1000"},{"id":"zzzzzzz","m":[1]}]}"#.utf8)
let snapshot = ForumFormat.links(linksJSON)
check(snapshot?.count == 2 && snapshot?.contains { $0 == ("itunes", "528437514", "k3f9x2a") } == true, "links.json \(String(describing: snapshot))")
check(ForumFormat.covers(linksJSON) == ["k3f9x2a": "https://avatars.yandex.net/get-music-content/1/x/1000x1000"], "links.json covers")
check(ForumFormat.recordedOn(linksJSON) == ["k3f9x2a": "River Plate 1996"], "links.json albums")
// The helper's liked.json (helper/app/__main__.py publish_liked).
let liked = ForumFormat.liked(Data(#"{"v":1,"at":1797026621,"liked":["k3f9x2a","zzzzzzz"]}"#.utf8))
check(liked?.at == 1797026621 && liked?.uids == ["k3f9x2a", "zzzzzzz"], "liked.json \(String(describing: liked))")
check(ForumFormat.liked(Data(#"{"v":1}"#.utf8)) == nil, "not a liked.json")

print("ok")

