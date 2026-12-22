import SwiftUI

/// Where a catalog item stands for this user, highest first: on the phone, in the storage, asked for, not there.
enum OwnedState: Equatable {
    case downloaded(Song)
    case inLibrary(Song)
    case requested(RequestStore.Status)
    case missing

    @MainActor static func of(_ track: Catalog.Track, library: LibraryStore, requests: RequestStore) -> OwnedState {
        if let song = library.song(of: track) { return song.isDownloaded ? .downloaded(song) : .inLibrary(song) }
        if track.id < 0 {   // a Deezer song (Deezer.Track.catalogTrack): no iTunes ids, so by names
            let request = requests.requests.first { $0.itunesTrack != nil && CatalogMatch.key($0.title) == CatalogMatch.key(track.title)
                && CatalogMatch.key($0.subtitle).contains(CatalogMatch.key(track.artist)) }
            if let request, request.status != .done { return .requested(request.status) }
            return library.likedCatalogTracks.contains(track.id) ? .requested(.queued) : .missing
        }
        if let request = requests.latest(album: track.albumId, track: track.id) ?? requests.latest(album: track.albumId),
           request.status != .done {
            return .requested(request.status)
        }
        if requests.isSending(album: track.albumId, track: track.id) { return .requested(.sending) }
        // ♥ on it as a sample: the helper brings it in already liked (docs/mockups/sample-like.html)
        if library.likedCatalogTracks.contains(track.id) { return .requested(.queued) }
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
/// `of == 0`: the release size isn't known, so captions show the count without a denominator.
enum AlbumState: Equatable {
    case waiting, failed
    case adding(have: Int, of: Int)   // of = 0: the album's length isn't known
    case inTG(have: Int, of: Int)
    case onPhone(have: Int, of: Int)

    /// Counts come from LibraryStore.albumCounts — the same base as the album page. `total` is the album's
    /// length as the catalog states it; nil: the request's. The song list, once read, comes before both (Catalog.size).
    /// nil: no badge (not yours and not asked for).
    @MainActor static func of(_ album: Album?, itunesId: Int64? = nil, total: Int? = nil,
                              library: LibraryStore, requests: RequestStore) -> AlbumState? {
        let catalogId = itunesId ?? album?.itunesId
        let request = catalogId.flatMap { requests.latest(album: $0) }
        let stated = (total ?? 0) > 0 ? total : request?.total
        let known = catalogId.map { Catalog.size(id: $0, stated: stated) } ?? stated ?? 0
        let counts: AlbumCounts
        if let album {
            counts = library.albumCounts(album: album, total: known > 0 ? known : nil)
        } else {
            counts = AlbumCounts(total: known, inTG: 0, onPhone: 0)
        }
        let release = counts.total > 0 ? max(counts.total, counts.inTG) : 0
        let complete = release > 0 && counts.inTG >= release
        if let catalogId, requests.isSending(album: catalogId), !complete {
            return .waiting
        }
        if let request {
            switch request.status {
            case .sending, .queued: return complete ? nil : .waiting
            case .working: return complete ? nil : .adding(have: counts.inTG, of: release)
            case .failed where counts.inTG == 0 || (release > 0 && counts.inTG < release):
                return .failed
            default: break
            }
        }
        guard counts.inTG > 0 else { return nil }
        let downloading = album.map { library.songs(in: .album($0.id)).contains { library.downloading.contains($0.id) } } ?? false
        if counts.onPhone > 0 || downloading {
            return .onPhone(have: counts.onPhone, of: release)
        }
        return .inTG(have: counts.inTG, of: release)
    }

    /// The line under the tile, when the state needs one. How much is in TG or on the phone is the badge's ring
    /// alone, no words (the user, 2026-12-20).
    var caption: String? {
        switch self {
        case .waiting: return String(localized: "Waiting for server")
        case .adding(let have, let of): return of > have ? String(localized: "Adding to TG… \(have)/\(of)") : String(localized: "Adding to TG…")
        case .failed: return String(localized: "Couldn't add · Get Missing")
        case .inTG, .onPhone: return nil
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
            case .inTG(let have, let of) where of > 0 && have >= of:
                Circle().fill(Color.white)
                TGCloud(size: size * 0.55, filled: true, ink: .white).foregroundColor(.black)
            case .inTG(let have, let of) where of > 0:
                ring(Double(have) / Double(of), .white)
                TGCloud(size: size * 0.5, filled: true).foregroundColor(.white)
            case .inTG:
                Circle().fill(Color.black.opacity(0.65))
                TGCloud(size: size * 0.5, filled: true).foregroundColor(.white)
            case .onPhone(let have, let of) where of > 0 && have >= of:
                Circle().fill(Color.accent)
                Image(systemName: "arrow.down").font(.system(size: size * 0.5, weight: .bold)).foregroundColor(.white)
            case .onPhone(let have, let of) where of > 0:
                ring(Double(have) / Double(of), .accent)
                Image(systemName: "arrow.down").font(.system(size: size * 0.42, weight: .bold)).foregroundColor(.accent)
            case .onPhone:
                Circle().fill(Color.black.opacity(0.65))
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
        case .inTG(let have, let of):
            if of > 0 { return have < of ? "\(have) of \(of) in TG Library" : "In TG Library" }
            return "\(have) in TG Library"
        case .onPhone(let have, let of):
            if of > 0 { return have < of ? "\(have) of \(of) downloaded" : "Downloaded" }
            return "\(have) downloaded"
        }
    }
}

/// The one icon a catalog row shows for its state (docs/catalog-search.md).
struct StateBadge: View {
    let state: OwnedState

    var body: some View {
        Group {
            switch state {
            case .downloaded(let song):
                Image(systemName: "arrow.down.circle.fill").foregroundColor(song.isKept ? .accent : .autoSaved)
                    .accessibilityLabel(song.isKept ? "Downloaded" : "Saved automatically")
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
    var onPlaySample: ((Catalog.Track) -> Void)? = nil   // the same for a song you don't have: its sample in the album's queue
    var onAddToPlaylist: ((Song) -> Void)? = nil // with it, a song you have gets its usual menu

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @State private var asking = false
    @State private var albumFailed = false

    var body: some View {
        let state = OwnedState.of(track, library: library, requests: requests)
        HStack(spacing: 12) {
            Button { tap(state) } label: {
                HStack(spacing: 12) {
                    if let number {
                        Text("\(number)").appFont(15).foregroundColor(.secondaryText).frame(width: 26)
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
                            .overlay { if isCurrent(state) { PlayingBars(corner: 6) } }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).appFont(16).foregroundColor(isCurrent(state) ? .accent : .fg).lineLimit(1)
                        Text("\(track.artist) · \(Format.time(Double(track.duration)))")
                            .appFont(13).foregroundColor(.secondaryText).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 8) {
                if state.song == nil, track.preview != nil {
                    Text(String(localized: "30 s"))
                        .appFont(11, .semibold)
                        .foregroundColor(.fg2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.fill))
                        .accessibilityLabel("30 second preview")
                }
                if library.storage != nil {   // docs/mockups/album-track-like.html
                    HeartButton(liked: library.isLiked(track)) { library.toggleLike(track) }
                }
                if !(library.storage == nil && state == .missing) {
                    Button { badgeTapped(state) } label: {
                        if case .inLibrary(let song) = state, library.downloading.contains(song.id) {
                            ProgressView().scaleEffect(0.75).frame(width: 30, height: 30).accessibilityLabel("Downloading")
                        } else {
                            StateBadge(state: state)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .confirmationDialog("Add “\(track.title)” to TG Library", isPresented: $asking, titleVisibility: .visible) {
            Button("Only This Song") { requests.request(track: track) }
            Button("The Whole Album") { wholeAlbum() }
        } message: {
            Text("Your server gets it into your library.")
        }
        .albumLookupFailedAlert($albumFailed) { wholeAlbum() }
        .contextMenu {
            if let onAddToPlaylist, let song = state.song {
                SongMenuItems(song: song, onAddToPlaylist: onAddToPlaylist)
            }
        }
    }

    private func tap(_ state: OwnedState) {
        switch state {
        case .downloaded(let song), .inLibrary(let song): play(song)
        default:
            // No preview URL: the row only offers the request (the badge); tap doesn't play anything.
            guard track.preview != nil else { return }
            if player.current?.sample?.id == track.id { return player.togglePlay() }
            if let onPlaySample { onPlaySample(track) } else { player.playSample(track) }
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
        case .downloaded(let song):   // the grey arrow: keep it, as from the cloud
            if song.isKept { play(song) } else { library.download(song.id) }
        default: break
        }
    }

    /// Asks the server for the whole album; iTunes not returning it never turns into a song request.
    private func wholeAlbum() {
        Task {
            if !(await requests.requestAlbum(itunesId: track.albumId)) { albumFailed = true }
        }
    }
}

/// One album page for the catalog and the library: cover, title, artist, the TG / iPhone counters and actions,
/// then the whole catalog tracklist with per-track TG / iPhone state. The tracklist comes from the catalog
/// or its saved copy; with no connection and no saved copy the library's own tracks are shown with a note.
struct CatalogAlbumView: View {
    let album: Catalog.Album
    var libraryAlbumKey: String? = nil   // the library card this was opened from, when known
    var offline = false                  // from the Library's Downloaded filter: Play takes only what's on the phone
    var loadAlbum: (Int64) async throws -> (album: Catalog.Album, tracks: [Catalog.Track], fromCache: Bool) = Catalog.albumForViewing

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var loadedAlbum: Catalog.Album?
    @State private var tracks: [Catalog.Track] = []
    @State private var loading = true
    @State private var catalogFailed = false
    @State private var fromCache = false
    @State private var loadAttempt = 0
    @State private var playlistTarget: Song?

    /// Fresh metadata when the catalog answered; the passed-in album until then (it may be partial).
    private var full: Catalog.Album {
        if let loadedAlbum { return loadedAlbum }
        if tracks.isEmpty { return album }
        return Catalog.Album(id: album.id, title: album.title, artist: album.artist, artistId: album.artistId,
                             year: album.year, count: tracks.count, artwork: album.artwork, link: album.link)
    }

    /// The library card for this release: the one it was opened from, the card carrying its iTunes id,
    /// else the one card whose tracks are linked to this album's tracks in links.json (never a name match).
    private var card: Album? {
        if let key = libraryAlbumKey, let hinted = library.album(key), hinted.itunesId == nil || hinted.itunesId == full.id {
            return hinted
        }
        if let owned = library.ownedAlbum(full) { return owned }
        guard !tracks.isEmpty else { return nil }
        let keys = Set(tracks.compactMap { library.ownedSong($0)?.albumKey })
        guard keys.count == 1, let key = keys.first, let linked = library.album(key) else { return nil }
        return linked.itunesId == nil || linked.itunesId == full.id ? linked : nil
    }

    private var counts: AlbumCounts {
        if !tracks.isEmpty { return library.albumCounts(tracks: tracks) }
        let total = Catalog.size(id: full.id, stated: full.count)
        if let card { return library.albumCounts(album: card, total: total > 0 ? total : nil) }
        return AlbumCounts(total: total, inTG: 0, onPhone: 0)
    }

    /// The whole album in its order for the player: your songs in full, the others as their 30-second samples
    /// (none: left out), so Next and Previous go through the album as listed.
    private var albumQueue: [Song] {
        var seen = Set<String>()
        return tracks.compactMap { track in
            if let song = library.song(of: track) { return seen.insert(song.id).inserted ? song : nil }
            return track.preview == nil ? nil : Song(sample: track)
        }
    }

    private func playAlbum(from isFirst: (Song) -> Bool) {
        let queue = albumQueue
        player.play(queue, startAt: queue.firstIndex(where: isFirst) ?? 0, from: album.title)
    }

    /// The Sample button: the album's samples one after another; again while one of them is on pauses or resumes.
    private func playSamples() {
        if let id = player.current?.sample?.id, player.source == album.title, tracks.contains(where: { $0.id == id }) {
            player.togglePlay()
        } else {
            playAlbum(from: \.isSample)
        }
    }

    /// Library songs for the loaded catalog tracks, in the album's order, one per recording.
    private var ownedSongs: [Song] {
        var seen = Set<String>()
        var list: [Song] = []
        for track in tracks {
            guard let song = library.ownedSong(track), seen.insert(song.id).inserted else { continue }
            list.append(song)
        }
        return list
    }

    var body: some View {
        let full = self.full
        let card = self.card
        let owned = ownedSongs
        let hot = card?.hot ?? []
        ScrollView {
            VStack(spacing: 0) {
                ArtworkView(url: full.artwork, size: 240, corner: 10, small: false)
                    .accessibilityElement()
                    .accessibilityLabel("Cover of \(full.title)")
                    .accessibilityIdentifier("albumCover")
                    .opensCover(full.artwork, corner: 10)
                    .shadow(color: .black.opacity(0.28), radius: 20, y: 14)
                    .padding(.top, 10)
                Text(full.title).appFont(22, .bold).foregroundColor(.fg)
                    .multilineTextAlignment(.center).padding(.top, 18)
                NavigationLink { artistPage(card) } label: {
                    Text(full.artist).appFont(20).foregroundColor(.accent).multilineTextAlignment(.center)
                        .contentShape(Rectangle().inset(by: -10))   // an easier target, the same look
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .accessibilityIdentifier("albumArtist")
                Text([kindLabel(full.kind), full.year.map(String.init),
                      tracks.isEmpty ? nil : Format.songCount(tracks.count)].compactMap { $0 }.joined(separator: " · "))
                    .appFont(13).foregroundColor(.fg2).padding(.top, 4)
                AlbumActionsBar(album: card, catalog: full, songs: offline ? owned.filter(\.isDownloaded) : owned,
                                allSongs: card.map { library.songs(in: .album($0.id)) } ?? [],
                                tracks: tracks.isEmpty ? nil : tracks,
                                onPlay: tracks.contains { $0.preview != nil } ? playSamples : nil,
                                onRemoved: { dismiss() })
                    .padding(.top, 16)
                if offline {
                    OfflineSubsetNote(onPhone: owned.filter(\.isDownloaded).count, total: counts.total).padding(.top, 12)
                }
                if library.storage == nil {
                    noteBlock(title: String(localized: "Telegram isn't connected"),
                              detail: String(localized: "Connect Telegram in Account to get your library and request music."))
                        .padding(.top, 12)
                }
                if loading { ProgressView().padding(30) }
                if catalogFailed || fromCache {
                    offlineNote(hasTracks: !tracks.isEmpty, hasCard: card != nil)
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, 20)
            if !tracks.isEmpty {
                LazyVStack(spacing: 0) {
                    ForEach(tracks) { track in
                        CatalogTrackRow(track: track, number: track.sequence, showArtwork: false,
                                        popular: track.sequence.map(hot.contains) ?? false,
                                        onPlay: { song in playAlbum { $0.id == song.id } },
                                        onPlaySample: { sample in playAlbum { $0.sample?.id == sample.id } },
                                        onAddToPlaylist: { playlistTarget = $0 })
                            .padding(.horizontal, 20)
                            .padding(.vertical, 6)
                    }
                }
                .padding(.top, 10)
            } else if catalogFailed, let card {
                libraryTracks(card)
            }
        }
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .task(id: "\(album.id)#\(loadAttempt)") { await load() }
    }

    /// The artist in your storage (the card's topic, else one with this name), else the catalog's page.
    @ViewBuilder
    private func artistPage(_ card: Album?) -> some View {
        let name = full.artist, key = CatalogMatch.key(name)
        if let mine = card.flatMap({ library.artist($0.topicId) }) ?? library.artists.first(where: { CatalogMatch.key($0.name) == key }) {
            ArtistView(topicId: mine.id)
        } else {
            CatalogArtistView(name: name)
        }
    }

    private func load() async {
        loading = true
        catalogFailed = false
        do {
            let result = try await loadAlbum(album.id)
            guard !Task.isCancelled else { return }
            loadedAlbum = result.album
            tracks = result.tracks
            fromCache = result.fromCache
        } catch {
            guard !Task.isCancelled else { return }
            catalogFailed = true
            fromCache = false
        }
        loading = false
    }

    private func kindLabel(_ kind: String) -> String {
        kind == "single" ? String(localized: "Single") : kind == "ep" ? "EP" : String(localized: "Album")
    }

    private func noteBlock(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title).appFont(14, .semibold).foregroundColor(.fg)
            Text(verbatim: detail).appFont(13).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func offlineNote(hasTracks: Bool, hasCard: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Catalog is unavailable").appFont(14, .semibold).foregroundColor(.fg)
                Text(hasTracks
                     ? String(localized: "Showing the saved tracklist; tracks in your library still play.")
                     : (hasCard ? String(localized: "Showing tracks in your library. Reconnect to see the whole album.")
                                : String(localized: "Check the connection and try again.")))
                    .appFont(13).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Retry") { loadAttempt += 1 }
                .appFont(14, .semibold)
                .foregroundColor(.accent)
        }
    }

    /// Offline without a saved tracklist: the library's own tracks of this album stay usable.
    @ViewBuilder
    private func libraryTracks(_ card: Album) -> some View {
        let songs = library.songs(in: .album(card.id))
        let currentId = player.current?.id
        LazyVStack(spacing: 0) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { offset, song in
                Button { player.play(songs, startAt: offset, from: card.title) } label: {
                    let number = song.trackNo > 0 ? song.trackNo : offset + 1
                    SongRow(song: song, isCurrent: song.id == currentId, showArtwork: false,
                            number: number, popular: card.hot.contains(number), divider: true)
                        .padding(.horizontal, 20)
                }
                .buttonStyle(.plain)
                .contextMenu { SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }) }
            }
        }
        .padding(.top, 10)
    }
}

/// The one place a library album opens from (Home, Library, Search, artist, player links): the catalog
/// album page when the catalog knows the release — by the card's iTunes id, else by exact name as a
/// candidate only (never proof of ownership; editions stay apart) — and the library's own page when it
/// doesn't. Offline the library page still opens and says the catalog is unavailable.
struct AlbumRouteView: View {
    let album: Album
    var offline = false

    @EnvironmentObject private var library: LibraryStore
    @State private var route: Route = .resolving

    private enum Route: Equatable {
        case resolving
        case catalog(Catalog.Album)
        case library(catalogUnavailable: Bool)
    }

    var body: some View {
        Group {
            switch route {
            case .resolving:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.bg)
            case .catalog(let catalog):
                CatalogAlbumView(album: catalog, libraryAlbumKey: album.id, offline: offline)
            case .library(let unavailable):
                CollectionDetailView(collection: .album(album.id), catalogUnavailable: unavailable, offline: offline)
            }
        }
        .task(id: album.id) { await resolve() }
    }

    private func resolve() async {
        let artist = library.artist(album.topicId)?.name ?? ""
        if let itunes = album.itunesId {
            // The catalog page itself reads the fresh album and falls back to the saved tracklist / library.
            route = .catalog(Catalog.Album(id: itunes, title: album.title, artist: artist, artistId: 0,
                                           year: album.year, count: Catalog.cachedCount(id: itunes) ?? 0,
                                           artwork: album.coverURL, link: nil))
            return
        }
        do {
            if let candidate = try await Catalog.findAlbum(title: album.title, artist: artist) {
                route = .catalog(candidate)
            } else {
                route = .library(catalogUnavailable: false)
            }
        } catch {
            route = .library(catalogUnavailable: true)
        }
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
                        .accessibilityElement()
                        .accessibilityLabel("Cover of \(album.title)")
                        .opensCover(album.cover, corner: 10, shadow: 0)
                    Text(album.title).appFont(20, .bold).foregroundColor(.fg)
                    Text(album.artist).appFont(17).foregroundColor(.accent)
                    Text("This album isn't in the iTunes catalog, so your server can't be asked for it.")
                        .appFont(14).foregroundColor(.fg2).multilineTextAlignment(.center).padding(.top, 6)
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
            ZoomLink { CatalogAlbumView(album: album) } label: {
                ArtworkView(url: album.artwork, size: width, corner: 8, small: false)
                    .zoomSource(corner: 8)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 1) {
                Text(album.shortTitle).appFont(14, .semibold).foregroundColor(.fg)
                Text([album.artist, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .appFont(13).foregroundColor(.fg2)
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
            ZoomLink { CatalogAlbumView(album: album) } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: album.artwork, size: 56, corner: 6)
                        .zoomSource(corner: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.shortTitle).appFont(16).foregroundColor(.fg).lineLimit(1)
                        Text([album.artist, album.year.map(String.init), status.note].compactMap { $0 }.joined(separator: " · "))
                            .appFont(13).foregroundColor(.fg2).lineLimit(1)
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
                Text("Not in your library").appFont(13).foregroundColor(.fg2)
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
        ZoomLink { CatalogAlbumView(album: album) } label: {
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
                .zoomSource(corner: 8)
            Text(album.shortTitle).appFont(14, .semibold).foregroundColor(.fg).lineLimit(1).padding(.top, 7)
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
