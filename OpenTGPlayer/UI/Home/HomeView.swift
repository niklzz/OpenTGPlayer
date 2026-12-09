import SwiftUI

/// The Home tab (v2 prototype): a greeting, then shelves of your own library; each shelf's title › opens all of it
/// (docs/mockups/home-shelf-links.html). Last, "Not in Your Library": what's popular in the catalog now that you
/// don't have, with Add.
struct HomeView: View {
    var openSearch: () -> Void = {}

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var telegram: TelegramService
    @State private var showSettings = false
    @State private var charts: [Catalog.Album] = []
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        let items = HomeItems(library: library, requests: requests, photos: photos)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(greeting).font(.system(size: 26, weight: .bold)).foregroundColor(.fg)
                    Spacer()
                    Button { showSettings = true } label: { AccountBadge() }
                        .accessibilityLabel("Account")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                shelf(.recent, Array(items.recent().prefix(12)))
                shelf(.artists, Array(items.artists().prefix(10)))
                shelf(.albums, items.albums())
                shelf(.playlists, items.playlists())
                notInLibrary
            }
        }
        .background(Color.bg)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
        .refreshable { await library.syncAndWait() }
        .dockSpace()
        .task { if charts.isEmpty { charts = await Catalog.charts() } }
    }

    @ViewBuilder
    private var notInLibrary: some View {
        let missing = charts.filter { library.ownedAlbum($0) == nil }.prefix(10)
        if !missing.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text("Not in Your Library").font(.system(size: 21, weight: .bold)).foregroundColor(.fg)
                Spacer()
                Button("Search", action: openSearch).font(.system(size: 14, weight: .semibold)).foregroundColor(.fg2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(missing)) { album in CatalogAlbumCard(album: album, width: 140) }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var greeting: LocalizedStringKey {
        switch Calendar.current.component(.hour, from: Date()) {
        case 0..<6: return "Good night"
        case 6..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    @ViewBuilder
    private func shelf(_ kind: HomeShelf, _ items: [HomeItem]) -> some View {
        if !items.isEmpty {
            NavigationLink { HomeShelfPage(shelf: kind) } label: {
                HStack(spacing: 5) {
                    Text(kind.title).font(.system(size: 21, weight: .bold)).foregroundColor(.fg)
                    Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold)).foregroundColor(.fg2)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in HomeLink(item: item) { HomeTile(item: item, size: 140) } }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

/// All of one Home shelf in a grid, sorted from the top right corner (each shelf remembers its own sort).
struct HomeShelfPage: View {
    let shelf: HomeShelf

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject private var requests = RequestStore.shared
    @AppStorage private var sortRaw: String
    @AppStorage private var ascending: Bool

    init(shelf: HomeShelf) {
        self.shelf = shelf
        _sortRaw = AppStorage(wrappedValue: shelf.sorts[0].rawValue, "homeSort.\(shelf.rawValue)")
        _ascending = AppStorage(wrappedValue: shelf.sorts[0].startsAscending, "homeSortAscending.\(shelf.rawValue)")
    }

    var body: some View {
        let sort = HomeSort(rawValue: sortRaw).flatMap { shelf.sorts.contains($0) ? $0 : nil } ?? shelf.sorts[0]
        let items = sort.sorted(HomeItems(library: library, requests: requests, photos: photos).items(shelf), ascending: ascending)
        let width = (UIScreen.main.bounds.width - 32 - 14) / 2
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(shelf.title).font(.system(size: 30, weight: .bold)).foregroundColor(.fg).padding(.top, 4).padding(.bottom, 14)
                LazyVGrid(columns: [GridItem(.fixed(width), spacing: 14), GridItem(.fixed(width))], alignment: .leading, spacing: 18) {
                    ForEach(items) { item in HomeLink(item: item) { HomeTile(item: item, size: width) } }
                }
            }
            .padding(.horizontal, 16)
        }
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .dockSpace()
        .toolbar {
            if shelf.sorts.count > 1 {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Section("Sort") {
                            ForEach(shelf.sorts, id: \.self) { option in
                                Button {
                                    if option == sort { ascending.toggle() } else { sortRaw = option.rawValue; ascending = option.startsAscending }
                                } label: {
                                    Text(option.name)
                                    if option == sort {
                                        Text(option.direction(ascending))
                                        Image(systemName: ascending ? "arrow.up" : "arrow.down")
                                    }
                                }
                            }
                        }
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 18)) }
                    .accessibilityLabel("Sort")
                }
            }
        }
    }
}

enum HomeShelf: String {
    case recent, artists, albums, playlists

    var title: LocalizedStringKey {
        switch self {
        case .recent: return "Recently Added"
        case .artists: return "Your Artists"
        case .albums: return "Your Albums"
        case .playlists: return "Playlists"
        }
    }

    /// The first is the shelf's own order and the page's default; one sort only: no menu.
    var sorts: [HomeSort] {
        switch self {
        case .recent: return [.added]
        case .artists: return [.albumCount, .title]
        case .albums: return [.artist, .added, .year, .title]
        case .playlists: return [.added, .title]
        }
    }
}

enum HomeSort: String {
    case added, year, title, artist, albumCount

    var name: LocalizedStringKey {
        switch self {
        case .added: return "Recently Added"
        case .year: return "Release Year"
        case .title: return "Alphabetical"
        case .artist: return "By Artist"
        case .albumCount: return "Most Albums"
        }
    }

    var startsAscending: Bool { self == .title || self == .artist }

    func direction(_ ascending: Bool) -> LocalizedStringKey {
        switch self {
        case .added, .year: return ascending ? "Oldest first" : "Newest first"
        case .title, .artist: return ascending ? "A to Z" : "Z to A"
        case .albumCount: return ascending ? "Fewest first" : "Most first"
        }
    }

    /// Pinned items (Liked Songs, albums still arriving) stay first whichever way.
    func sorted(_ items: [HomeItem], ascending: Bool) -> [HomeItem] {
        let pinned = items.filter { $0.added == .infinity }
        let order: (HomeItem, HomeItem) -> Bool = { a, b in
            switch self {
            case .added: return a.added < b.added
            case .year: return (a.year ?? 0, a.title) < (b.year ?? 0, b.title)
            case .title: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .artist:
                let byArtist = a.artist.localizedStandardCompare(b.artist)
                return byArtist == .orderedSame ? (a.year ?? 0) < (b.year ?? 0) : byArtist == .orderedAscending
            case .albumCount: return a.albumCount < b.albumCount
            }
        }
        let rest = items.filter { $0.added != .infinity }.sorted { ascending ? order($0, $1) : order($1, $0) }
        return pinned + rest
    }
}

/// What a Home shelf holds.
struct HomeItem: Identifiable {
    enum Cover { case art(String?), liked, playlist(Playlist) }
    let id: String
    let title: String
    let subtitle: String
    let cover: Cover
    var round = false
    var state: AlbumState? = nil
    let collection: SongCollection
    var catalog: Catalog.Album? = nil   // an album asked for or liked that isn't in the library: opens its catalog page
    var added: Double = 0               // newest song or creation time; .infinity pins it first
    var year: Int? = nil
    var artist = ""
    var albumCount = 0
}

/// Builds the shelves' items from the library; the shelves cut them short, their pages show them all.
@MainActor
struct HomeItems {
    let library: LibraryStore
    let requests: RequestStore
    let photos: ArtistPhotos

    func items(_ shelf: HomeShelf) -> [HomeItem] {
        switch shelf {
        case .recent: return recent()
        case .artists: return artists()
        case .albums: return albums()
        case .playlists: return playlists()
        }
    }

    /// Albums and playlists, newest first: an album is as new as its newest song. Albums your server is still
    /// adding come first, with their progress — also the ones that have no song in the library yet.
    func recent() -> [HomeItem] {
        let arriving: [HomeItem] = requests.recent
            .filter { request in
                request.itunesTrack == nil && request.status != .done && !library.albums.contains { $0.itunesId == request.itunesAlbum }
            }
            .map { request in
                let state: AlbumState = request.status == .failed ? .failed
                    : request.status == .working ? .adding(have: 0, of: request.total) : .waiting
                return HomeItem(id: "request:\(request.id)", title: request.title, subtitle: request.subtitle, cover: .art(request.artwork),
                                state: state, collection: .all,
                                catalog: Catalog.Album(id: request.itunesAlbum, title: request.title, artist: request.subtitle, artistId: 0,
                                                       year: nil, count: request.total, artwork: request.artwork, link: nil),
                                added: .infinity)
            }
        let albums = libraryAlbums().map { album -> HomeItem in
            var item = album
            if case .adding? = item.state { item.added = .infinity }
            if item.state == .waiting || item.state == .failed { item.added = .infinity }
            return item
        }
        return HomeSort.added.sorted(arriving + albums + library.playlists.map(playlistItem), ascending: false)
    }

    func artists() -> [HomeItem] {
        library.artists
            .map { artist in
                let albums = library.albums(of: artist.id)
                let cover = photos.url(for: artist.name) ?? albums.first?.coverURL ?? library.songs(in: .artist(artist.id)).first?.artworkURL
                return HomeItem(id: "artist:\(artist.id)", title: artist.name, subtitle: String(localized: "Artist"),
                                cover: .art(cover), round: true, collection: .artist(artist.id), albumCount: albums.count)
            }
            .sorted { $0.albumCount > $1.albumCount }
    }

    /// Every album of yours, by artist and then year, and the ones liked in the catalog (no badge: not in TG yet).
    func albums() -> [HomeItem] {
        let liked: [HomeItem] = library.likedCatalog.filter { library.ownedAlbum($0) == nil }.map { album in
            HomeItem(id: "liked:\(album.id)", title: album.shortTitle, subtitle: album.artist, cover: .art(album.artwork),
                     collection: .all, catalog: album, year: album.year, artist: album.artist)
        }
        return HomeSort.artist.sorted(libraryAlbums(), ascending: true) + liked
    }

    func playlists() -> [HomeItem] {
        let liked = HomeItem(id: "liked", title: String(localized: "Liked Songs"), subtitle: String(localized: "Playlist"),
                             cover: .liked, collection: .liked, added: .infinity)
        return [liked] + HomeSort.added.sorted(library.playlists.map(playlistItem), ascending: false)
    }

    private func playlistItem(_ playlist: Playlist) -> HomeItem {
        HomeItem(id: "playlist:\(playlist.id)", title: playlist.name,
                 subtitle: String(localized: "Playlist") + " · " + Format.songCount(playlist.songIds.count),
                 cover: .playlist(playlist), collection: .playlist(playlist.id), added: playlist.createdAt)
    }

    private func libraryAlbums() -> [HomeItem] {
        library.albums.map { album in
            let songs = library.songs(in: .album(album.id))
            let artist = library.artist(album.topicId)?.name ?? ""
            return HomeItem(id: "album:\(album.id)", title: album.title, subtitle: artist,
                            cover: .art(album.coverURL ?? songs.first?.artworkURL),
                            state: AlbumState.of(album, library: library, requests: requests), collection: .album(album.id),
                            added: songs.map(\.addedAt).max() ?? 0, year: album.year, artist: artist)
        }
    }
}

struct HomeLink<Label: View>: View {
    let item: HomeItem
    @ViewBuilder let label: () -> Label

    var body: some View {
        NavigationLink {
            if let album = item.catalog {
                CatalogAlbumView(album: album)
            } else {
                switch item.collection {
                case .artist(let id): ArtistView(topicId: id)
                default: CollectionDetailView(collection: item.collection)
                }
            }
        } label: { label() }
        .buttonStyle(.plain)
    }
}

struct HomeTile: View {
    let item: HomeItem
    let size: CGFloat

    var body: some View {
        VStack(alignment: item.round ? .center : .leading, spacing: 8) {
            cover
                .overlay(alignment: .bottomTrailing) {
                    if let state = item.state { AlbumBadge(state: state).padding(5) }
                }
            VStack(alignment: item.round ? .center : .leading, spacing: 1) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundColor(.fg)
                Text(item.state?.caption ?? item.subtitle).font(.system(size: 13))
                    .foregroundColor(item.state?.caption == nil ? .fg2 : item.state!.captionColor)
            }
            .lineLimit(1)
            .frame(width: size, alignment: item.round ? .center : .leading)
        }
    }

    @ViewBuilder
    private var cover: some View {
        switch item.cover {
        case .liked: LikedCover(size: size, corner: 8)
        case .playlist(let playlist): PlaylistCover(playlist: playlist, size: size, corner: 8)
        case .art(let url): ArtworkView(url: url, size: size, corner: item.round ? size / 2 : 8, small: size < 100)
        }
    }
}
