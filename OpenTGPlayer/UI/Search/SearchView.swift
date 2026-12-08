import SwiftUI

/// Search, Spotify style: what you're probably typing as suggestions, then one list — the top artist, songs,
/// albums — from Deezer (it searches word starts by popularity and has artist photos), your library's own first.
/// What isn't yours has ⊕: your server fetches it (matched to iTunes on the tap). With no query: your artists
/// as shortcuts and what's popular now.
struct SearchView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var preview = PreviewPlayer.shared
    @ObservedObject private var photos = ArtistPhotos.shared
    @State private var query = ""
    @State private var playlistTarget: Song?
    @State private var found = Deezer.Results()
    @FocusState private var typing: Bool
    @State private var searching = false
    @State private var catalogFailed = false
    @State private var charts: [Catalog.Album] = []

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !typing && trimmed.isEmpty {
                    Text("Search").font(.system(size: 34, weight: .bold)).foregroundColor(.fg)
                        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 12)
                }
                searchField.padding(.horizontal, 16).padding(.top, 6)
                if trimmed.isEmpty {
                    Text("The world catalog. Not in your library? Tap ⊕ and your home server fetches it.")
                        .font(.system(size: 12)).foregroundColor(.fg2)
                        .padding(.horizontal, 22).padding(.top, 8)
                    start
                } else {
                    results(trimmed)
                }
            }
            .animation(.easeOut(duration: 0.2), value: typing)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.bg)
        .toolbar(.hidden, for: .navigationBar)
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .task(id: trimmed) { await searchCatalog(trimmed) }
        .task { if charts.isEmpty { charts = await Catalog.charts() } }
        .onDisappear { PreviewPlayer.shared.stop() }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold))
                TextField("Artists, songs, albums", text: $query)
                    .font(.system(size: 17))
                    .foregroundColor(.fg)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($typing)
                    .onSubmit { typing = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.fg3) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                }
            }
            .foregroundColor(.fg2)
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Capsule().fill(Color.fill))
            if typing || !query.isEmpty {
                Button("Cancel") {
                    query = ""
                    typing = false
                }
                .font(.system(size: 16))
                .foregroundColor(.fg)
                .buttonStyle(.plain)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    // MARK: No query

    @ViewBuilder
    private var start: some View {
        let shortcuts = library.artists.prefix(6)
        if !shortcuts.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(shortcuts) { artist in
                        Button(artist.name) { query = artist.name }
                            .font(.system(size: 14))
                            .foregroundColor(.fg)
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .background(Capsule().fill(Color.fill))
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 14)
        }
        if !charts.isEmpty {
            Text("Popular Now").font(.system(size: 22, weight: .bold)).foregroundColor(.fg)
                .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 12)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 20) {
                ForEach(charts.prefix(12)) { album in CatalogAlbumCard(album: album) }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: Results

    @ViewBuilder
    private func results(_ term: String) -> some View {
        let key = CatalogMatch.key(term)
        let mineArtists = library.artists.filter { CatalogMatch.key($0.name).hasPrefix(key) || $0.name.localizedCaseInsensitiveContains(term) }
        let mineKeys = Set(mineArtists.map { CatalogMatch.key($0.name) })
        let artists = found.artists.filter { !mineKeys.contains(CatalogMatch.key($0.name)) }
        let top = artists.first
        let songs = Array(library.songs(sortedBy: .recent, matching: term).prefix(3))
        let songIds = Set(songs.map(\.id))
        let currentId = player.current?.id

        if typing {
            ForEach(found.suggestions(for: term), id: \.self) { suggestion in
                HStack(spacing: 16) {
                    Image(systemName: "magnifyingglass").font(.system(size: 19)).foregroundColor(.fg)
                    Text(suggestion).font(.system(size: 17)).foregroundColor(.fg2).lineLimit(1)
                    Spacer()
                    Button { query = suggestion + " " } label: {
                        Image(systemName: "arrow.up.left").font(.system(size: 17)).foregroundColor(.fg2).frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fill in")
                }
                .padding(.horizontal, 20)
                .frame(height: 50)
                .contentShape(Rectangle())
                .onTapGesture {
                    query = suggestion
                    typing = false
                }
            }
            Spacer().frame(height: 10)
        }

        ForEach(mineArtists.prefix(3)) { artist in
            NavigationLink { ArtistView(topicId: artist.id) } label: {
                ResultRow(title: artist.name, detail: String(localized: "Artist · in your library"), detailColor: .accent,
                          cover: photos.url(for: artist.name), round: true)
            }
            .buttonStyle(.plain)
        }
        if let top {
            NavigationLink { CatalogArtistView(name: top.name, photo: top.picture) } label: {
                ResultRow(title: top.name, detail: String(localized: "Artist"), cover: top.picture, round: true)
            }
            .buttonStyle(.plain)
        }
        ForEach(Array(songs.enumerated()), id: \.element.id) { offset, song in
            Button { player.play(songs, startAt: offset) } label: {
                ResultRow(title: song.title, detail: String(localized: "Song · \(song.displayArtist)"), cover: song.artworkURL,
                          current: song.id == currentId) { SongStateIcon(song: song) }
            }
            .buttonStyle(.plain)
            .contextMenu { SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }) }
        }
        ForEach(found.tracks.prefix(8)) { track in
            if let mine = library.librarySong(title: track.title, artist: track.artist, duration: track.duration) {
                if !songIds.contains(mine.id) {
                    Button { player.play([mine]) } label: {
                        ResultRow(title: mine.title, detail: String(localized: "Song · \(mine.displayArtist)"), cover: mine.artworkURL,
                                  current: mine.id == currentId) { SongStateIcon(song: mine) }
                    }
                    .buttonStyle(.plain)
                }
            } else {
                DeezerTrackRow(track: track)
            }
        }
        ForEach(found.albums.prefix(6)) { album in albumRow(album) }
        ForEach(artists.dropFirst().filter { $0.fans >= 1000 }.prefix(3)) { artist in
            NavigationLink { CatalogArtistView(name: artist.name, photo: artist.picture) } label: {
                ResultRow(title: artist.name, detail: String(localized: "Artist"), cover: artist.picture, round: true)
            }
            .buttonStyle(.plain)
        }

        if searching && found.tracks.isEmpty && found.artists.isEmpty {
            HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 30)
        } else if catalogFailed {
            message(String(localized: "The catalog didn't answer. Check the connection."))
        } else if !searching && found.tracks.isEmpty && found.albums.isEmpty && found.artists.isEmpty && songs.isEmpty && mineArtists.isEmpty {
            message(String(localized: "Nothing found in the catalog"))
        }
    }


    private func albumRow(_ album: Deezer.Album) -> some View {
        let mine = library.albums.first { CatalogMatch.key($0.title) == CatalogMatch.key(album.title)
            && CatalogMatch.key(library.artist($0.topicId)?.name ?? "") == CatalogMatch.key(album.artist) }
        let request = requests.requests.first { $0.itunesTrack == nil && CatalogMatch.key($0.title) == CatalogMatch.key(album.title)
            && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(album.artist)) }
        let kind = album.kind == "single" ? String(localized: "Single") : album.kind == "ep" ? "EP" : String(localized: "Album")
        return HStack(spacing: 0) {
            NavigationLink {
                if let mine { CollectionDetailView(collection: .album(mine.id)) } else { MatchedAlbumView(album: album) }
            } label: {
                ResultRow(title: album.title, detail: "\(kind) · \(album.artist)", cover: album.cover)
            }
            .buttonStyle(.plain)
            if mine != nil {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).foregroundColor(.accent)
                    .frame(width: 44, height: 44).padding(.trailing, 12).accessibilityLabel("In your library")
            } else {
                RequestButton(status: request?.status) {
                    if let request, request.status == .failed { requests.retry(request) } else { add(album) }
                }
                .padding(.trailing, 12)
            }
        }
    }

    // MARK: Asking the server

    private func add(_ album: Deezer.Album) {
        Task {
            if let match = await Catalog.itunesAlbum(title: album.title, artist: album.artist) {
                requests.request(album: match)
            } else {
                ToastCenter.shared.show(.failed, String(localized: "Not found in the catalog"), "\(album.title) · \(album.artist)")
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundColor(.fg2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 40)
    }

    private func searchCatalog(_ term: String) async {
        catalogFailed = false
        guard !term.isEmpty else {
            found = Deezer.Results()
            return
        }
        try? await Task.sleep(nanoseconds: 250_000_000)  // typing: only the last query goes out
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let results = try await Deezer.search(term)
            if !Task.isCancelled { found = results }
        } catch {
            if !Task.isCancelled { catalogFailed = true }
        }
    }
}

/// One line of search results, Spotify style: cover (round for an artist), title, "Kind · artist", then the action.
struct ResultRow<Trailing: View>: View {
    let title: String
    let detail: String
    var detailColor: Color = .fg2
    let cover: String?
    var round = false
    var current = false
    @ViewBuilder var trailing: () -> Trailing

    init(title: String, detail: String, detailColor: Color = .fg2, cover: String?, round: Bool = false, current: Bool = false,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title; self.detail = detail; self.detailColor = detailColor; self.cover = cover
        self.round = round; self.current = current; self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: cover, size: 56, corner: round ? 28 : 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17)).foregroundColor(current ? .accent : .fg).lineLimit(1)
                Text(detail).font(.system(size: 14)).foregroundColor(detailColor).lineLimit(1)
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(height: 68)
        .contentShape(Rectangle())
    }
}

/// A Deezer song that isn't yours: tap plays its preview, ⊕ asks your server for it (only it, or its whole album).
struct DeezerTrackRow: View {
    let track: Deezer.Track
    var detail: String? = nil   // instead of "Song · artist", e.g. the album on an artist's page

    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var preview = PreviewPlayer.shared
    @State private var asking = false

    var body: some View {
        let request = requests.requests.first { $0.itunesTrack != nil && CatalogMatch.key($0.title) == CatalogMatch.key(track.title)
            && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(track.artist)) }
        HStack(spacing: 0) {
            Button { preview.toggle(track.catalogTrack) } label: {
                ResultRow(title: track.title, detail: detail ?? String(localized: "Song · \(track.artist)"), cover: track.cover,
                          current: preview.currentId == track.catalogTrack.id)
            }
            .buttonStyle(.plain)
            RequestButton(status: request?.status) {
                if let request, request.status == .failed { requests.retry(request) } else { asking = true }
            }
            .padding(.trailing, 12)
        }
        .confirmationDialog("Add “\(track.title)” to TG Library", isPresented: $asking, titleVisibility: .visible) {
            Button("Only This Song") { add(wholeAlbum: false) }
            Button("The Whole Album") { add(wholeAlbum: true) }
        } message: {
            Text("Your server gets it into your library.")
        }
    }

    private func add(wholeAlbum: Bool) {
        Task {
            guard let match = await Catalog.itunesTrack(title: track.title, artist: track.artist, duration: track.duration) else {
                ToastCenter.shared.show(.failed, String(localized: "Not found in the catalog"), "\(track.title) · \(track.artist)")
                return
            }
            if wholeAlbum, let (album, _) = try? await Catalog.album(match.albumId) {
                requests.request(album: album)
            } else {
                requests.request(track: match)
            }
        }
    }
}

/// ⊕, or how the request is doing: a clock while it waits, a spinner while the server works, ✓ done, ⚠︎ to retry.
struct RequestButton: View {
    let status: RequestStore.Status?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                switch status {
                case .sending?, .queued?: Image(systemName: "clock").foregroundColor(.fg2)
                case .working?: ProgressView()
                case .done?: Image(systemName: "checkmark.circle.fill").foregroundColor(.accent)
                case .failed?: Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.red)
                case nil: Image(systemName: "plus.circle").foregroundColor(.fg2)
                }
            }
            .font(.system(size: 25))
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(status != nil && status != .failed)
        .accessibilityLabel("Add to TG Library")
    }
}
