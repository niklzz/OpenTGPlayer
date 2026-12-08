import SwiftUI

/// The Home tab (v2 prototype): a greeting, then shelves of your own library.
/// Last, "Not in Your Library": what's popular in the catalog now that you don't have, with Add.
struct HomeView: View {
    var openSearch: () -> Void = {}

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var telegram: TelegramService
    @State private var showSettings = false
    @State private var charts: [Catalog.Album] = []
    @ObservedObject private var photos = ArtistPhotos.shared
    @ObservedObject private var requests = RequestStore.shared

    private struct Item: Identifiable {
        enum Cover { case art(String?), liked, playlist(Playlist) }
        let id: String
        let title: String
        let subtitle: String
        let cover: Cover
        var round = false
        var state: AlbumState? = nil
        let collection: SongCollection
        var catalog: Catalog.Album? = nil   // an album asked for that isn't in the library yet: opens its catalog page
    }

    var body: some View {
        let recent = recentItems()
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


                shelf("Recently Added", recent)
                shelf("Your Artists", artistItems())
                shelf("Your Albums", albumItems())
                shelf("Playlists", playlistItems())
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

    // MARK: Items

    private var likedItem: Item {
        Item(id: "liked", title: String(localized: "Liked Songs"), subtitle: String(localized: "Playlist"), cover: .liked, collection: .liked)
    }

    private func playlistItem(_ playlist: Playlist) -> Item {
        Item(id: "playlist:\(playlist.id)", title: playlist.name,
             subtitle: String(localized: "Playlist") + " · " + Format.songCount(playlist.songIds.count),
             cover: .playlist(playlist), collection: .playlist(playlist.id))
    }

    /// Albums and playlists, newest first: an album is as new as its newest song. Albums your server is still
    /// adding come first, with their progress — also the ones that have no song in the library yet.
    private func recentItems() -> [Item] {
        var newest: [String: Double] = [:]
        for song in library.songs { if let key = song.albumKey { newest[key] = max(newest[key] ?? 0, song.addedAt) } }
        let albums: [(Double, Item)] = library.albums.map { album in
            let artist = library.artist(album.topicId)?.name ?? ""
            let cover = album.coverURL ?? library.songs(in: .album(album.id)).first?.artworkURL
            let state = AlbumState.of(album, library: library, requests: requests)
            let busy: Bool = { if case .adding = state { return true }; return state == .waiting || state == .failed }()
            return (busy ? .infinity : newest[album.id] ?? 0,
                    Item(id: "album:\(album.id)", title: album.title, subtitle: artist, cover: .art(cover), state: state,
                         collection: .album(album.id)))
        }
        let arriving: [(Double, Item)] = requests.recent
            .filter { request in
                request.itunesTrack == nil && request.status != .done && !library.albums.contains { $0.itunesId == request.itunesAlbum }
            }
            .map { request in
                let state: AlbumState = request.status == .failed ? .failed
                    : request.status == .working ? .adding(have: 0, of: request.total) : .waiting
                return (.infinity, Item(id: "request:\(request.id)", title: request.title, subtitle: request.subtitle, cover: .art(request.artwork),
                                        state: state, collection: .all,
                                        catalog: Catalog.Album(id: request.itunesAlbum, title: request.title, artist: request.subtitle, artistId: 0,
                                                               year: nil, count: request.total, artwork: request.artwork, link: nil)))
            }
        let playlists = library.playlists.map { ($0.createdAt, playlistItem($0)) }
        return (arriving + albums + playlists).sorted { $0.0 > $1.0 }.prefix(12).map(\.1)
    }


    private func artistItems() -> [Item] {
        library.artists
            .sorted { library.albums(of: $0.id).count > library.albums(of: $1.id).count }
            .prefix(10)
            .map { artist in
                let cover = photos.url(for: artist.name) ?? library.albums(of: artist.id).first?.coverURL
                    ?? library.songs(in: .artist(artist.id)).first?.artworkURL
                return Item(id: "artist:\(artist.id)", title: artist.name, subtitle: String(localized: "Artist"),
                            cover: .art(cover), round: true, collection: .artist(artist.id))
            }
    }

    /// Every album of yours, by artist and then year, and the ones liked in the catalog (no badge: not in TG yet).
    private func albumItems() -> [Item] {
        func artistName(_ album: Album) -> String { library.artist(album.topicId)?.name ?? "" }
        func before(_ a: Album, _ b: Album) -> Bool {
            let order = artistName(a).localizedCaseInsensitiveCompare(artistName(b))
            if order != .orderedSame { return order == .orderedAscending }
            return (a.year ?? 0) < (b.year ?? 0)
        }
        let mine: [Item] = library.albums.sorted(by: before).map { album in
            let cover = album.coverURL ?? library.songs(in: .album(album.id)).first?.artworkURL
            return Item(id: "album:\(album.id)", title: album.title, subtitle: artistName(album), cover: .art(cover),
                        state: AlbumState.of(album, library: library, requests: requests), collection: .album(album.id))
        }
        let liked: [Item] = library.likedCatalog.filter { library.ownedAlbum($0) == nil }.map { album in
            Item(id: "liked:\(album.id)", title: album.shortTitle, subtitle: album.artist, cover: .art(album.artwork),
                 collection: .all, catalog: album)
        }
        return mine + liked
    }

    private func playlistItems() -> [Item] {
        [likedItem] + library.playlists.sorted { $0.createdAt > $1.createdAt }.map(playlistItem)
    }

    // MARK: Views

    private func link<Label: View>(_ item: Item, @ViewBuilder label: () -> Label) -> some View {
        NavigationLink {
            if let album = item.catalog {
                CatalogAlbumDestination(album: album)
            } else {
                switch item.collection {
                case .artist(let id): ArtistView(topicId: id)
                default: CollectionDetailView(collection: item.collection)
                }
            }
        } label: { label() }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func cover(_ item: Item, size: CGFloat, corner: CGFloat) -> some View {
        switch item.cover {
        case .liked: LikedCover(size: size, corner: corner)
        case .playlist(let playlist): PlaylistCover(playlist: playlist, size: size, corner: corner)
        case .art(let url): ArtworkView(url: url, size: size, corner: item.round ? size / 2 : corner, small: size < 100)
        }
    }


    @ViewBuilder
    private func shelf(_ title: LocalizedStringKey, _ items: [Item]) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .foregroundColor(.fg)
                .padding(.horizontal, 16)
                .padding(.top, 28)
                .padding(.bottom, 12)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        link(item) {
                            VStack(alignment: item.round ? .center : .leading, spacing: 8) {
                                cover(item, size: 140, corner: 8)
                                    .overlay(alignment: .bottomTrailing) {
                                        if let state = item.state { AlbumBadge(state: state).padding(5) }
                                    }
                                VStack(alignment: item.round ? .center : .leading, spacing: 1) {
                                    Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundColor(.fg)
                                    Text(item.state?.caption ?? item.subtitle).font(.system(size: 13))
                                        .foregroundColor(item.state?.caption == nil ? .fg2 : item.state!.captionColor)
                                }
                                .lineLimit(1)
                                .frame(width: 140, alignment: item.round ? .center : .leading)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}
