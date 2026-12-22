import SwiftUI
import UniformTypeIdentifiers

private enum LibraryFilter: String, CaseIterable {
    case playlists = "Playlists"
    case artists = "Artists"
    case albums = "Albums"
}

private enum LibraryOrder: String, CaseIterable {
    case standard = "Default"
    case recent = "Recently added"
    case alphabetical = "Alphabetical"
    case creator = "Creator"
}

/// One row (or tile) of the Library. Its id is also its pin key.
private struct LibraryEntry: Identifiable {
    enum Kind { case playlist, artist, album }

    let id: String
    let title: String
    let subtitle: String
    let kind: Kind
    let icon: String
    let tint: [Color]?
    let covers: [String]
    let creator: String
    let addedAt: Double
    let collection: SongCollection
    let playlistId: Int64?
    var state: AlbumState? = nil   // albums only: in TG / on the phone / asked for
    var album: Album? = nil        // an album of the storage
    var catalog: Catalog.Album? = nil   // an album liked from the catalog, not in the storage
}

/// The Library tab: one list of everything kept, built-in playlists too, a find field, filters along the top
/// (Downloaded first: it narrows everything to the phone, and what opens from it), a sort line, and a switch
/// between a list and a grid. Pinned items come first.
struct LibraryHomeView: View {
    var openSearch: () -> Void
    var newPlaylist: () -> Void = {}

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var photos = ArtistPhotos.shared
    @EnvironmentObject private var telegram: TelegramService
    @AppStorage("libraryFilter") private var filterRaw = ""
    @AppStorage("libraryOrder") private var orderRaw = LibraryOrder.standard.rawValue
    @AppStorage("libraryGrid") private var grid = false
    @AppStorage("libraryPins") private var pinsRaw = ""
    @AppStorage("libraryOffline") private var offline = false
    @State private var find = ""
    @State private var renaming: Playlist?
    @State private var renameText = ""
    @State private var deleting: Playlist?
    @State private var albumConfirmation: AlbumConfirmation?
    @State private var showSettings = false
    @State private var importingPlaylist = false
    @State private var exportingPlaylist = false
    @State private var playlistExport: PlaylistFile?
    @State private var playlistExportName = "Playlist"
    @State private var playlistTransferMessage: String?

    private var filter: LibraryFilter? { LibraryFilter(rawValue: filterRaw) }
    private var order: LibraryOrder { LibraryOrder(rawValue: orderRaw) ?? .standard }
    private var pins: [String] { pinsRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        let shown = shownEntries()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                findField
                Section {
                    sortLine
                    if shown.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(emptyText)
                                .appFont(15)
                                .foregroundColor(Color.fg2)
                            if !find.isEmpty || offline || filter != nil {
                                Button("Reset Filters") {
                                    find = ""
                                    offline = false
                                    filterRaw = ""
                                }
                                .appFont(15, .semibold)
                                .foregroundColor(.accent)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 18)
                    }
                    if grid {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 18) {
                            ForEach(shown) { entry in
                                entryLink(entry) { tile(entry) }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                    } else {
                        ForEach(shown) { entry in
                            entryLink(entry) { row(entry) }
                        }
                        if (filter == nil || filter == .playlists) && find.isEmpty {
                            Button(action: newPlaylist) {
                                HStack(spacing: 12) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 22, weight: .medium))
                                        .foregroundColor(.fg2)
                                        .frame(width: 60, height: 60)
                                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.fill))
                                    Text("New Playlist").appFont(16, .medium).foregroundColor(.fg)
                                    Spacer()
                                }
                                .frame(minHeight: 72)
                                .padding(.horizontal, 16)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    filterRow
                }
            }
        }
        .background(Color.bg)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
        .refreshable { await library.syncAndWait() }
        .dockSpace()
        .fileImporter(isPresented: $importingPlaylist, allowedContentTypes: [.json]) { result in
            do { try importPlaylist(from: result.get()) }
            catch { playlistTransferMessage = error.localizedDescription }
        }
        .fileExporter(isPresented: $exportingPlaylist, document: playlistExport, contentType: .json,
                      defaultFilename: playlistExportName) { result in
            if case .failure(let error) = result { playlistTransferMessage = error.localizedDescription }
            playlistExport = nil
        }
        .alert("Playlist Transfer", isPresented: Binding(get: { playlistTransferMessage != nil },
                                                         set: { if !$0 { playlistTransferMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playlistTransferMessage ?? "")
        }
        .alert("Rename Playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let renaming { library.renamePlaylist(renaming.id, to: renameText) }
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this playlist")?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                if let deleting {
                    unpin("playlist:\(deleting.id)")
                    library.deletePlaylist(deleting.id)
                }
            }
        } message: {
            Text("The songs stay in your library.")
        }
        .albumConfirmationSheet($albumConfirmation)
    }

    // MARK: Entries

    private func entries() -> [LibraryEntry] {
        let all = library.songs
        let liked = library.songs(in: .liked)   // one row per recording, as the page lists them
        let downloaded = all.filter { $0.isDownloaded }
        var list: [LibraryEntry] = [
            LibraryEntry(id: "smart:liked", title: String(localized: "Liked Songs"),
                         subtitle: String(localized: "Playlist") + " · " + Format.songCount(liked.count), kind: .playlist,
                         icon: "heart.fill", tint: [Color(hex: 0x0647C1), Color(hex: 0x13DCF6)], covers: [],
                         creator: "You", addedAt: .greatestFiniteMagnitude, collection: .liked, playlistId: nil),
            offline
            ? LibraryEntry(id: "smart:downloaded", title: String(localized: "Downloaded"), subtitle: Format.songCount(downloaded.count),
                           kind: .playlist, icon: "arrow.down", tint: [Color(hex: 0x076BE3), Color(hex: 0x39A3FF)], covers: [],
                           creator: "You", addedAt: .greatestFiniteMagnitude, collection: .downloaded, playlistId: nil)
            : LibraryEntry(id: "page:songs", title: String(localized: "Songs"), subtitle: Format.songCount(all.count), kind: .playlist,
                           icon: "music.note", tint: [Color(hex: 0x6A5CFF), Color(hex: 0x2B1F8F)], covers: [],
                           creator: "You", addedAt: .greatestFiniteMagnitude, collection: .all, playlistId: nil)
        ]
        // Artists and albums come from the storage forum: a topic each, a card each.
        for artist in library.artists {
            let albums = library.albums(of: artist.id)
            let songs = library.songs(in: .artist(artist.id))
            let covers = albums.compactMap(\.coverURL)
            let what = albums.isEmpty ? Format.songCount(songs.count) : String(localized: "\(albums.count) albums")
            list.append(LibraryEntry(id: "artist:\(artist.id)", title: artist.name, subtitle: String(localized: "Artist") + " · " + what, kind: .artist,
                                     icon: "music.mic", tint: nil,
                                     covers: photos.url(for: artist.name).map { [$0] }
                                        ?? (covers.isEmpty ? Self.covers(songs.sorted { ($0.addedAt, $0.messageId) > ($1.addedAt, $1.messageId) }) : covers),
                                     creator: artist.name, addedAt: songs.map(\.addedAt).max() ?? 0,
                                     collection: .artist(artist.id), playlistId: nil))
        }
        for album in library.albums {
            let artistName = library.artist(album.topicId)?.name ?? ""
            let songs = library.songs(in: .album(album.id))
            list.append(LibraryEntry(id: "album:\(album.id)", title: album.title,
                                     subtitle: [album.kind == "album" ? String(localized: "Album") : album.kind.uppercased() == "EP" ? "EP" : String(localized: "Single"),
                                                artistName].filter { !$0.isEmpty }.joined(separator: " · "),
                                     kind: .album, icon: "square.stack", tint: nil,
                                     covers: album.coverURL.map { [$0] } ?? Self.covers(songs), creator: artistName,
                                     addedAt: songs.map(\.addedAt).max() ?? 0, collection: .album(album.id), playlistId: nil,
                                     state: AlbumState.of(album, library: library, requests: requests), album: album))
        }
        // Liked in the catalog, not in the storage: in the library with no badge (nothing to play until it's added).
        for album in library.likedCatalog where library.ownedAlbum(album) == nil {
            list.append(LibraryEntry(id: "liked:\(album.id)", title: album.shortTitle,
                                     subtitle: String(localized: "Album") + " · " + album.artist, kind: .album, icon: "square.stack",
                                     tint: nil, covers: album.artwork.map { [$0] } ?? [], creator: album.artist, addedAt: 0,
                                     collection: .all, playlistId: nil, catalog: album))   // .all is never read: see songs(of:)
        }
        for playlist in library.playlists.sorted(by: { $0.createdAt > $1.createdAt }) {
            let songs = playlist.songIds.compactMap { library.song($0) }
            list.append(LibraryEntry(id: "playlist:\(playlist.id)", title: playlist.name, subtitle: String(localized: "Playlist") + " · " + Format.songCount(playlist.songIds.count), kind: .playlist,
                                     icon: "music.note.list", tint: nil, covers: Self.covers(songs), creator: "You",
                                     addedAt: playlist.createdAt, collection: .playlist(playlist.id), playlistId: playlist.id))
        }
        return list
    }

    /// Up to four different artworks, for a 2x2 cover.
    private static func covers(_ songs: [Song]) -> [String] {
        var seen = Set<String>()
        var picked: [String] = []
        for song in songs {
            guard let url = song.artworkURL, seen.insert(url).inserted else { continue }
            picked.append(url)
            if picked.count == 4 { break }
        }
        return picked
    }

    /// An entry's songs. A catalog album liked but not in the storage has none — never the whole library.
    private func songs(of entry: LibraryEntry) -> [Song] {
        entry.catalog == nil ? library.songs(in: entry.collection) : []
    }

    private func shownEntries() -> [LibraryEntry] {
        let term = find.trimmingCharacters(in: .whitespaces)
        let picked = entries().filter { entry in
            guard term.isEmpty || entry.title.localizedCaseInsensitiveContains(term)
                    || entry.creator.localizedCaseInsensitiveContains(term) else { return false }
            switch filter {
            case nil: return true
            case .playlists: return entry.kind == .playlist
            case .artists: return entry.kind == .artist
            case .albums: return entry.kind == .album
            }
        }
        let sorted: [LibraryEntry]
        switch order {
        case .standard: sorted = picked
        case .recent: sorted = picked.sorted { $0.addedAt > $1.addedAt }
        case .alphabetical: sorted = picked.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .creator:
            sorted = picked.sorted {
                let byCreator = $0.creator.localizedCaseInsensitiveCompare($1.creator)
                return byCreator == .orderedSame
                    ? $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                    : byCreator == .orderedAscending
            }
        }
        let kept = offline ? sorted.filter { entry in
            entry.addedAt == .greatestFiniteMagnitude || songs(of: entry).contains(where: \.isDownloaded)
        } : sorted
        let smart = kept.filter { $0.addedAt == .greatestFiniteMagnitude }
        let rest = kept.filter { $0.addedAt != .greatestFiniteMagnitude }
        let pinOrder = Dictionary(uniqueKeysWithValues: pins.enumerated().map { ($0.element, $0.offset) })
        let pinned = rest.filter { pinOrder[$0.id] != nil }.sorted { pinOrder[$0.id]! < pinOrder[$1.id]! }
        return smart + pinned + rest.filter { pinOrder[$0.id] == nil }
    }

    private var emptyText: String {
        let term = find.trimmingCharacters(in: .whitespaces)
        if !term.isEmpty { return String(localized: "Nothing in your library matches “\(term)”.") }
        switch filter {
        case .artists: return String(localized: "Artists appear here: a topic each in your storage.")
        case .albums: return String(localized: "Albums appear here: your server adds them to your storage.")
        default: return offline ? String(localized: "Nothing is downloaded yet.") : String(localized: "Songs and playlists you add appear here.")
        }
    }

    private func togglePin(_ key: String) {
        var list = pins
        if let index = list.firstIndex(of: key) { list.remove(at: index) } else { list.append(key) }
        pinsRaw = list.joined(separator: "\n")
    }

    private func unpin(_ key: String) {
        pinsRaw = pins.filter { $0 != key }.joined(separator: "\n")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Button { showSettings = true } label: { AccountBadge() }
                .buttonStyle(.plain)
                .accessibilityLabel("Account")
            Text("Library").appFont(24, .bold).foregroundColor(.fg).lineLimit(1).minimumScaleFactor(0.5)   // shrinks, never breaks a word
            Spacer()
            Menu {
                Button(action: newPlaylist) { Label("New Playlist", systemImage: "plus") }
                Button { importingPlaylist = true } label: {
                    Label("Import Playlist File", systemImage: "square.and.arrow.down")
                }
            } label: {
                Image(systemName: "plus").font(.system(size: 22, weight: .regular)).foregroundColor(.fg).frame(width: 36, height: 36).tapTarget()
            }
            .accessibilityLabel("Playlist Actions")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    /// Finds by name (and artist) among everything listed; works without a connection.
    private var findField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
            TextField("Find in Library", text: $find)
                .appFont(16)
                .foregroundColor(.fg)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityIdentifier("libraryFind")
            if !find.isEmpty {
                Button { find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.fg3) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .foregroundColor(.fg2)
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.fill))
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    /// Chips: "Downloaded" first, narrowing everything to the phone; a picked kind shows alone with an ✕ to clear it.
    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("Downloaded", on: offline) { offline.toggle() }
                if filter != nil {
                    Button { filterRaw = "" } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundColor(.fg)
                            .frame(width: 32, height: 32).background(Circle().fill(Color.fill)).tapTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show Everything")
                }
                ForEach(LibraryFilter.allCases.filter { filter == nil || filter == $0 }, id: \.self) { option in
                    chip(LocalizedStringKey(option.rawValue), on: filter == option) {
                        filterRaw = filter == option ? "" : option.rawValue
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 4)
        }
        .background(Color.bg)
    }

    private func chip(_ label: LocalizedStringKey, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .appFont(14, .medium)
                .foregroundColor(on ? .accentInk : .fg)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Capsule().fill(on ? Color.accent : Color.fill))
                .tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var sortLine: some View {
        HStack {
            Menu {
                Picker("Sort By", selection: $orderRaw) {
                    ForEach(LibraryOrder.allCases, id: \.self) { option in
                        Text(LocalizedStringKey(option.rawValue)).tag(option.rawValue)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 13, weight: .semibold))
                    Text(LocalizedStringKey(order.rawValue)).appFont(13, .semibold)
                }
                .foregroundColor(.fg)
                .padding(.vertical, 8)
            }
            Spacer()
            Button { grid.toggle() } label: {
                Image(systemName: grid ? "list.bullet" : "square.grid.2x2")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.fg2)
                    .frame(width: 32, height: 32)
                    .tapTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(grid ? "Show as List" : "Show as Grid")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    // MARK: Rows and tiles

    private func entryLink<Content: View>(_ entry: LibraryEntry, @ViewBuilder label: () -> Content) -> some View {
        ZoomLink(zooms: entry.kind != .artist && entry.collection != .all) {
            // Opened from Downloaded, a page starts narrowed to the phone (an album keeps its rows, plays the subset).
            if let catalog = entry.catalog {
                CatalogAlbumView(album: catalog)
            } else {
                switch entry.collection {
                case .all: SongsListView()
                case .artist(let id): ArtistView(topicId: id)
                case .album:
                    if let card = entry.album { AlbumRouteView(album: card, offline: offline) }
                    else { CollectionDetailView(collection: entry.collection, offline: offline) }
                case .downloaded: CollectionDetailView(collection: entry.collection)
                default: CollectionDetailView(collection: entry.collection, offline: offline)
                }
            }
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .contextMenu { menu(entry) }
        .accessibilityIdentifier("entry-\(entry.id)")
    }

    private func row(_ entry: LibraryEntry) -> some View {
        HStack(spacing: 12) {
            EntryCover(entry: entry, size: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .appFont(16, .medium)
                    .foregroundColor(.fg)
                    .lineLimit(1)
                subtitle(entry, size: 13)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 72)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }

    private func tile(_ entry: LibraryEntry) -> some View {
        VStack(alignment: entry.kind == .artist ? .center : .leading, spacing: 6) {
            EntryCover(entry: entry, size: nil)
            VStack(alignment: entry.kind == .artist ? .center : .leading, spacing: 1) {
                Text(entry.title)
                    .appFont(13, .semibold)
                    .foregroundColor(.fg)
                    .lineLimit(1)
                subtitle(entry, size: 12)
            }
        }
        .contentShape(Rectangle())
    }

    private func subtitle(_ entry: LibraryEntry, size: CGFloat) -> some View {
        HStack(spacing: 5) {
            if pins.contains(entry.id) {
                Image(systemName: "pin.fill")
                    .font(.system(size: size - 1))
                    .foregroundColor(.accent)
                    .rotationEffect(.degrees(45))
                    .accessibilityLabel("Pinned")
            }
            // Albums carry their badge on the cover; playlists say here that some of their songs are on the phone.
            if entry.kind == .playlist, entry.collection != .downloaded,
               songs(of: entry).contains(where: \.isDownloaded) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: size))
                    .foregroundColor(.accent)
                    .accessibilityLabel("Has downloads")
            }
            if let state = entry.state, let caption = state.caption {
                Text(caption)
                    .appFont(size)
                    .foregroundColor(state.captionColor)
                    .lineLimit(1)
            } else {
                Text(entry.subtitle)
                    .appFont(size)
                    .foregroundColor(Color.fg2)
                    .lineLimit(1)
            }
        }
    }

    // MARK: Long-press menu

    @ViewBuilder
    private func menu(_ entry: LibraryEntry) -> some View {
        // Under Downloaded the commands take only what's on the phone, like the page it opens.
        let all = songs(of: entry)
        let songs = offline ? all.filter(\.isDownloaded) : all
        if !songs.isEmpty {
            Button { player.play(songs, from: entry.title, collection: entry.collection) } label: { Label("Play", systemImage: "play.fill") }
            Button { player.playShuffled(songs, from: entry.title, collection: entry.collection) } label: { Label("Shuffle", systemImage: "shuffle") }
            Button { player.playNext(songs) } label: { Label("Play Next", systemImage: "text.insert") }
            Button { player.playLast(songs) } label: { Label("Play Last", systemImage: "text.append") }
            Divider()
        }
        Button { togglePin(entry.id) } label: {
            Label(pins.contains(entry.id) ? "Unpin" : "Pin to Top", systemImage: pins.contains(entry.id) ? "pin.slash" : "pin")
        }
        if let album = entry.album {
            Button { library.toggleLike(album) } label: {
                Label(album.liked ? "Unlike" : "Like", systemImage: album.liked ? "heart.slash" : "heart")
            }
            let info = library.albumConfirmInfo(for: album)
            AlbumMenuManagement(info: info) { kind in
                albumConfirmation = AlbumConfirmation(kind: kind, info: info)
            }
        }
        if let catalog = entry.catalog {
            Button(role: .destructive) { library.toggleLike(catalog) } label: { Label("Remove from Library", systemImage: "heart.slash") }
        }
        if let id = entry.playlistId, let playlist = library.playlist(id) {
            Button {
                renameText = playlist.name
                renaming = playlist
            } label: { Label("Rename", systemImage: "pencil") }
            Button { exportPlaylist(playlist, songs: all) } label: {
                Label("Export Playlist File", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive) { deleting = playlist } label: {
                Label("Delete Playlist", systemImage: "trash")
            }
        }
    }

    private func importPlaylist(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 5_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let tracks = try JSONDecoder().decode([PlaylistFile.Track].self, from: Data(contentsOf: url))
        guard tracks.allSatisfy({ ($0.duration ?? 0) >= 0 }) else { throw CocoaError(.fileReadCorruptFile) }
        var songIds: [String] = []
        var seen = Set<String>()
        var missing = 0
        for track in tracks {
            let duration = track.duration ?? 0
            let candidates = library.songs(titleKey: CatalogMatch.key(track.title)).filter { song in
                track.artists.contains { CatalogMatch.same(song, title: track.title, artist: $0, duration: duration) }
            }
            let album = track.album.map(CatalogMatch.key)
            if let song = candidates.first(where: { CatalogMatch.key($0.album) == album }) ?? candidates.first {
                if seen.insert(song.id).inserted { songIds.append(song.id) }
            } else {
                missing += 1
            }
        }
        guard !songIds.isEmpty else {
            playlistTransferMessage = "No songs from this file matched your library."
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        guard library.importPlaylist(name, songIds: songIds) else {
            playlistTransferMessage = "The playlist could not be saved."
            return
        }
        filterRaw = LibraryFilter.playlists.rawValue
        playlistTransferMessage = "\(name): \(songIds.count) songs matched. \(missing) missing from your library."
    }

    private func exportPlaylist(_ playlist: Playlist, songs: [Song]) {
        do {
            let tracks = songs.map { PlaylistFile.Track(title: $0.title, artists: [$0.displayArtist],
                                                        album: $0.album, duration: $0.duration) }
            playlistExport = PlaylistFile(data: try JSONEncoder().encode(tracks))
            playlistExportName = playlist.name.replacingOccurrences(of: "/", with: "-")
            exportingPlaylist = true
        } catch { playlistTransferMessage = error.localizedDescription }
    }
}

private struct PlaylistFile: FileDocument {
    struct Track: Codable {
        let title: String
        let artists: [String]
        let album: String?
        let duration: Int?
    }

    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// An entry's picture: a 2x2 grid of four covers, or one, or an icon on a coloured tile for the built-in ones.
private struct EntryCover: View {
    let entry: LibraryEntry
    let size: CGFloat?

    private var corner: CGFloat { size == nil ? 6 : 4 }

    var body: some View {
        Group {
            if entry.covers.count >= 4 {
                VStack(spacing: 0) {
                    HStack(spacing: 0) { cell(0); cell(1) }
                    HStack(spacing: 0) { cell(2); cell(3) }
                }
            } else if let first = entry.covers.first {
                ArtworkView(url: first, corner: 0, small: size != nil)
            } else {
                Rectangle()
                    .fill(entry.tint.map { LinearGradient(colors: $0, startPoint: .topLeading, endPoint: .bottomTrailing) }
                          ?? LinearGradient(colors: [Color.fill], startPoint: .top, endPoint: .bottom))
                    .overlay {
                        GeometryReader { geometry in
                            Image(systemName: entry.icon)
                                .font(.system(size: geometry.size.width * 0.38, weight: .semibold))
                                .foregroundColor(entry.tint == nil ? .accent : .white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
            }
        }
        .frame(width: size, height: size)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(entry.kind == .artist ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: corner, style: .continuous)))
        .overlay(alignment: .bottomTrailing) {
            if let state = entry.state { AlbumBadge(state: state, size: size == nil ? 21 : 14).padding(size == nil ? 5 : 2) }
        }
        .zoomSource(corner: corner)
    }

    private func cell(_ index: Int) -> some View {
        ArtworkView(url: entry.covers[index], corner: 0)
    }
}

/// The account's round picture (opens Settings): the Telegram profile photo, else the name's first letter.
struct AccountBadge: View {
    var size: CGFloat = 32
    @EnvironmentObject private var telegram: TelegramService

    var body: some View {
        ZStack {
            if let photo = telegram.accountPhoto {
                Image(uiImage: photo).resizable().scaledToFill()
            } else {
                Circle().fill(Color.accent)
                Group {
                    if let first = telegram.accountName.first {
                        Text(String(first).uppercased()).font(.system(size: size * 0.42, weight: .semibold))
                    } else {
                        Image(systemName: "person.fill").font(.system(size: size * 0.42))
                    }
                }
                .foregroundColor(.accentInk)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
