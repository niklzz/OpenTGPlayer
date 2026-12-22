import SwiftUI

/// A release suggested on Home with why. There is no source yet: only fixtures fill it (previews, snapshots);
/// with none, the shelf isn't drawn at all.
struct HomeRecommendation: Identifiable {
    let album: Catalog.Album
    let reason: String
    var tint: Color = .accent
    var id: Int64 { album.id }

    /// None in the app until a source exists; UI scenarios show the examples.
    static var current: [HomeRecommendation] {
        #if DEBUG
        if Fixtures.uiScenario != nil { return Fixtures.recommendations }
        #endif
        return []
    }
}

/// The Home tab (docs/mockups/v3.html, «Главная · порядок и переходы»): a greeting, then eight shelves in this
/// order — Continue Listening, Recently Added, Recommended for You, You Play Often, Your Artists, Your Albums,
/// Playlists, Popular Now. Empty ones aren't drawn. Each title › opens all of it in a grid with its own sort.
struct HomeView: View {
    var openSearch: () -> Void = {}
    var recommendations: [HomeRecommendation] = HomeRecommendation.current
    var loadCharts: () async -> [Catalog.Album] = { await Catalog.charts() }
    var now: () -> Date = Date.init   // snapshot tests pin the hour, or the greeting changes with the clock

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var telegram: TelegramService
    @State private var showSettings = false
    @State private var charts: [Catalog.Album] = []
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject private var requests = RequestStore.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let items = HomeItems(library: library, requests: requests, photos: photos)
        let resume = items.resume()
        // Big text: one card a row, or the names break mid-word.
        let quickColumns = Array(repeating: GridItem(.flexible(), spacing: 9), count: typeSize.isAccessibilitySize ? 1 : 2)
        let recommended = items.recommended(recommendations)
        let popular = items.popular(charts)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(greeting).appFont(26, .bold).foregroundColor(.fg)
                    Spacer()
                    Button { showSettings = true } label: { AccountBadge().frame(width: 44, height: 44) }
                        .accessibilityLabel("Account")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if !resume.isEmpty {
                    shelfTitle(.resume, all: resume)
                    LazyVGrid(columns: quickColumns, spacing: 9) {
                        ForEach(resume.prefix(4)) { item in HomeLink(item: item) { HomeQuickCard(item: item) } }
                    }
                    .padding(.horizontal, 16)
                }
                shelf(.recent, Array(items.recent().prefix(12)))
                if !recommended.isEmpty {
                    shelfTitle(.recommended, all: recommended)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(recommendations) { recommendation in
                                ZoomLink { CatalogAlbumView(album: recommendation.album) } label: {
                                    HomeRecommendationCard(recommendation: recommendation)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                shelf(.frequent, Array(items.frequent().prefix(12)))
                shelf(.artists, Array(items.artists().prefix(10)))
                shelf(.albums, items.albums())
                shelf(.playlists, items.playlists())
                shelf(.popular, Array(popular.prefix(12)), all: popular)
            }
        }
        .background(Color.bg)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
        .refreshable { await library.syncAndWait() }
        .dockSpace()
        .task { if charts.isEmpty { charts = await loadCharts() } }
    }

    private var greeting: LocalizedStringKey {
        switch Calendar.current.component(.hour, from: now()) {
        case 0..<6: return "Good night"
        case 6..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    /// The whole title with its › opens the shelf's grid. `all`: what the grid shows when the shelf can't
    /// build it itself (catalog and suggested albums).
    private func shelfTitle(_ kind: HomeShelf, all: [HomeItem]? = nil) -> some View {
        NavigationLink { HomeShelfPage(shelf: kind, given: kind.fixedItems ? all : nil) } label: {
            HStack(spacing: 5) {
                Text(kind.title).appFont(21, .bold).foregroundColor(.fg)
                Image(systemName: "chevron.right").font(.system(size: 15, weight: .semibold)).foregroundColor(.fg2)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows all")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("shelf-\(kind.rawValue)")
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private func shelf(_ kind: HomeShelf, _ items: [HomeItem], all: [HomeItem]? = nil) -> some View {
        if !items.isEmpty {
            shelfTitle(kind, all: all)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in HomeLink(item: item) { HomeTile(item: item, size: 140) } }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

/// All of one Home shelf in a grid, sorted from the top right corner (each shelf remembers its own sort; shelves
/// in an order of their own — history, charts, suggestions — have no sort).
struct HomeShelfPage: View {
    let shelf: HomeShelf
    var given: [HomeItem]? = nil

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject private var requests = RequestStore.shared
    @AppStorage private var sortRaw: String
    @AppStorage private var ascending: Bool

    init(shelf: HomeShelf, given: [HomeItem]? = nil) {
        self.shelf = shelf
        self.given = given
        let first = shelf.sorts.first ?? .added
        _sortRaw = AppStorage(wrappedValue: first.rawValue, "homeSort.\(shelf.rawValue)")
        _ascending = AppStorage(wrappedValue: first.startsAscending, "homeSortAscending.\(shelf.rawValue)")
    }

    var body: some View {
        let sort = HomeSort(rawValue: sortRaw).flatMap { shelf.sorts.contains($0) ? $0 : nil } ?? shelf.sorts.first
        let source = given ?? HomeItems(library: library, requests: requests, photos: photos).items(shelf)
        let items = sort.map { $0.sorted(source, ascending: ascending) } ?? source
        let width = (UIScreen.main.bounds.width - 32 - 14) / 2
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(shelf.title).appFont(30, .bold).foregroundColor(.fg).padding(.top, 4).padding(.bottom, 14)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("shelfPage-\(shelf.rawValue)")
                if items.isEmpty {
                    Text("Nothing here yet.").appFont(15).foregroundColor(.fg2).padding(.vertical, 20)
                }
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
            if shelf.sorts.count > 1, let sort {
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
                    } label: { Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 18)).frame(width: 44, height: 44) }
                    .accessibilityLabel("Sort")
                    .accessibilityValue(Text(sort.name))
                }
            }
        }
    }
}

enum HomeShelf: String {
    case resume, recent, recommended, frequent, artists, albums, playlists, popular

    var title: LocalizedStringKey {
        switch self {
        case .resume: return "Continue Listening"
        case .recent: return "Recently Added"
        case .recommended: return "Recommended for You"
        case .frequent: return "You Play Often"
        case .artists: return "Your Artists"
        case .albums: return "Your Albums"
        case .playlists: return "Playlists"
        case .popular: return "Popular Now"
        }
    }

    /// The first is the shelf's own order and the page's default; one sort or none: no menu.
    var sorts: [HomeSort] {
        switch self {
        case .recent: return [.added]
        case .artists: return [.albumCount, .title]
        case .albums: return [.artist, .added, .year, .title]
        case .playlists: return [.added, .title]
        case .resume, .recommended, .frequent, .popular: return []
        }
    }

    /// Shelves whose items Home hands to the grid (they come from outside the library).
    var fixedItems: Bool { self == .recommended || self == .popular }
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
        case .resume: return resume()
        case .recent: return recent()
        case .frequent: return frequent()
        case .artists: return artists()
        case .albums: return albums()
        case .playlists: return playlists()
        case .recommended, .popular: return []   // handed over by Home
        }
    }

    /// Collections you listened to through lately, newest first (the listening history keeps 50).
    func resume() -> [HomeItem] { library.listening.recent.compactMap(item) }

    /// Collections by how many full listens they had.
    func frequent() -> [HomeItem] { library.listening.frequent.compactMap(item) }

    /// What's popular in the catalog, in the chart's order; yours open your album.
    func popular(_ charts: [Catalog.Album]) -> [HomeItem] {
        charts.map { catalogItem($0, id: "chart:\($0.id)") }
    }

    /// Suggestions in the order they came.
    func recommended(_ list: [HomeRecommendation]) -> [HomeItem] {
        list.map { catalogItem($0.album, id: "rec:\($0.album.id)") }
    }

    private func catalogItem(_ album: Catalog.Album, id: String) -> HomeItem {
        HomeItem(id: id, title: album.shortTitle, subtitle: album.artist, cover: .art(album.artwork), collection: .all,
                 catalog: album, year: album.year, artist: album.artist)
    }

    /// A collection of the history as a shelf item; nil when it's gone (deleted, hidden).
    private func item(_ collection: SongCollection) -> HomeItem? {
        switch collection {
        case .album(let key): return library.album(key).map(albumItem)
        case .playlist(let id): return library.playlist(id).map(playlistItem)
        case .liked: return likedItem
        case .artist(let id): return library.artist(id).map(artistItem)
        default: return nil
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
        library.artists.map(artistItem).sorted { $0.albumCount > $1.albumCount }
    }

    private func artistItem(_ artist: Artist) -> HomeItem {
        let albums = library.albums(of: artist.id)
        let cover = photos.url(for: artist.name) ?? albums.first?.coverURL ?? library.songs(in: .artist(artist.id)).first?.artworkURL
        return HomeItem(id: "artist:\(artist.id)", title: artist.name, subtitle: String(localized: "Artist"),
                        cover: .art(cover), round: true, collection: .artist(artist.id), albumCount: albums.count)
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
        [likedItem] + HomeSort.added.sorted(library.playlists.map(playlistItem), ascending: false)
    }

    private var likedItem: HomeItem {
        HomeItem(id: "liked", title: String(localized: "Liked Songs"), subtitle: String(localized: "Playlist"),
                 cover: .liked, collection: .liked, added: .infinity)
    }

    private func playlistItem(_ playlist: Playlist) -> HomeItem {
        HomeItem(id: "playlist:\(playlist.id)", title: playlist.name,
                 subtitle: String(localized: "Playlist") + " · " + Format.songCount(playlist.songIds.count),
                 cover: .playlist(playlist), collection: .playlist(playlist.id), added: playlist.createdAt)
    }

    private func libraryAlbums() -> [HomeItem] { library.albums.map(albumItem) }

    private func albumItem(_ album: Album) -> HomeItem {
        let songs = library.songs(in: .album(album.id))
        let artist = library.artist(album.topicId)?.name ?? ""
        return HomeItem(id: "album:\(album.id)", title: album.title, subtitle: artist,
                        cover: .art(album.coverURL ?? songs.first?.artworkURL),
                        state: AlbumState.of(album, library: library, requests: requests), collection: .album(album.id),
                        added: songs.map(\.addedAt).max() ?? 0, year: album.year, artist: artist)
    }
}

struct HomeLink<Label: View>: View {
    let item: HomeItem
    @ViewBuilder let label: () -> Label
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        ZoomLink(zooms: !item.round) {
            if let album = item.catalog {
                CatalogAlbumView(album: album)
            } else {
                switch item.collection {
                case .artist(let id): ArtistView(topicId: id)
                case .album(let key):
                    if let card = library.album(key) { AlbumRouteView(album: card) }
                    else { CollectionDetailView(collection: item.collection) }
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
                .zoomSource(corner: 8)
            VStack(alignment: item.round ? .center : .leading, spacing: 1) {
                Text(item.title).appFont(14, .semibold).foregroundColor(.fg)
                Text(item.state?.caption ?? item.subtitle).appFont(13)
                    .foregroundColor(item.state?.caption == nil ? .fg2 : item.state!.captionColor)
            }
            .lineLimit(1)
            .frame(width: size, alignment: item.round ? .center : .leading)
        }
        .accessibilityElement(children: .combine)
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

/// Continue Listening on Home: a cover and the name on a tinted card, two to a row.
struct HomeQuickCard: View {
    let item: HomeItem

    var body: some View {
        HStack(spacing: 9) {
            Group {
                switch item.cover {
                case .liked: LikedCover(size: 52, corner: 0)
                case .playlist(let playlist): PlaylistCover(playlist: playlist, size: 52, corner: 0)
                case .art(let url): ArtworkView(url: url, size: 52, corner: 0, small: true)
                }
            }
            .clipShape(item.round ? AnyShape(Circle()) : AnyShape(Rectangle()))
            .zoomSource(corner: 0)
            Text(item.title).appFont(13, .semibold).foregroundColor(.fg).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.trailing, 6)
        .frame(minHeight: 52)
        .background(Color.fill)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A suggestion on Home: the cover, why it's suggested, the title and the artist, on a wash of its colour.
struct HomeRecommendationCard: View {
    let recommendation: HomeRecommendation

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: recommendation.album.artwork, size: 88, corner: 10, small: true)
                .zoomSource(corner: 10)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text(recommendation.reason).appFont(12).foregroundColor(.fg).opacity(0.82).lineLimit(2)
                Text(recommendation.album.shortTitle).appFont(18, .bold).foregroundColor(.fg).lineLimit(2)
                Text(recommendation.album.artist).appFont(14).foregroundColor(.fg).opacity(0.84).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 292, alignment: .leading)
        .frame(minHeight: 108)
        .background(LinearGradient(colors: [recommendation.tint.opacity(0.45), Color.fill], startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
