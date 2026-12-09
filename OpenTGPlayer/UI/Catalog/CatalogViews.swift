import SwiftUI

/// Where a catalog item stands for this user, highest first: on the phone, in the storage, asked for, not there.
enum OwnedState: Equatable {
    case downloaded(Song)
    case inLibrary(Song)
    case requested(RequestStore.Status)
    case missing

    @MainActor static func of(_ track: Catalog.Track, library: LibraryStore, requests: RequestStore) -> OwnedState {
        if track.id < 0 {   // a Deezer song (Deezer.Track.catalogTrack): no iTunes ids, so by names
            if let song = library.librarySong(title: track.title, artist: track.artist, duration: track.duration) {
                return song.isDownloaded ? .downloaded(song) : .inLibrary(song)
            }
            let request = requests.requests.first { $0.itunesTrack != nil && CatalogMatch.key($0.title) == CatalogMatch.key(track.title)
                && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(track.artist)) }
            if let request, request.status != .done { return .requested(request.status) }
            return .missing
        }
        if let song = library.ownedSong(track) { return song.isDownloaded ? .downloaded(song) : .inLibrary(song) }
        if let request = requests.latest(album: track.albumId, track: track.id) ?? requests.latest(album: track.albumId),
           request.status != .done {
            return .requested(request.status)
        }
        return .missing
    }

    var song: Song? {
        switch self {
        case .downloaded(let song), .inLibrary(let song): return song
        default: return nil
        }
    }
}

/// "In your Telegram library": a cloud with TG in it (a plain cloud didn't say whose cloud).
struct TGCloud: View {
    var size: CGFloat = 20
    var filled = false
    var ink: Color = .black   // the letters on a filled cloud

    var body: some View {
        ZStack {
            Image(systemName: filled ? "cloud.fill" : "cloud").font(.system(size: size, weight: .regular))
            Text("TG")
                .font(.system(size: size * 0.34, weight: .black, design: .rounded))
                .foregroundColor(filled ? ink : nil)
                .offset(y: size * 0.07)
        }
        .accessibilityElement()
        .accessibilityLabel("In your Telegram library")
    }
}

/// Where an album stands, shown on its cover (docs/mockups/library-badges.html): white is Telegram,
/// the accent is the phone; a filled circle means all of it, a ring around the icon how much of it.
enum AlbumState: Equatable {
    case waiting, failed
    case adding(have: Int, of: Int)   // of = 0: the album's length isn't known
    case inTG(have: Int, of: Int)
    case onPhone(have: Int, of: Int)

    /// `total` is the album's length when the catalog knows it; without it, what the storage has counts as whole.
    /// nil: no badge (not yours and not asked for).
    @MainActor static func of(_ album: Album?, itunesId: Int64? = nil, total: Int? = nil,
                              library: LibraryStore, requests: RequestStore) -> AlbumState? {
        let songs = album.map { library.songs(in: .album($0.id)) } ?? []
        let request = (itunesId ?? album?.itunesId).flatMap { requests.latest(album: $0) }
        let known = (total ?? 0) > 0 ? total! : request?.total ?? 0   // the album's length, 0 when unknown
        let total = max(known, songs.count)
        if let request {
            switch request.status {
            case .sending, .queued: return .waiting
            case .working: return .adding(have: songs.count, of: known > 0 ? total : 0)
            case .failed where songs.isEmpty || songs.count < total: return .failed
            default: break
            }
        }
        guard !songs.isEmpty else { return nil }
        let downloaded = songs.filter(\.isDownloaded).count
        if downloaded > 0 || songs.contains(where: { library.downloading.contains($0.id) }) {
            return .onPhone(have: downloaded, of: total)
        }
        return .inTG(have: songs.count, of: total)
    }

    /// The line under the tile, when the state needs one.
    var caption: String? {
        switch self {
        case .waiting: return String(localized: "Waiting for server")
        case .adding(let have, let of): return of > have ? String(localized: "Adding to TG… \(have)/\(of)") : String(localized: "Adding to TG…")
        case .failed: return String(localized: "Couldn't add · Retry")
        case .inTG(let have, let of): return have < of ? String(localized: "\(have)/\(of) in TG") : nil
        case .onPhone(let have, let of): return have < of ? String(localized: "\(have)/\(of) downloaded") : nil
        }
    }

    var captionColor: Color {
        switch self {
        case .failed: return .orange
        case .inTG: return .fg
        default: return .accent
        }
    }
}

struct AlbumBadge: View {
    let state: AlbumState
    var size: CGFloat = 21

    @State private var spin = false

    var body: some View {
        ZStack {
            switch state {
            case .inTG(let have, let of) where have >= of:
                Circle().fill(Color.white)
                TGCloud(size: size * 0.55, filled: true, ink: .white).foregroundColor(.black)
            case .inTG(let have, let of):
                ring(Double(have) / Double(max(of, 1)), .white)
                TGCloud(size: size * 0.5, filled: true).foregroundColor(.white)
            case .onPhone(let have, let of) where have >= of:
                Circle().fill(Color.accent)
                Image(systemName: "arrow.down").font(.system(size: size * 0.5, weight: .bold)).foregroundColor(.white)
            case .onPhone(let have, let of):
                ring(Double(have) / Double(max(of, 1)), .accent)
                Image(systemName: "arrow.down").font(.system(size: size * 0.42, weight: .bold)).foregroundColor(.accent)
            case .adding(let have, let of) where of > 0 && have > 0:
                ring(Double(have) / Double(of), .white)
                TGCloud(size: size * 0.5, filled: true).foregroundColor(.white)
            case .adding:
                Circle().fill(Color.black.opacity(0.65))
                Circle().trim(from: 0, to: 0.3)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                    .padding(size * 0.07)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
                TGCloud(size: size * 0.5, filled: true).foregroundColor(.white)
            case .waiting:
                Circle().fill(Color.black.opacity(0.65))
                Image(systemName: "clock").font(.system(size: size * 0.5, weight: .semibold)).foregroundColor(.white)
            case .failed:
                Circle().fill(Color.black.opacity(0.65))
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: size * 0.45)).foregroundColor(.orange)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private func ring(_ fraction: Double, _ color: Color) -> some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.65))
            Circle().stroke(Color.white.opacity(0.2), lineWidth: size * 0.09).padding(size * 0.07)
            Circle().trim(from: 0, to: fraction)
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.09, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(size * 0.07)
        }
    }

    private var label: String {
        switch state {
        case .waiting: return "Waiting for your server"
        case .adding: return "Adding to TG Library"
        case .failed: return "Couldn't add to TG Library"
        case .inTG(let have, let of): return have < of ? "\(have) of \(of) in TG Library" : "In TG Library"
        case .onPhone(let have, let of): return have < of ? "\(have) of \(of) downloaded" : "Downloaded"
        }
    }
}

/// The one icon a catalog row shows for its state (docs/catalog-search.md).
struct StateBadge: View {
    let state: OwnedState

    var body: some View {
        Group {
            switch state {
            case .downloaded:
                Image(systemName: "arrow.down.circle.fill").foregroundColor(.accent).accessibilityLabel("Downloaded")
            case .inLibrary:
                TGCloud(size: 22).foregroundColor(.secondaryText)
            case .requested(let status):
                switch status {
                case .failed:
                    Image(systemName: "exclamationmark.triangle").foregroundColor(.orange).accessibilityLabel("Couldn't add")
                case .working:
                    ProgressView().scaleEffect(0.75).accessibilityLabel("Getting it")
                default:
                    Image(systemName: "clock").foregroundColor(.secondaryText).accessibilityLabel("Adding to TG Library")
                }
            case .missing:
                Image(systemName: "plus.circle").foregroundColor(.accent).accessibilityLabel("Add to TG Library")
            }
        }
        .font(.system(size: 20))
        .frame(width: 30, height: 30)
    }
}

/// A catalog song: tap plays it — from the library when it's yours, else its 30-second preview.
/// The badge on the right asks the server for it when it isn't yours.
struct CatalogTrackRow: View {
    let track: Catalog.Track
    var number: Int? = nil
    var showArtwork = true
    var popular = false                          // ⚡ left of the number, as on a library album page
    var onPlay: ((Song) -> Void)? = nil          // an album page plays on through the album; alone, just the song
    var onAddToPlaylist: ((Song) -> Void)? = nil // with it, a song you have gets its usual menu

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @State private var asking = false

    var body: some View {
        let state = OwnedState.of(track, library: library, requests: requests)
        HStack(spacing: 12) {
            Button { tap(state) } label: {
                HStack(spacing: 12) {
                    if let number {
                        Text("\(number)").font(.system(size: 15)).foregroundColor(.secondaryText).frame(width: 26)
                            .overlay(alignment: .leading) {
                                if popular {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.accent)
                                        .offset(x: -10)
                                        .accessibilityLabel("Popular")
                                }
                            }
                    }
                    if showArtwork {
                        ArtworkView(url: track.artwork, size: 48, corner: 6)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.system(size: 16)).foregroundColor(isCurrent(state) ? .accent : .fg).lineLimit(1)
                        Text("\(track.artist) · \(Format.time(Double(track.duration)))")
                            .font(.system(size: 13)).foregroundColor(.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { badgeTapped(state) } label: {
                if case .inLibrary(let song) = state, library.downloading.contains(song.id) {
                    ProgressView().scaleEffect(0.75).frame(width: 30, height: 30).accessibilityLabel("Downloading")
                } else {
                    StateBadge(state: state)
                }
            }
            .buttonStyle(.plain)
        }
        .confirmationDialog("Add “\(track.title)” to TG Library", isPresented: $asking, titleVisibility: .visible) {
            Button("Only This Song") { requests.request(track: track) }
            Button("The Whole Album") {
                Task {
                    if let (album, _) = try? await Catalog.album(track.albumId) { requests.request(album: album) }
                }
            }
        } message: {
            Text("Your server gets it into your library.")
        }
        .contextMenu {
            if let onAddToPlaylist, let song = state.song {
                SongMenuItems(song: song, onAddToPlaylist: onAddToPlaylist)
                Divider()
            }
            if let link = track.link {
                Link(destination: link) { Label("Open in Apple Music", systemImage: "arrow.up.right.square") }
            }
        }
    }

    private func tap(_ state: OwnedState) {
        switch state {
        case .downloaded(let song), .inLibrary(let song): play(song)
        default: player.playSample(track)
        }
    }

    private func play(_ song: Song) { if let onPlay { onPlay(song) } else { player.play([song]) } }

    private func isCurrent(_ state: OwnedState) -> Bool {
        player.current?.sample?.id == track.id || state.song.map { $0.id == player.current?.id } ?? false
    }

    private func badgeTapped(_ state: OwnedState) {
        switch state {
        case .missing: asking = true
        case .requested(.failed):
            if let request = requests.latest(album: track.albumId, track: track.id) ?? requests.latest(album: track.albumId) {
                requests.retry(request)
            }
        case .inLibrary(let song): library.download(song.id)  // the TG cloud: keep it on this phone
        case .downloaded(let song): play(song)
        default: break
        }
    }
}

/// A catalog album (v2 prototype): cover, title, a card saying where it stands with its one action, then its songs
/// with their state and previews.
struct CatalogAlbumView: View {
    let album: Catalog.Album

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @EnvironmentObject private var player: PlayerController
    @State private var tracks: [Catalog.Track] = []
    @State private var loading = true
    @State private var playlistTarget: Song?

    var body: some View {
        // The chart doesn't give the album's length; its songs do.
        let full = tracks.isEmpty ? album : Catalog.Album(id: album.id, title: album.title, artist: album.artist, artistId: album.artistId,
                                                          year: album.year, count: tracks.count, artwork: album.artwork, link: album.link)
        let status = CatalogAlbumStatus.of(full, library: library, requests: requests)
        ScrollView {
            VStack(spacing: 0) {
                ArtworkView(url: album.artwork, size: 240, corner: 10, small: false)
                    .shadow(color: .black.opacity(0.28), radius: 20, y: 14)
                    .padding(.top, 10)
                Text(album.title).font(.system(size: 22, weight: .bold)).foregroundColor(.fg)
                    .multilineTextAlignment(.center).padding(.top, 18)
                Text(album.artist).font(.system(size: 20)).foregroundColor(.accent).padding(.top, 2)
                Text([String(localized: "Album"), album.year.map(String.init), tracks.isEmpty ? nil : Format.songCount(tracks.count)]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundColor(.fg2).padding(.top, 4)
                let mine = library.ownedAlbum(full).map { library.songs(in: .album($0.id)) } ?? []
                AlbumActionsBar(album: library.ownedAlbum(full), catalog: full, songs: mine,
                                onPlay: tracks.first.map { first in { player.playSample(first) } })
                    .padding(.top, 16)
                statusNote(status).padding(.top, 10)
                if let link = album.link {
                    Link("Open in Apple Music", destination: link).font(.system(size: 13)).padding(.top, 10)
                }
            }
            .padding(.horizontal, 20)
            if loading { ProgressView().padding(30) }
            let owned = tracks.compactMap { library.ownedSong($0) }   // what plays, in the album's order
            let hot = library.ownedAlbum(full)?.hot ?? []
            LazyVStack(spacing: 0) {
                ForEach(tracks) { track in
                    CatalogTrackRow(track: track, number: track.sequence, showArtwork: false,
                                    popular: track.sequence.map(hot.contains) ?? false,
                                    onPlay: { song in player.play(owned, startAt: owned.firstIndex { $0.id == song.id } ?? 0) },
                                    onAddToPlaylist: { playlistTarget = $0 })
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                }
            }
            .padding(.top, 10)
        }
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .task {
            if let loaded = try? await Catalog.album(album.id) { tracks = loaded.1 }
            loading = false
        }
    }

    /// One line under the buttons saying where the album stands; nothing once it's yours.
    @ViewBuilder
    private func statusNote(_ status: CatalogAlbumStatus) -> some View {
        let note: (title: String, detail: String)? = {
            switch status {
            case .none: return (String(localized: "Not in your library"),
                                String(localized: "Your home server fetches the album; in a few minutes it shows up here."))
            case .partial(let have, let of): return (String(localized: "\(have) of \(of) in your library"),
                                                     String(localized: "Your server can fetch the missing songs."))
            case .waiting: return (String(localized: "The request is waiting"), String(localized: "Your server takes it on soon."))
            case .adding(let part): return (part.map { String(localized: "Downloading · \(Int($0 * 100)) %") } ?? String(localized: "Downloading…"),
                                            String(localized: "You can leave this screen: it shows up in your library when it's ready."))
            case .failed: return (String(localized: "Didn't work"), String(localized: "Your server couldn't find a source. Try again later."))
            case .inLibrary: return nil
            }
        }()
        if let note {
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title).font(.system(size: 14, weight: .semibold)).foregroundColor(status == .failed ? .red : .fg)
                Text(note.detail).font(.system(size: 13)).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func statusCard(_ album: Catalog.Album, _ status: CatalogAlbumStatus) -> some View {
        let (title, detail, color): (String, String, Color) = {
            switch status {
            case .none: return (String(localized: "Not in your library"),
                                String(localized: "Your home server fetches the album; in a few minutes it shows up here."), .fg)
            case .partial(let have, let of): return (String(localized: "\(have) of \(of) in your library"),
                                                     String(localized: "Your server can fetch the missing songs."), .fg)
            case .waiting: return (String(localized: "The request is waiting"), String(localized: "Your server takes it on soon."), .fg)
            case .adding(let part): return (part.map { String(localized: "Downloading · \(Int($0 * 100)) %") } ?? String(localized: "Downloading…"),
                                            String(localized: "You can leave this screen: it shows up in your library when it's ready."), .accent)
            case .failed: return (String(localized: "Didn't work"), String(localized: "Your server couldn't find a source. Try again later."), .red)
            case .inLibrary: return (String(localized: "In your library"), String(localized: "The album is ready to play."), .accent)
            }
        }()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(color)
                    Text(detail).font(.system(size: 13)).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if status == .inLibrary, let mine = library.ownedAlbum(album) {
                    NavigationLink { CollectionDetailView(collection: .album(mine.id)) } label: {
                        Text("Open").font(.system(size: 14, weight: .semibold)).foregroundColor(.accent)
                            .padding(.horizontal, 14).frame(height: 34).background(Capsule().fill(Color.fill))
                    }
                    .buttonStyle(.plain)
                } else {
                    AlbumActionButton(album: album, large: true).disabled(tracks.isEmpty && loading)
                }
            }
            if case .adding(let part?) = status {
                ProgressBar(value: part, height: 4)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.bg2))
    }
}

/// A thin accent bar on a track.
struct ProgressBar: View {
    let value: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.fill)
                Capsule().fill(Color.accent).frame(width: geometry.size.width * CGFloat(min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.8), value: value)
    }
}

/// An album found on Deezer: opens as the same album in the iTunes catalog (requests carry iTunes ids).
struct MatchedAlbumView: View {
    let album: Deezer.Album
    @State private var match: Catalog.Album?
    @State private var looking = true

    var body: some View {
        Group {
            if let match {
                CatalogAlbumView(album: match)
            } else if looking {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ArtworkView(url: album.cover, size: 200, corner: 10, small: false)
                    Text(album.title).font(.system(size: 20, weight: .bold)).foregroundColor(.fg)
                    Text(album.artist).font(.system(size: 17)).foregroundColor(.accent)
                    Text("This album isn't in the iTunes catalog, so your server can't be asked for it.")
                        .font(.system(size: 14)).foregroundColor(.fg2).multilineTextAlignment(.center).padding(.top, 6)
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.bg)
        .task {
            match = await Catalog.itunesAlbum(title: album.title, artist: album.artist)
            looking = false
        }
    }
}

/// Where a catalog album opens: in your library when it's yours, else its catalog page.
/// A catalog album in a grid or shelf: cover, title, artist and year, and the Add pill under them.
struct CatalogAlbumCard: View {
    let album: Catalog.Album
    var width: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            NavigationLink { CatalogAlbumView(album: album) } label: {
                ArtworkView(url: album.artwork, size: width, corner: 8, small: false)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.shortTitle).font(.system(size: 14, weight: .semibold)).foregroundColor(.fg)
                Text([album.artist, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13)).foregroundColor(.fg2)
            }
            .lineLimit(1)
            AlbumActionButton(album: album)
        }
        .frame(width: width)
    }
}

/// A catalog album in search results: cover, title, "artist · year · state", a bar while it arrives, the pill.
struct CatalogAlbumRow: View {
    let album: Catalog.Album

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        let status = CatalogAlbumStatus.of(album, library: library, requests: requests)
        HStack(spacing: 12) {
            NavigationLink { CatalogAlbumView(album: album) } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: album.artwork, size: 56, corner: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.shortTitle).font(.system(size: 16)).foregroundColor(.fg).lineLimit(1)
                        Text([album.artist, album.year.map(String.init), status.note].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 13)).foregroundColor(.fg2).lineLimit(1)
                        if case .adding(let part?) = status { ProgressBar(value: part).padding(.top, 4) }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            AlbumActionButton(album: album)
        }
        .frame(minHeight: 76)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.hairline).frame(height: 0.5).padding(.leading, 68) }
        .padding(.horizontal, 20)
    }
}

/// An artist who isn't in your storage (found in search), laid out like your artists' pages: the photo, "Popular",
/// then their discography — anything you've asked for first — each album with how much of it you have and ⊕.
struct CatalogArtistView: View {
    let name: String
    var photo: String? = nil

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var photos = ArtistPhotos.shared
    @State private var albums: [Catalog.Album] = []
    @State private var loading = true

    var body: some View {
        let shelves = ArtistShelves(catalog: albums, mine: [], library: library, requests: requests)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ArtistHero(name: name, url: photo ?? photos.url(for: name))
                Text("Not in your library").font(.system(size: 13)).foregroundColor(.fg2)
                    .padding(.horizontal, 20).padding(.top, 12)
                PopularTracks(artistName: name)
                if !shelves.yours.isEmpty {
                    ArtistShelf(title: "In Your Library") { ForEach(shelves.yours) { album in CatalogAlbumCard(album: album, width: 150) } }
                }
                if !shelves.albums.isEmpty {
                    ArtistShelf(title: "Albums") { ForEach(shelves.albums) { album in CatalogAlbumCard(album: album, width: 150) } }
                }
                if !shelves.singles.isEmpty {
                    ArtistShelf(title: "Singles & EPs") { ForEach(shelves.singles) { album in CatalogAlbumCard(album: album, width: 150) } }
                }
                if loading { HStack { Spacer(); ProgressView(); Spacer() }.padding(30) }
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .dockSpace()
        .task {
            if let artist = await Catalog.findArtist(named: name) {
                albums = (try? await Catalog.artistAlbums(artist.id)) ?? []
            }
            loading = false
        }
    }
}

/// A catalog album as a tile that knows whether it's yours: yours opens in your library and shows
/// ☁︎ / ⬇︎ / "n/m"; the rest open the catalog page with its request button.
struct CatalogAlbumLink: View {
    let album: Catalog.Album

    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        // Always the whole album: what's yours is marked on its songs (TG cloud, downloaded arrow).
        NavigationLink { CatalogAlbumView(album: album) } label: {
            CatalogAlbumTile(album: album)
        }
        .buttonStyle(.plain)
    }
}

struct CatalogAlbumTile: View {
    let album: Catalog.Album

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        let mine = library.ownedAlbum(album)
        let state = AlbumState.of(mine, itunesId: album.id, total: album.count, library: library, requests: requests)
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(url: mine?.coverURL ?? album.artwork, corner: 8, small: false)
                .aspectRatio(1, contentMode: .fit)
                .opacity(state == nil ? 0.5 : 1)   // not yours: paler, tap opens the catalog
                .overlay(alignment: .bottomTrailing) {
                    if let state { AlbumBadge(state: state).padding(6) }
                }
            Text(album.shortTitle).font(.system(size: 14, weight: .semibold)).foregroundColor(.fg).lineLimit(1).padding(.top, 7)
            HStack(spacing: 0) {
                Text(album.year.map { String($0) + (state?.caption == nil ? "" : " · ") } ?? "")
                    .foregroundColor(Color.fg2)
                if let state, let caption = state.caption { Text(caption).foregroundColor(state.captionColor) }
            }
            .font(.system(size: 12))
            .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}
