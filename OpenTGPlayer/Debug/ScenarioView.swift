#if DEBUG
import SwiftUI

extension Fixtures {
    static let uiScenario = ProcessInfo.processInfo.environment["OPENTGPLAYER_UI_SCENARIO"]

    static func serverLibrary() -> LibraryStore {
        let path = database()
        SQLiteDB(path: path).run("UPDATE chats SET orders_topic = 77")
        return LibraryStore(path: path, readAllNow: true)
    }

    static func requests() -> RequestStore {
        var attempts = 0
        return RequestStore(library: serverLibrary(), lookup: { _ in throw URLError(.timedOut) },
                            resolve: { title, artist in
            attempts += 1
            guard attempts > 1 else { return nil }
            return Catalog.Album(id: 99, title: title, artist: artist, artistId: 1,
                                 year: nil, count: 10, artwork: nil, link: nil)
        }, submit: { _, _, _ in 42 })
    }

    static func albumLibrary() -> LibraryStore {
        let path = database()
        SQLiteDB(path: path).run("UPDATE albums SET itunes_id = ? WHERE key = 'tm_a1'", [5_284_358_45])
        return LibraryStore(path: path, readAllNow: true)
    }

    static func albumTracks() -> [Catalog.Track] {
        let known: [Int: (String, Int)] = [1: ("Foreword", 13), 2: ("Don't Stay", 187),
                                           3: ("Somewhere I Belong", 213), 13: ("Numb", 185)]
        return (1...13).map { n in
            let (title, duration) = known[n] ?? ("Track \(n)", 180)
            return Catalog.Track(id: 9_000 + Int64(n), albumId: 5_284_358_45, title: title, artist: "Linkin Park",
                                 album: "Meteora", number: n, disc: 1, duration: duration, preview: nil, artwork: nil,
                                 link: nil, year: 2003, sequence: n)
        }
    }

    /// The fixture library plus a catalog album liked but not in the storage (it has no songs of its own).
    static func mainLibrary() -> LibraryStore {
        let path = database()
        SQLiteDB(path: path).run("INSERT INTO liked_albums VALUES(?, 'Hybrid Theory', 'Linkin Park', NULL, 2000, 12, 1)", [7_000])
        return LibraryStore(path: path, readAllNow: true)
    }

    static func offlinePlaylist() -> LibraryStore {
        let path = database(empty: true)
        let db = SQLiteDB(path: path)
        db.run("INSERT INTO chats(chat_id, title) VALUES(?, 'Music')", [chat])
        db.run("INSERT INTO playlists(id, name, created_at) VALUES(1, 'Offline mix', 1)")
        for n in 1...14 {
            let file = n.isMultiple(of: 2) && n < 14 ? "\(n).m4a" : nil
            db.run("INSERT INTO songs(id, chat_id, message_id, title, local_file) VALUES(?, ?, ?, ?, ?)",
                   [id(Int64(n)), chat, n, "Track \(n)", file])
            db.run("INSERT INTO playlist_songs VALUES(1, ?, ?)", [id(Int64(n)), n])
        }
        return LibraryStore(path: path, readAllNow: true)
    }
}

/// XCUITest launches one real screen at a time without starting Telegram.
struct ScenarioView: View {
    let scenario: String
    @StateObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var player = PlayerController.shared
    @ObservedObject private var toasts = ToastCenter.shared
    @State private var attempts = 0
    @State private var finished = false

    init(scenario: String) {
        self.scenario = scenario
        // StateObject runs this once; init itself runs again on every redraw of the app.
        _library = StateObject(wrappedValue: Self.makeLibrary(scenario))
    }

    private static func makeLibrary(_ scenario: String) -> LibraryStore {
        let library = scenario == "playlist" ? Fixtures.offlinePlaylist()
            : scenario == "album" ? Fixtures.albumLibrary()
            : scenario == "phoneStorage" ? Fixtures.autoSavedLibrary()
            : scenario.hasPrefix("main") ? Fixtures.mainLibrary()
            : Fixtures.library(empty: !["search", "searchMine", "order", "player", "albumSheet"].contains(scenario))
        if scenario == "phoneStorage" { UserDefaults.standard.removeObject(forKey: AutoSaveLimit.key) }
        if scenario.hasPrefix("main") || scenario == "searchMine" {
            UserDefaults.standard.removeObject(forKey: "libraryOffline")
            UserDefaults.standard.removeObject(forKey: "libraryFilter")
            UserDefaults.standard.removeObject(forKey: "searchHistory.\(Fixtures.chat)")
        }
        if scenario == "player" || scenario == "mainPlaying" { Fixtures.stagePlayer(library) }   // Road Trip: Numb at 1:01
        return library
    }

    var body: some View {
        if scenario.hasPrefix("main") {   // mainPlaying: with Numb in the mini player
            // The whole app over the fixtures: tabs, Create, the Library and Search with their own stacks.
            MainView().fixtureEnvironment(library)
                .onAppear {
                    if scenario == "mainRequests" {   // one album on its way: its count floats over the tab bar
                        requests.request(album: .init(id: 99, title: "Reload", artist: "Metallica", artistId: 1, year: 1997,
                                                      count: 13, artwork: nil, link: nil))
                    }
                }
        } else {
            screens
        }
    }

    private var screens: some View {
        NavigationStack {
            switch scenario {
            case "playlist":
                CollectionDetailView(collection: .playlist(1))
                    .safeAreaInset(edge: .bottom) {
                        let ids = player.queue.map(\.messageId)
                        Text((player.shuffle ? "shuffle " : "play ") + (player.shuffle ? ids.sorted() : ids).map(String.init).joined(separator: ","))
                            .accessibilityIdentifier("queue")
                    }
            case "album":
                let catalog = Catalog.Album(id: 5_284_358_45, title: "Meteora", artist: "Linkin Park", artistId: 1,
                                            year: 2003, count: 13, artwork: library.album("tm_a1")?.coverURL, link: nil)
                CatalogAlbumView(album: catalog, libraryAlbumKey: "tm_a1", loadAlbum: { _ in
                    (album: catalog, tracks: Fixtures.albumTracks(), fromCache: false)
                })
                .safeAreaInset(edge: .bottom) {
                    Text(library.album("tm_a1") == nil ? "hidden" : "present")
                        .accessibilityIdentifier("albumState")
                }
            case "albumSheet":   // the library's own album page, over another page
                Color.clear.sheet(isPresented: .constant(true)) {
                    NavigationStack { CollectionDetailView(collection: .album("tm_a2")) }.fixtureEnvironment(library)
                }
            case "samples":   // an album you have nothing of: only samples to play
                let catalog = Catalog.Album(id: 7_000, title: "Hybrid Theory", artist: "Linkin Park", artistId: 1,
                                            year: 2000, count: 3, artwork: nil, link: nil)
                let tracks = (1...3).map { n in
                    Catalog.Track(id: 7_100 + Int64(n), albumId: 7_000, title: "Sample \(n)", artist: "Linkin Park", album: "Hybrid Theory",
                                  number: n, disc: 1, duration: 200, preview: URL(string: "https://example.invalid/\(n).m4a"),
                                  artwork: nil, link: nil, year: 2000, sequence: n)
                }
                CatalogAlbumView(album: catalog, loadAlbum: { _ in (album: catalog, tracks: tracks, fromCache: false) })
                    .safeAreaInset(edge: .bottom) {
                        HStack {
                            Button("End song") { player.trackEnded() }.accessibilityIdentifier("endSong")
                            Text("\(player.current?.title ?? "-")|\(player.index + 1)/\(player.queue.count)|\(player.isPlaying ? "play" : "pause")")
                                .accessibilityIdentifier("playerState")
                        }
                    }
            case "phoneStorage":
                PhoneStorageView(loadTemporary: { 0 })
                    .safeAreaInset(edge: .bottom) {
                        let use = PhoneUse(library.songs)
                        Text("auto \(use.auto), kept \(use.kept)").accessibilityIdentifier("phoneUse")
                    }
            case "order":
                VStack {
                    DeezerTrackRow(track: .init(id: 1, title: "Test song", artist: "Band", album: "Test album",
                                               cover: nil, duration: 180, preview: nil))
                    Text(requests.requests.isEmpty ? "No orders" : "Orders: " + requests.requests.map { $0.itunesTrack == nil ? "album" : "track" }.joined())
                        .accessibilityIdentifier("orders")
                }
            case "player":
                NowPlayingView()
                    .safeAreaInset(edge: .top) {
                        HStack {
                            Button("Play sample") { player.playSample(Fixtures.sampleTrack) }
                                .accessibilityIdentifier("playSample")
                            Text([player.current?.title ?? "-", "\(Int(player.clock.time))",
                                  player.upcoming.first?.song.title ?? "-", player.isPlaying ? "play" : "pause"]
                                .joined(separator: "|"))
                                .font(.caption2)
                                .accessibilityIdentifier("playerState")
                        }
                        .background(Color.black)
                    }
            case "storage":
                if finished {
                    SongsListView()
                } else {
                    StoragePickerView(onDone: { finished = true }, loadForums: {
                        attempts += 1
                        if attempts == 1 { throw TDError(code: 408, message: "timeout") }
                        if attempts == 2 { return [] }
                        return [TGChat(id: Fixtures.chat, title: "Other group", kind: "Group")]
                    })
                }
            case "searchMine":
                // No connection: the catalog always fails, your own songs still show.
                SearchView(search: { _ in throw URLError(.notConnectedToInternet) }, loadCharts: { [] })
            case "search", "guest":
                SearchView(search: { term in
                    if term == "numb" {
                        attempts += 1
                        if attempts == 1 { throw URLError(.notConnectedToInternet) }
                    }
                    return Deezer.Results(albums: [.init(id: 1, title: "Result \(term)", artist: "Band", cover: nil, kind: "album")])
                }, loadCharts: { [] })
            default:
                Text("Unknown test scenario")
            }
        }
        .fixtureEnvironment(library)
        .overlay(alignment: .bottom) {
            if let toast = toasts.current {
                ToastView(toast: toast).padding(.horizontal, 10).padding(.bottom, 8)
            }
        }
    }
}
#endif
