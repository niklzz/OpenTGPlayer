import SwiftUI

/// What a search shows: everything (a short list of your own, then the catalog), only your library (works
/// without a connection), or one kind from both.
enum SearchScope: String, CaseIterable {
    case all = "All", mine = "Mine", songs = "Songs", albums = "Albums", artists = "Artists"
}

/// Search, Spotify style: what you're probably typing as suggestions, then one list — the top artist, songs,
/// albums — from Deezer (it searches word starts by popularity and has artist photos), your library's own first.
/// Scopes narrow it to your library or to one kind. What isn't yours has ⊕: your server fetches it (matched to
/// iTunes on the tap). With no query: recent searches, your artists as shortcuts and what's popular now.
struct SearchView: View {
    var search: (String) async throws -> Deezer.Results = Deezer.search
    var loadCharts: () async -> [Catalog.Album] = { await Catalog.charts() }
    /// Bumped by Create → Album from the Catalog: focus the field.
    var focusRequest = 0

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var photos = ArtistPhotos.shared
    @State private var query = ""
    @State private var playlistTarget: Song?
    @State private var found = Deezer.Results()
    @FocusState private var typing: Bool
    @State private var searching = false
    @State private var catalogFailed = false
    @State private var searchGate = SearchGeneration()
    @State private var searchRetry = 0
    @State private var showSettings = false
    @State private var charts: [Catalog.Album] = []
    @State private var scope: SearchScope = .all
    @State private var history: [String] = []
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !typing && trimmed.isEmpty {
                    Text("Search").appFont(34, .bold).foregroundColor(.fg)
                        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 12)
                }
                searchField.padding(.horizontal, 16).padding(.top, 6)
                scopeRow
                if library.storage == nil {
                    // The button beside the note; under it when big text leaves no room in a row.
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                                              : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        Text("Telegram isn't connected. Samples play now; connect it to get your library and request music.")
                            .appFont(13).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Connect Telegram") { showSettings = true }
                            .appFont(14, .semibold).foregroundColor(.accent)
                            .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                            .tapTarget()
                    }
                    .padding(.horizontal, 20).padding(.top, 8)
                }
                if trimmed.isEmpty {
                    recentSearches
                    Text("The world catalog. Not in your library? Tap ⊕ and your home server fetches it.")
                        .appFont(12).foregroundColor(.fg2)
                        .padding(.horizontal, 22).padding(.top, 8)
                    start
                } else {
                    VStack(alignment: .leading, spacing: 0) { results(trimmed) }
                        // Acting on a result confirms the query: it goes into the recent searches.
                        .simultaneousGesture(TapGesture().onEnded { remember(trimmed) })
                }
            }
            .animation(.easeOut(duration: 0.2), value: typing)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.bg)
        .toolbar(.hidden, for: .navigationBar)
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
        .onChange(of: trimmed) { _ in
            // Another query: the previous answer and its error no longer belong on screen.
            found = Deezer.Results()
            catalogFailed = false
            searching = !trimmed.isEmpty
        }
        .task(id: "\(trimmed)#\(searchRetry)") { await searchCatalog(trimmed) }
        .task { if charts.isEmpty { charts = await loadCharts() } }
        .task(id: library.storage?.id) { history = SearchHistory.load(storage: library.storage?.id) }
        .onChange(of: focusRequest) { _ in
            query = ""
            scope = .all
            // After the Create sheet has gone: a field can't take focus under a closing sheet.
            Task {
                try? await Task.sleep(nanoseconds: 450_000_000)
                typing = true
            }
        }
    }

    // MARK: Scopes and history

    private var scopeRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchScope.allCases, id: \.self) { option in
                    Button { scope = option } label: {
                        Text(LocalizedStringKey(option.rawValue))
                            .appFont(14, .medium)
                            .foregroundColor(scope == option ? .accentInk : .fg)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 32)
                            .background(Capsule().fill(scope == option ? Color.accent : Color.fill))
                            .tapTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scope == option ? .isSelected : [])
                    .accessibilityIdentifier("scope-\(option.rawValue)")
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, 10)
    }

    @ViewBuilder
    private var recentSearches: some View {
        if !history.isEmpty {
            HStack {
                Text("Recent Searches").appFont(20, .bold).foregroundColor(.fg)
                Spacer()
                Button("Clear") {
                    history = []
                    SearchHistory.save(history, storage: library.storage?.id)
                }
                .appFont(15)
                .foregroundColor(.accent)
                .accessibilityIdentifier("clearHistory")
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 4)
            ForEach(history, id: \.self) { item in
                HStack(spacing: 14) {
                    Button {
                        query = item
                        typing = false
                        remember(item)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "clock").font(.system(size: 17)).foregroundColor(.fg2)
                            Text(item).appFont(17).foregroundColor(.fg).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button {
                        history.removeAll { $0 == item }
                        SearchHistory.save(history, storage: library.storage?.id)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundColor(.fg2)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Remove \(item) from Recent Searches"))
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func remember(_ term: String) {
        let updated = SearchHistory.adding(term, to: history)
        guard updated != history else { return }
        history = updated
        SearchHistory.save(history, storage: library.storage?.id)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold))
                TextField("Artists, songs, albums", text: $query)
                    .appFont(17)
                    .foregroundColor(.fg)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .focused($typing)
                    .onSubmit {
                        typing = false
                        remember(query.trimmingCharacters(in: .whitespaces))
                    }
                    .accessibilityIdentifier("searchField")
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
                .appFont(16)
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
                            .appFont(14)
                            .foregroundColor(.fg)
                            .padding(.horizontal, 13)
                            .frame(minHeight: 32)
                            .background(Capsule().fill(Color.fill))
                            .tapTarget()
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 14)
        }
        if !charts.isEmpty {
            Text("Popular Now").appFont(22, .bold).foregroundColor(.fg)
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
        // ponytail: your own matches stop at 100 rows (a plain VStack builds them all); "show more" + a lazy list
        // when one query that wide is worth it
        let mineMatches = library.songs(sortedBy: .recent, matching: term)
        let allMine = Array(mineMatches.prefix(100))
        let songs = scope == .all ? Array(allMine.prefix(3)) : allMine
        let songIds = Set(songs.map(\.id))
        let mineAlbums = library.albums.filter { album in
            album.title.localizedCaseInsensitiveContains(term)
                || (library.artist(album.topicId)?.name.localizedCaseInsensitiveContains(term) ?? false)
        }
        let catalog = scope != .mine
        let showArtists = scope == .all || scope == .mine || scope == .artists
        let showSongs = scope == .all || scope == .mine || scope == .songs
        let showAlbums = scope == .all || scope == .mine || scope == .albums
        let currentId = player.current?.id

        if typing && catalog {
            ForEach(found.suggestions(for: term), id: \.self) { suggestion in
                HStack(spacing: 16) {
                    Image(systemName: "magnifyingglass").font(.system(size: 19)).foregroundColor(.fg)
                    Text(suggestion).appFont(17).foregroundColor(.fg2).lineLimit(1)
                    Spacer()
                    Button { query = suggestion + " " } label: {
                        Image(systemName: "arrow.up.left").font(.system(size: 17)).foregroundColor(.fg2).frame(width: 36, height: 36).tapTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fill in")
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
                .onTapGesture {
                    query = suggestion
                    typing = false
                    remember(suggestion)
                }
            }
            Spacer().frame(height: 10)
        }

        if showArtists {
            ForEach(scope == .all ? Array(mineArtists.prefix(3)) : mineArtists) { artist in
                NavigationLink { ArtistView(topicId: artist.id) } label: {
                    ResultRow(title: artist.name, detail: String(localized: "Artist · in your library"), detailColor: .accent,
                              cover: photos.url(for: artist.name), round: true)
                }
                .buttonStyle(.plain)
            }
            if catalog, let top {
                NavigationLink { CatalogArtistView(name: top.name, photo: top.picture) } label: {
                    ResultRow(title: top.name, detail: String(localized: "Artist"), cover: top.picture, round: true)
                }
                .buttonStyle(.plain)
            }
        }
        if showAlbums && scope != .all {
            ForEach(mineAlbums) { album in
                ZoomLink { AlbumRouteView(album: album) } label: {
                    ResultRow(title: album.title,
                              detail: String(localized: "Album · \(library.artist(album.topicId)?.name ?? "") · in your library"),
                              detailColor: .accent, cover: album.coverURL)
                }
                .buttonStyle(.plain)
            }
        }
        if showSongs {
            ForEach(Array(songs.enumerated()), id: \.element.id) { offset, song in
                Button { player.play(songs, startAt: offset, from: String(localized: "Search")) } label: {
                    ResultRow(title: song.title, detail: String(localized: "Song · \(song.displayArtist)"), cover: song.artworkURL,
                              current: song.id == currentId) { SongStateIcon(song: song) }
                }
                .buttonStyle(.plain)
                .contextMenu { SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }) }
            }
            if scope == .all && allMine.count > 3 {
                Button { scope = .mine } label: {
                    Text(String(localized: "All \(mineMatches.count) in your library"))
                        .appFont(15, .semibold)
                        .foregroundColor(.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("allMine")
            }
        }
        if catalog && showSongs {
            ForEach(scope == .all ? Array(found.tracks.prefix(8)) : found.tracks) { track in
                if let mine = library.librarySong(title: track.title, artist: track.artist, album: track.album, duration: track.duration) {
                    if !songIds.contains(mine.id) {
                        Button { player.play([mine], from: String(localized: "Search")) } label: {
                            ResultRow(title: mine.title, detail: String(localized: "Song · \(mine.displayArtist)"), cover: mine.artworkURL,
                                      current: mine.id == currentId) { SongStateIcon(song: mine) }
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    DeezerTrackRow(track: track)
                }
            }
        }
        if catalog && showAlbums {
            ForEach(scope == .all ? Array(found.albums.prefix(6)) : found.albums) { album in SearchAlbumRow(album: album) }
        }
        if catalog && showArtists {
            ForEach(scope == .all ? Array(artists.dropFirst().filter { $0.fans >= 1000 }.prefix(3)) : Array(artists.dropFirst())) { artist in
                NavigationLink { CatalogArtistView(name: artist.name, photo: artist.picture) } label: {
                    ResultRow(title: artist.name, detail: String(localized: "Artist"), cover: artist.picture, round: true)
                }
                .buttonStyle(.plain)
            }
        }

        let mineShown = (showArtists && !mineArtists.isEmpty) || (showSongs && !songs.isEmpty)
            || (showAlbums && scope != .all && !mineAlbums.isEmpty)
        let catalogShown = (showSongs && !found.tracks.isEmpty) || (showAlbums && !found.albums.isEmpty) || (showArtists && !found.artists.isEmpty)
        if !catalog {
            if !mineShown { message(String(localized: "Nothing in your library matches “\(term)”")) }
        } else if searching && !catalogShown {
            HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 30)
        } else if catalogFailed {
            VStack(spacing: 10) {
                Text(String(localized: "The catalog didn't answer. Check the connection."))
                    .appFont(15)
                    .foregroundColor(.fg2)
                    .multilineTextAlignment(.center)
                Button("Retry") { searchRetry += 1 }
                    .appFont(15, .semibold)
                    .foregroundColor(.accent)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 40)
        } else if !searching && !catalogShown && !mineShown {
            VStack(spacing: 10) {
                message(String(localized: "Nothing found in the catalog"))
                if scope != .all {
                    Button("Search Everything") { scope = .all }
                        .appFont(15, .semibold)
                        .foregroundColor(.accent)
                }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .appFont(15)
            .foregroundColor(.fg2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 40)
    }

    /// Searches Deezer for `term`. Only the current query may publish a result, an error or the end of loading:
    /// a cancelled or older search that finishes later is dropped, so results of A never show under Б.
    private func searchCatalog(_ term: String) async {
        let generation = searchGate.next()
        found = Deezer.Results()
        catalogFailed = false
        searching = !term.isEmpty
        guard !term.isEmpty else { return }
        try? await Task.sleep(nanoseconds: 250_000_000)  // typing: only the last query goes out
        guard !Task.isCancelled, searchGate.accepts(generation) else { return }
        do {
            let results = try await search(term)
            guard !Task.isCancelled, searchGate.accepts(generation) else { return }
            found = results
            searching = false
        } catch {
            guard !Task.isCancelled, searchGate.accepts(generation) else { return }
            catalogFailed = true
            searching = false
        }
    }
}

/// Up to ten confirmed searches (submitted, or a result acted on), newest first, kept on this device apart for
/// each storage group: another account never sees them.
enum SearchHistory {
    static let limit = 10

    private static func key(_ storage: Int64?) -> String { "searchHistory.\(storage ?? 0)" }

    static func load(storage: Int64?) -> [String] {
        UserDefaults.standard.stringArray(forKey: key(storage)) ?? []
    }

    static func save(_ items: [String], storage: Int64?) {
        UserDefaults.standard.set(items, forKey: key(storage))
    }

    /// The term first, once (case aside), the oldest dropped past the limit.
    static func adding(_ term: String, to items: [String]) -> [String] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let rest = items.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        return Array(([trimmed] + rest).prefix(limit))
    }
}

/// Ties a catalog search's answer to the query that asked for it: starting a new search makes every earlier
/// one stale, so its late result, error or end-of-loading is ignored instead of landing under another query.
struct SearchGeneration {
    private var current = 0

    mutating func next() -> Int {
        current += 1
        return current
    }

    func accepts(_ token: Int) -> Bool { token == current }
}

/// A Deezer album in search results: opens the library copy if it's yours, else its iTunes match; ⊕ orders
/// the whole album (never a single song), and says so when iTunes doesn't have it.
private struct SearchAlbumRow: View {
    let album: Deezer.Album

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @State private var albumFailed = false

    var body: some View {
        let mine = library.albums.first { CatalogMatch.key($0.title) == CatalogMatch.key(album.title)
            && CatalogMatch.key(library.artist($0.topicId)?.name ?? "") == CatalogMatch.key(album.artist) }
        let request = requests.requests.first { $0.itunesTrack == nil && CatalogMatch.key($0.title) == CatalogMatch.key(album.title)
            && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(album.artist)) }
        let looking = requests.isLookingUp(title: album.title, artist: album.artist)
        let status: RequestStore.Status? = looking ? .sending : request?.status
        let kind = album.kind == "single" ? String(localized: "Single") : album.kind == "ep" ? "EP" : String(localized: "Album")
        HStack(spacing: 0) {
            ZoomLink {
                if let mine { AlbumRouteView(album: mine) } else { MatchedAlbumView(album: album) }
            } label: {
                ResultRow(title: album.title, detail: "\(kind) · \(album.artist)", cover: album.cover)
            }
            .buttonStyle(.plain)
            if mine != nil {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).foregroundColor(.accent)
                    .frame(width: 44, height: 44).padding(.trailing, 12).accessibilityLabel("In your library")
            } else {
                RequestButton(status: status) {
                    if let request, request.status == .failed { requests.retry(request) } else { order() }
                }
                .padding(.trailing, 12)
            }
        }
        .albumLookupFailedAlert($albumFailed, retry: order)
    }

    private func order() {
        Task {
            if !(await requests.requestAlbum(foundByName: album.title, artist: album.artist)) { albumFailed = true }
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
                .overlay { if current { PlayingBars(corner: 4) } }
                .zoomSource(corner: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).appFont(17).foregroundColor(current ? .accent : .fg).lineLimit(1)
                Text(detail).appFont(14).foregroundColor(detailColor).lineLimit(1)
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 68)
        .contentShape(Rectangle())
    }
}

/// A Deezer song that isn't yours: tap plays its preview, ⊕ asks your server for it (only it, or its whole album).
struct DeezerTrackRow: View {
    let track: Deezer.Track
    var detail: String? = nil   // instead of "Song · artist", e.g. the album on an artist's page

    @ObservedObject private var requests = RequestStore.shared
    @EnvironmentObject private var player: PlayerController
    @State private var asking = false
    @State private var albumFailed = false

    var body: some View {
        let matching = requests.requests.filter {
            ($0.itunesTrack != nil && CatalogMatch.key($0.title) == CatalogMatch.key(track.title)
                && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(track.artist)))
                || ($0.itunesTrack == nil && CatalogMatch.key($0.title) == CatalogMatch.key(track.album)
                    && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(track.artist)))
        }
        let request = matching.first { $0.status.isOpen } ?? matching.first
        let looking = requests.isLookingUp(title: track.album, artist: track.artist)
        let status: RequestStore.Status? = looking ? .sending : request?.status
        HStack(spacing: 0) {
            Button {
                if track.preview != nil { player.playSample(track.catalogTrack) }
            } label: {
                ResultRow(title: track.title, detail: detail ?? String(localized: "Song · \(track.artist)"), cover: track.cover,
                          current: player.current?.sample?.id == track.catalogTrack.id)
            }
            .buttonStyle(.plain)
            if track.preview != nil {
                Text(String(localized: "30 s"))
                    .appFont(11, .semibold)
                    .foregroundColor(.fg2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.fill))
                    .accessibilityLabel("30 second preview")
            }
            RequestButton(status: status) {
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
        .albumLookupFailedAlert($albumFailed) {
            Task {
                if !(await requests.requestAlbum(foundByName: track.album, artist: track.artist)) { albumFailed = true }
            }
        }
    }

    private func add(wholeAlbum: Bool) {
        if wholeAlbum {
            Task {
                if !(await requests.requestAlbum(foundByName: track.album, artist: track.artist)) { albumFailed = true }
            }
            return
        }
        Task {
            guard let match = await Catalog.itunesTrack(title: track.title, artist: track.artist, duration: track.duration) else {
                ToastCenter.shared.show(.failed, String(localized: "Not found in the catalog"), "\(track.title) · \(track.artist)")
                return
            }
            requests.request(track: match)
        }
    }
}

/// ⊕, or how the request is doing: a clock while it waits, a spinner while the server works, ✓ done, ⚠︎ to retry.
/// Hidden in guest mode (no storage yet): there is nowhere to send a request.
struct RequestButton: View {
    let status: RequestStore.Status?
    let action: () -> Void

    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if library.storage != nil {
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
}
