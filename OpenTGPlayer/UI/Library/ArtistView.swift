import SwiftUI

/// An artist of the storage (a topic), v2 prototype: the picture from edge to edge, the whole discography from the
/// catalog (yours marked and opening in your library, the rest in the catalog to request), then the songs.
struct ArtistView: View {
    let topicId: Int64

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @State private var playlistTarget: Song?
    @State private var catalog: [Catalog.Album] = []
    @State private var fans: [String: Int] = [:]   // Deezer album fans, for sorting by popularity
    @State private var loading = true
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject private var requests = RequestStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var removing = false

    var body: some View {
        let songs = library.songs(in: .artist(topicId))
        let mine = library.albums(of: topicId)
        let currentId = player.current?.id
        let name = library.artist(topicId)?.name ?? String(localized: "Artist")
        let shelves = ArtistShelves(catalog: catalog, mine: mine, library: library, requests: requests)

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ArtistHero(name: name, url: photos.url(for: name) ?? mine.first?.coverURL ?? songs.first?.artworkURL,
                           onPlay: songs.isEmpty ? nil : { player.play(songs, from: name, collection: .artist(topicId)) })

                Text([mine.isEmpty ? nil : String(localized: "\(mine.count) albums"), Format.songCount(songs.count)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .appFont(13)
                    .foregroundColor(.fg2)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                PopularTracks(artistName: name)

                if !shelves.yours.isEmpty || !shelves.onlyMine.isEmpty {
                    ArtistShelf(title: "In Your Library") {
                        ForEach(shelves.yours) { album in CatalogAlbumLink(album: album).frame(width: 150) }
                        ForEach(shelves.onlyMine) { album in
                            ZoomLink { AlbumRouteView(album: album) } label: { tile(album) }
                                .buttonStyle(.plain)
                                .contextMenu { albumMenu(album) }
                                .frame(width: 150)
                        }
                    }
                }
                if !shelves.albums.isEmpty {
                    AlbumShelf(title: "Albums", albums: shelves.albums, artistName: name, fans: fans)
                }
                if !shelves.singles.isEmpty {
                    AlbumShelf(title: "Singles & EPs", albums: shelves.singles, artistName: name, fans: fans)
                }
                if loading { HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 20) }

                if !songs.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Your Songs").appFont(22, .bold).foregroundColor(.fg)
                        Spacer()
                        Button("Shuffle") { player.playShuffled(songs, from: name, collection: .artist(topicId)) }
                            .appFont(15)
                            .foregroundColor(.accent)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 26)
                    .padding(.bottom, 6)
                    LazyVStack(spacing: 0) {
                        ForEach(Array(songs.prefix(10).enumerated()), id: \.element.id) { offset, song in
                            Button { player.play(songs, startAt: offset, from: name, collection: .artist(topicId)) } label: {
                                SongRow(song: song, isCurrent: song.id == currentId,
                                        subtitle: song.album.isEmpty ? nil : song.album, divider: true)
                                    .padding(.horizontal, 20)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }) }
                        }
                    }
                    if songs.count > 10 {
                        NavigationLink { CollectionDetailView(collection: .artist(topicId)) } label: {
                            Text("All Songs (\(songs.count))").appFont(15).foregroundColor(.accent)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                    }
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    let songs = library.songs(in: .artist(topicId))
                    if !songs.isEmpty {
                        Button { player.playShuffled(songs, from: library.artist(topicId)?.name) } label: { Label("Shuffle", systemImage: "shuffle") }
                        Divider()
                    }
                    Button(role: .destructive) { removing = true } label: { Label("Remove from Library…", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.35)))
                        .tapTarget()
                }
                .accessibilityLabel("More")
            }
        }
        .confirmationDialog("Remove “\(library.artist(topicId)?.name ?? "")”?", isPresented: $removing, titleVisibility: .visible) {
            Button("Hide on This iPhone") {
                if let artist = library.artist(topicId) { library.hide(artist); dismiss() }
            }
            Button("Delete from Telegram for Good", role: .destructive) {
                guard let artist = library.artist(topicId) else { return }
                Task { if await library.deleteFromTelegram(artist) { dismiss() } }
            }
        } message: {
            Text("Hiding keeps the artist in Telegram: Account → Hidden brings them back. Deleting removes their topic with every album and song from the storage on every device.")
        }
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .task(id: topicId) { await loadCatalog() }
    }


    private func loadCatalog() async {
        guard let name = library.artist(topicId)?.name else { loading = false; return }
        fans = Deezer.savedAlbumFans.value(name) ?? [:]
        async let fresh = Deezer.albumFans(artistNamed: name)
        if let artist = await Catalog.findArtist(named: name) { catalog = (try? await Catalog.artistAlbums(artist.id)) ?? [] }
        loading = false
        fans = await fresh
    }

    @ViewBuilder
    private func albumMenu(_ album: Album) -> some View {
        let tracks = library.songs(in: .album(album.id))
        Button { player.play(tracks, from: album.title) } label: { Label("Play", systemImage: "play.fill") }
        Button { player.playShuffled(tracks, from: album.title) } label: { Label("Shuffle", systemImage: "shuffle") }
        Button { player.playNext(tracks) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.playLast(tracks) } label: { Label("Play Last", systemImage: "text.append") }
        Button {
            tracks.filter { !$0.isDownloaded }.forEach { library.download($0.id) }
        } label: { Label("Download Album", systemImage: "arrow.down.circle") }
    }

    private func tile(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let state = AlbumState.of(album, library: library, requests: RequestStore.shared)
            ArtworkView(url: album.coverURL ?? library.songs(in: .album(album.id)).first?.artworkURL, corner: 8, small: false)
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let state { AlbumBadge(state: state).padding(6) }
                }
                .zoomSource(corner: 8)
            Text(album.title)
                .appFont(14, .semibold)
                .foregroundColor(.fg)
                .lineLimit(1)
                .padding(.top, 7)
            if let state, let caption = state.caption {
                Text(caption).appFont(12).foregroundColor(state.captionColor).lineLimit(1)
            } else {
                Text([album.kind == "album" ? nil : album.kind.capitalized, album.year.map(String.init)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .appFont(12)
                    .foregroundColor(Color.fg2)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// An artist's discography split for their page: what you have or asked for (arriving and failed ones at the front),
/// then the whole discography again — albums, then singles and EPs — yours marked by their badges.
struct ArtistShelves {
    var yours: [Catalog.Album] = []
    var onlyMine: [Album] = []   // your albums the catalog didn't match
    var albums: [Catalog.Album] = []
    var singles: [Catalog.Album] = []

    @MainActor init(catalog: [Catalog.Album], mine: [Album], library: LibraryStore, requests: RequestStore) {
        var busy: [Catalog.Album] = [], have: [Catalog.Album] = []
        for album in catalog {
            switch CatalogAlbumStatus.of(album, library: library, requests: requests) {
            case .waiting, .adding, .failed: busy.append(album)
            case .inLibrary, .partial: have.append(album)
            case .none: break
            }
        }
        yours = busy + have
        let matched = Set(catalog.compactMap { library.ownedAlbum($0)?.id })
        onlyMine = mine.filter { !matched.contains($0.id) }
        albums = catalog.filter { $0.kind == "album" }
        singles = catalog.filter { $0.kind != "album" }
    }
}

struct ArtistShelf<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .appFont(22, .bold)
                .foregroundColor(.fg)
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) { content() }
                    .padding(.horizontal, 20)
            }
        }
    }
}

/// A shelf of the artist's catalog releases: the title opens them all on a page, ⋯ sorts them
/// (docs/mockups/artist-albums.html).
struct AlbumShelf: View {
    let title: LocalizedStringKey
    let albums: [Catalog.Album]
    let artistName: String
    let fans: [String: Int]

    @AppStorage(AlbumSort.storageKey) private var sort: AlbumSort = .year
    @AppStorage(AlbumSort.ascendingKey) private var ascending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                NavigationLink { ArtistAlbumsPage(title: title, albums: albums, artistName: artistName, fans: fans) } label: {
                    HStack(spacing: 5) {
                        Text(title).appFont(22, .bold).foregroundColor(.fg)
                        Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold)).foregroundColor(.fg2)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                AlbumSortMenu {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.accent)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.fill))
                        .tapTarget()
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(sort.sorted(albums, ascending: ascending, fans: fans)) { CatalogAlbumLink(album: $0).frame(width: 150) }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

/// All of an artist's albums (or singles and EPs) in a grid, sorted from the top right corner.
struct ArtistAlbumsPage: View {
    let title: LocalizedStringKey
    let albums: [Catalog.Album]
    let artistName: String
    let fans: [String: Int]

    @AppStorage(AlbumSort.storageKey) private var sort: AlbumSort = .year
    @AppStorage(AlbumSort.ascendingKey) private var ascending = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).appFont(30, .bold).foregroundColor(.fg).padding(.top, 4)
                Text(verbatim: "\(artistName) · \(albums.count)").appFont(13).foregroundColor(.fg2).padding(.bottom, 14)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], alignment: .leading, spacing: 18) {
                    ForEach(sort.sorted(albums, ascending: ascending, fans: fans)) { CatalogAlbumLink(album: $0) }
                }
            }
            .padding(.horizontal, 20)
        }
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .dockSpace()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                AlbumSortMenu { Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 18)) }
            }
        }
    }
}

/// ⋯ / three lines: Release Year, Popularity, Alphabetical; tapping the chosen one again reverses it. One choice for
/// albums and singles on every artist.
struct AlbumSortMenu<Label: View>: View {
    @ViewBuilder let label: () -> Label

    @AppStorage(AlbumSort.storageKey) private var sort: AlbumSort = .year
    @AppStorage(AlbumSort.ascendingKey) private var ascending = false

    var body: some View {
        Menu {
            Section("Sort Albums") {
                ForEach(AlbumSort.allCases, id: \.self) { option in
                    Button {
                        if option == sort { ascending.toggle() } else { sort = option; ascending = option.startsAscending }
                    } label: {
                        Text(option.name)
                        if option == sort {
                            Text(option.direction(ascending))
                            Image(systemName: ascending ? "arrow.up" : "arrow.down")
                        }
                    }
                }
            }
        } label: { label() }
        .accessibilityLabel("Sort")
    }
}

enum AlbumSort: String, CaseIterable {
    case year, popularity, title

    static let storageKey = "albumSort", ascendingKey = "albumSortAscending"

    var name: LocalizedStringKey {
        switch self {
        case .year: return "Release Year"
        case .popularity: return "Popularity"
        case .title: return "Alphabetical"
        }
    }

    var startsAscending: Bool { self == .title }   // newest first, most popular first, A to Z

    func direction(_ ascending: Bool) -> LocalizedStringKey {
        switch self {
        case .year: return ascending ? "Oldest first" : "Newest first"
        case .popularity: return ascending ? "Least popular first" : "Most popular first"
        case .title: return ascending ? "A to Z" : "Z to A"
        }
    }

    func sorted(_ albums: [Catalog.Album], ascending: Bool, fans: [String: Int]) -> [Catalog.Album] {
        let byTitle = { (a: Catalog.Album, b: Catalog.Album) in a.title.localizedStandardCompare(b.title) == .orderedAscending }
        switch self {
        case .year:
            return albums.sorted { a, b in
                let (x, y) = (a.year ?? 0, b.year ?? 0)
                return x != y ? (ascending ? x < y : x > y) : byTitle(a, b)
            }
        case .title:
            return albums.sorted { ascending ? byTitle($0, $1) : byTitle($1, $0) }
        case .popularity:
            let count = Dictionary(albums.map { ($0.id, Self.fans(of: $0, in: fans)) }, uniquingKeysWith: { first, _ in first })
            return albums.sorted { a, b in
                switch (count[a.id] ?? nil, count[b.id] ?? nil) {
                case let (x?, y?) where x != y: return ascending ? x < y : x > y
                case (.some, nil): return true    // not on Deezer: last, whichever way
                case (nil, .some): return false
                default: return (a.year ?? 0) > (b.year ?? 0)
                }
            }
        }
    }

    /// Titles as both sides spell them: iTunes adds " - Single" / " - EP", punctuation differs
    /// ("Road to Revolution: Live at…" on iTunes, "Road to Revolution (Live at…)" on Deezer).
    static func key(_ title: String) -> String {
        var title = title
        for suffix in [" - Single", " - EP"] where title.hasSuffix(suffix) { title.removeLast(suffix.count) }
        return title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Fans on Deezer: the same title, else the title without its brackets ("Papercuts (Singles Collection…)" →
    /// "Papercuts"). nil: Deezer doesn't have it. ponytail: an edition without its own Deezer page borrows the
    /// original's fans; good enough for ordering.
    static func fans(of album: Catalog.Album, in fans: [String: Int]) -> Int? {
        if let count = fans[key(album.title)] { return count }
        let bare = album.title.replacingOccurrences(of: #"\s*[(\[][^)\]]*[)\]]"#, with: "", options: .regularExpression)
        return fans[key(bare)]
    }
}

/// The artist's picture from edge to edge, the name on it and a round Play button (when there's something to play).
struct ArtistHero: View {
    let name: String
    let url: String?
    var onPlay: (() -> Void)? = nil

    var body: some View {
        GeometryReader { geometry in
            ArtworkView(url: url, size: geometry.size.width, corner: 0, small: false)
                .frame(width: geometry.size.width, height: 330)
                .clipped()
                .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.3),
                                                 .init(color: .clear, location: 0.55), .init(color: .black.opacity(0.6), location: 1)],
                                        startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 12) {
                        Text(name)
                            .appFont(34, .bold)
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        if let onPlay {
                            Button(action: onPlay) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 20))
                                    .foregroundColor(.accentInk)
                                    .frame(width: 48, height: 48)
                                    .background(Circle().fill(Color.accent))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }
        }
        .frame(height: 330)
    }
}

/// "Popular", Spotify style: the artist's most played songs on Deezer. Yours play from your library; the rest play
/// their preview and have ⊕.
struct PopularTracks: View {
    let artistName: String

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @State private var tracks: [Deezer.Track]

    init(artistName: String) {
        self.artistName = artistName
        _tracks = State(initialValue: Deezer.savedTop.value(artistName) ?? [])   // saved: no wait, no jump
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !tracks.isEmpty {
                Text("Popular")
                    .appFont(22, .bold)
                    .foregroundColor(.fg)
                    .padding(.horizontal, 20)
                    .padding(.top, 22)
                    .padding(.bottom, 4)
                ForEach(tracks) { track in
                    if let mine = library.librarySong(title: track.title, artist: track.artist, album: track.album, duration: track.duration) {
                        Button { player.play([mine]) } label: {
                            ResultRow(title: mine.title, detail: track.album, cover: mine.artworkURL ?? track.cover,
                                      current: player.current?.id == mine.id) { SongStateIcon(song: mine).padding(.trailing, 13) }
                        }
                        .buttonStyle(.plain)
                    } else {
                        DeezerTrackRow(track: track, detail: track.album)
                    }
                }
            }
        }
        .task(id: artistName) {
            tracks = Deezer.savedTop.value(artistName) ?? []
            guard !Deezer.savedTop.isFresh(artistName), let fresh = await Deezer.top(artistNamed: artistName) else { return }
            Deezer.savedTop.save(fresh, for: artistName)
            tracks = fresh
        }
    }
}
