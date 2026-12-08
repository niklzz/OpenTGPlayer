import SwiftUI

/// An artist of the storage (a topic), v2 prototype: the picture from edge to edge, the whole discography from the
/// catalog (yours marked and opening in your library, the rest in the catalog to request), then the songs.
struct ArtistView: View {
    let topicId: Int64

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @State private var playlistTarget: Song?
    @State private var catalog: [Catalog.Album] = []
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
                           onPlay: songs.isEmpty ? nil : { player.play(songs) })

                Text([mine.isEmpty ? nil : String(localized: "\(mine.count) albums"), Format.songCount(songs.count)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundColor(.fg2)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                PopularTracks(artistName: name)

                if !shelves.yours.isEmpty || !shelves.onlyMine.isEmpty {
                    ArtistShelf(title: "In Your Library") {
                        ForEach(shelves.yours) { album in CatalogAlbumLink(album: album).frame(width: 150) }
                        ForEach(shelves.onlyMine) { album in
                            NavigationLink { CollectionDetailView(collection: .album(album.id)) } label: { tile(album) }
                                .buttonStyle(.plain)
                                .contextMenu { albumMenu(album) }
                                .frame(width: 150)
                        }
                    }
                }
                if !shelves.albums.isEmpty {
                    ArtistShelf(title: "Albums") { ForEach(shelves.albums) { album in CatalogAlbumLink(album: album).frame(width: 150) } }
                }
                if !shelves.singles.isEmpty {
                    ArtistShelf(title: "Singles & EPs") { ForEach(shelves.singles) { album in CatalogAlbumLink(album: album).frame(width: 150) } }
                }
                if loading { HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 20) }

                if !songs.isEmpty {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Your Songs").font(.system(size: 22, weight: .bold)).foregroundColor(.fg)
                        Spacer()
                        Button("Shuffle") { player.playShuffled(songs) }
                            .font(.system(size: 15))
                            .foregroundColor(.accent)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 26)
                    .padding(.bottom, 6)
                    LazyVStack(spacing: 0) {
                        ForEach(Array(songs.prefix(10).enumerated()), id: \.element.id) { offset, song in
                            Button { player.play(songs, startAt: offset) } label: {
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
                            Text("All Songs (\(songs.count))").font(.system(size: 15)).foregroundColor(.accent)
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
                        Button { player.playShuffled(songs) } label: { Label("Shuffle", systemImage: "shuffle") }
                        Divider()
                    }
                    Button(role: .destructive) { removing = true } label: { Label("Remove from Library…", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.35)))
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
        defer { loading = false }
        guard let name = library.artist(topicId)?.name, let artist = await Catalog.findArtist(named: name) else { return }
        catalog = (try? await Catalog.artistAlbums(artist.id)) ?? []
    }

    @ViewBuilder
    private func albumMenu(_ album: Album) -> some View {
        let tracks = library.songs(in: .album(album.id))
        Button { player.play(tracks) } label: { Label("Play", systemImage: "play.fill") }
        Button { player.playShuffled(tracks) } label: { Label("Shuffle", systemImage: "shuffle") }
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
            Text(album.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.fg)
                .lineLimit(1)
                .padding(.top, 7)
            if let state, let caption = state.caption {
                Text(caption).font(.system(size: 12)).foregroundColor(state.captionColor).lineLimit(1)
            } else {
                Text([album.kind == "album" ? nil : album.kind.capitalized, album.year.map(String.init)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundColor(Color.fg2)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// An artist's discography split for their page: what you have or asked for first (arriving and failed ones at the
/// front), then the rest of the albums, then singles and EPs.
struct ArtistShelves {
    var yours: [Catalog.Album] = []
    var onlyMine: [Album] = []   // your albums the catalog didn't match
    var albums: [Catalog.Album] = []
    var singles: [Catalog.Album] = []

    @MainActor init(catalog: [Catalog.Album], mine: [Album], library: LibraryStore, requests: RequestStore) {
        var busy: [Catalog.Album] = [], have: [Catalog.Album] = [], rest: [Catalog.Album] = []
        for album in catalog {
            switch CatalogAlbumStatus.of(album, library: library, requests: requests) {
            case .waiting, .adding, .failed: busy.append(album)
            case .inLibrary, .partial: have.append(album)
            case .none: rest.append(album)
            }
        }
        yours = busy + have
        let matched = Set(catalog.compactMap { library.ownedAlbum($0)?.id })
        onlyMine = mine.filter { !matched.contains($0.id) }
        albums = rest.filter { $0.kind == "album" }
        singles = rest.filter { $0.kind != "album" }
    }
}

struct ArtistShelf<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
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
                            .font(.system(size: 34, weight: .bold))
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
        _tracks = State(initialValue: Deezer.SavedTop.tracks(artistName) ?? [])   // saved: no wait, no jump
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !tracks.isEmpty {
                Text("Popular")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.fg)
                    .padding(.horizontal, 20)
                    .padding(.top, 22)
                    .padding(.bottom, 4)
                ForEach(tracks) { track in
                    if let mine = library.librarySong(title: track.title, artist: track.artist, duration: track.duration) {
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
            tracks = Deezer.SavedTop.tracks(artistName) ?? []
            guard !Deezer.SavedTop.isFresh(artistName), let fresh = await Deezer.top(artistNamed: artistName) else { return }
            Deezer.SavedTop.save(fresh, for: artistName)
            tracks = fresh
        }
    }
}
