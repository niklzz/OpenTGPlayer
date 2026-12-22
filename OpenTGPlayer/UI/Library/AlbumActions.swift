import SwiftUI

/// Under an album's title: the TG / iPhone counters, then ♡, ⋯, the add-to-TG pill and Play (or Sample
/// when nothing of the album is in TG yet). The TG counter and ⋯ open the same album menu; the iPhone
/// counter downloads what's in TG or, once everything is downloaded, offers removing the files.
/// On a playlist page (no album/catalog): the phone's download button, ⋯ and Play, as before.
struct AlbumActionsBar: View {
    var album: Album?
    var catalog: Catalog.Album?
    let songs: [Song]
    /// The whole collection for the download button (state, downloading and removing files); nil = `songs`.
    /// Play, Shuffle and the queue commands always act on `songs` — the filtered list on a playlist page.
    var allSongs: [Song]? = nil
    /// What the player shows it plays from; an album's own title when nil.
    var source: String? = nil
    /// Where a play counts in the listening history; an album's own card when nil.
    var collection: SongCollection? = nil
    /// The loaded catalog tracklist, when the album page has it: the counts then come from catalog track ids.
    var tracks: [Catalog.Track]? = nil
    var onPlay: (() -> Void)? = nil          // the catalog page plays the samples when nothing is yours
    var onRemoved: (() -> Void)? = nil       // after hide / delete from Telegram: the page closes
    var showDownload = true                  // Downloaded is all on the phone already
    var onRename: (() -> Void)? = nil        // a playlist's own items in ⋯
    var onDelete: (() -> Void)? = nil
    var onAddSongs: (() -> Void)? = nil      // a playlist's own: pick songs from the library

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @State private var playlistTarget = false
    @State private var showArtist = false
    @State private var confirmation: AlbumConfirmation?
    @State private var likeBeats = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var fileSongs: [Song] { allSongs ?? songs }
    private var isAlbum: Bool { album != nil || catalog != nil }

    private var counts: AlbumCounts {
        if let tracks, !tracks.isEmpty {
            return library.albumCounts(tracks: tracks, total: catalog?.count ?? tracks.count)
        }
        if let album {
            let catalogTotal = catalog?.count ?? 0
            let total = catalogTotal > 0 ? catalogTotal : library.knownAlbumTotal(catalogId: album.itunesId)
            return library.albumCounts(album: album, total: total > 0 ? total : nil)
        }
        if let catalog {
            let total = catalog.count > 0 ? catalog.count : (Catalog.cachedCount(id: catalog.id) ?? 0)
            return AlbumCounts(total: total, inTG: 0, onPhone: 0)
        }
        return AlbumCounts(total: 0, inTG: 0, onPhone: 0)
    }

    private var confirmInfo: AlbumConfirmInfo? {
        guard let album else { return nil }
        return library.albumConfirmInfo(for: album, catalog: catalog, tracks: tracks, counts: counts,
                                        hasDownloads: fileSongs.contains(where: \.isDownloaded))
    }

    private var isDownloading: Bool {
        (songs + fileSongs).contains { library.downloading.contains($0.id) }
    }

    var body: some View {
        VStack(spacing: 14) {
            if isAlbum {
                // docs/mockups/album-header-two-pills.html (A): ♡ and ⋯ at the end of the counts, then Play and
                // Add side by side in halves (one alone: the whole width); big text: one under the other.
                HStack(spacing: 12) {
                    countsRow
                    iconButtons
                }
                if typeSize.isAccessibilitySize {
                    VStack(spacing: 12) { playButton; requestControl }
                } else {
                    HStack(spacing: 12) { playButton; requestControl }
                }
                if orderFailed {
                    Text(counts.failedNote).appFont(13).foregroundColor(.orange).multilineTextAlignment(.center)
                        .padding(.top, -5)
                        .accessibilityIdentifier("orderFailed")
                }
            } else if typeSize.isAccessibilitySize {   // big text: the icons in a row, then the pills one under another
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 22) { iconButtons }
                    requestControl
                    playButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 22) {
                    iconButtons
                    Spacer(minLength: 0)
                    requestControl
                    playButton
                }
            }
        }
        .sheet(isPresented: $playlistTarget) { AddToPlaylistSheet(songs: songs) }
        .sheet(isPresented: $showArtist) {
            if let album { NavigationStack { ArtistView(topicId: album.topicId) } }
        }
        .albumConfirmationSheet($confirmation) { onRemoved?() }
    }

    @ViewBuilder
    private var iconButtons: some View {
        if isAlbum {
            likeButton
            Menu { albumMenu } label: {
                Image(systemName: "ellipsis").font(.system(size: 21, weight: .bold)).foregroundColor(.fg).frame(width: 34, height: 34).tapTarget()
            }
            .accessibilityLabel("More")
        } else {
            if showDownload && !fileSongs.isEmpty {
                AlbumDownloadButton(album: album, catalog: catalog, songs: fileSongs)
            }
            Menu { playlistMenu } label: {
                Image(systemName: "ellipsis").font(.system(size: 21, weight: .bold)).foregroundColor(.fg).frame(width: 34, height: 34).tapTarget()
            }
            .accessibilityLabel("More")
        }
    }

    // MARK: Counts

    private var countsRow: some View {
        HStack(spacing: 10) {
            Menu { albumMenu } label: {
                HStack(spacing: 6) {
                    TGCloud(size: 18, filled: true, ink: .bg).foregroundColor(.fg)
                    Text(verbatim: "TG \(counts.text(counts.inTG))")
                        .appFont(14, .semibold)
                        .lineLimit(1)
                        .foregroundColor(.fg)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Capsule().fill(Color.fill))
            }
            .accessibilityLabel(Text(verbatim: "Album menu, TG \(counts.text(counts.inTG))"))
            Button { phoneTapped() } label: {
                HStack(spacing: 6) {
                    if isDownloading {
                        ProgressView().scaleEffect(0.7).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: counts.onPhone > 0 && counts.onPhone >= counts.inTG && counts.inTG > 0
                              ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    Text(verbatim: "iPhone \(counts.text(counts.onPhone))")
                        .appFont(14, .semibold)
                        .lineLimit(1)
                }
                .foregroundColor(counts.inTG > 0 ? .accent : .fg3)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Capsule().fill(Color.fill))
            }
            .buttonStyle(.plain)
            .disabled(counts.inTG == 0 || isDownloading)
            .accessibilityLabel(Text(verbatim: "iPhone \(counts.text(counts.onPhone))"))
            Spacer(minLength: 0)
        }
    }

    /// Downloads what's in TG and not on the phone yet; when all of it is downloaded, asks before removing
    /// the files. Never orders anything: the add-to-TG pill is separate (13/1/1 can order the missing 12).
    private func phoneTapped() {
        guard counts.inTG > 0 else { return }
        if counts.onPhone >= counts.inTG {
            if let info = confirmInfo {
                confirmation = AlbumConfirmation(kind: .removeDownloads, info: info)
            }
            return
        }
        var seen = Set<String>()
        let candidates = songs.isEmpty ? fileSongs : songs
        for song in candidates where !song.isSample {
            let key = song.trackUid ?? song.id
            guard seen.insert(key).inserted else { continue }
            if !song.isDownloaded { library.download(song.id) }
        }
    }

    // MARK: Controls

    private var likeButton: some View {
        let liked = album?.liked ?? catalog.map(library.isLiked) ?? false
        return Button {
            LikeFeedback.tap(&likeBeats, liked: liked)
            if let album { library.toggleLike(album) } else if let catalog { library.toggleLike(catalog) }
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.17), value: liked)
                .font(.system(size: 25, weight: .regular))
                .likeSwell(likeBeats)
                .foregroundColor(liked ? .accent : .fg)
                .frame(width: 34, height: 34)
                .tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }

    /// The album was ordered and not all of it came: the same condition as the pill's `.failed`.
    private var orderFailed: Bool {
        guard let catalog, library.storage != nil, !requests.isSending(album: catalog.id) else { return false }
        return !(counts.total > 0 && counts.inTG >= counts.total) && requests.latest(album: catalog.id)?.status == .failed
    }

    /// The add-to-TG pill: Add N / waiting / working / Get N after a failure. Hidden once 13/13 is in TG and in guest mode.
    @ViewBuilder
    private var requestControl: some View {
        if let catalog, library.storage != nil {
            let total = counts.total
            let complete = total > 0 && counts.inTG >= total
            if !complete {
                if requests.isSending(album: catalog.id) {
                    waitingPill(String(localized: "Waiting"))
                } else if let request = requests.latest(album: catalog.id), request.status != .done {
                    switch request.status {
                    case .sending, .queued:
                        waitingPill(String(localized: "Waiting"))
                    case .working:
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.75).tint(.fg2)
                            if total > 0 {
                                Text(verbatim: "\(Int(Double(min(counts.inTG, total)) / Double(total) * 100)) %")
                            } else {
                                Text(String(localized: "Adding…"))
                            }
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.fg2)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: isAlbum ? .infinity : nil)
                        .frame(height: 44)
                        .background(Capsule().fill(Color.fill))
                    case .failed:
                        pill(counts.retryTitle, systemImage: counts.inTG > 0 ? "arrow.down" : "plus", primary: false) {
                            requests.retry(request)
                        }
                    case .done:
                        EmptyView()
                    }
                } else if total == 0 && counts.inTG > 0 {
                    // Release size unknown: nothing to compare the missing tracks against.
                    EmptyView()
                } else {
                    let missing = max(total - counts.inTG, 0)
                    pill(missing > 0 ? String(localized: "Add \(missing)") : String(localized: "Add to TG"),
                         systemImage: "plus", primary: false) {
                        requests.request(album: catalog)
                    }
                }
            }
        }
    }

    private func waitingPill(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock").font(.system(size: 15, weight: .semibold))
            Text(text).appFont(15, .semibold)
        }
        .foregroundColor(.fg2)
        .padding(.horizontal, 14)
        .frame(maxWidth: isAlbum ? .infinity : nil)
        .frame(height: 44)
    }

    private func pill(_ title: String, systemImage: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .appFont(17, .semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundColor(primary ? .accentInk : .fg)
                .padding(.horizontal, isAlbum ? 12 : 24)
                .frame(maxWidth: isAlbum ? .infinity : nil)
                .frame(height: 46)
                .background(Capsule().fill(primary ? Color.accent : Color.fill))
        }
        .buttonStyle(.plain)
    }

    /// Play · N when the album has full tracks in TG; Sample when none are in TG but a preview exists;
    /// nothing at all on an album without either. Playlists keep the plain Play pill.
    @ViewBuilder
    private var playButton: some View {
        if !songs.isEmpty {
            pill(String(localized: "Play"),   // how many: the TG count above (album-header-two-pills.html)
                 systemImage: "play.fill", primary: true) {
                player.play(songs, from: playSource, collection: playCollection)
            }
        } else if isAlbum, let onPlay {
            pill(String(localized: "Sample"), systemImage: "play.fill", primary: true, action: onPlay)
        } else if !isAlbum {
            Label("Play", systemImage: "play.fill")
                .appFont(17, .semibold)
                .foregroundColor(.fg3)
                .padding(.horizontal, 24)
                .frame(height: 46)
                .background(Capsule().fill(Color.fill))
                .opacity(0.4)
        }
    }

    // MARK: Menus

    @ViewBuilder
    private var albumMenu: some View {
        if !songs.isEmpty {
            Button { player.playShuffled(songs, from: playSource, collection: playCollection) } label: { Label("Shuffle", systemImage: "shuffle") }
            Button { player.playNext(songs) } label: { Label("Play Next", systemImage: "text.insert") }
            Button { player.playLast(songs) } label: { Label("Play Last", systemImage: "text.append") }
            Button { playlistTarget = true } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
        }
        if let info = confirmInfo {
            AlbumMenuManagement(info: info) { kind in
                confirmation = AlbumConfirmation(kind: kind, info: info)
            }
        }
        if album != nil {
            Divider()
            Button { showArtist = true } label: { Label("Go to Artist", systemImage: "music.mic") }
        } else if let catalog, library.isLiked(catalog) {
            Divider()
            Button(role: .destructive) { library.toggleLike(catalog) } label: { Label("Remove from Library", systemImage: "heart.slash") }
        }
    }

    @ViewBuilder
    private var playlistMenu: some View {
        if !songs.isEmpty {
            Button { player.playShuffled(songs, from: playSource, collection: playCollection) } label: { Label("Shuffle", systemImage: "shuffle") }
            Button { player.playNext(songs) } label: { Label("Play Next", systemImage: "text.insert") }
            Button { player.playLast(songs) } label: { Label("Play Last", systemImage: "text.append") }
            Button { playlistTarget = true } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
        }
        if let onAddSongs {
            Button(action: onAddSongs) { Label("Add Songs", systemImage: "plus") }
        }
        if onRename != nil || onDelete != nil {
            Divider()
            if let onRename { Button(action: onRename) { Label("Rename", systemImage: "pencil") } }
            if let onDelete { Button(role: .destructive, action: onDelete) { Label("Delete Playlist", systemImage: "trash") } }
        }
    }

    private var playSource: String? { source ?? album?.title ?? catalog?.title }
    private var playCollection: SongCollection? { collection ?? album.map { .album($0.id) } }
}

/// The download button on a playlist page: downloads every song of the list, or, once all of it is on
/// the phone, asks before removing the files. Albums use the counters in AlbumActionsBar instead.
struct AlbumDownloadButton: View {
    var album: Album?
    var catalog: Catalog.Album?
    let songs: [Song]

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @State private var confirmRemove = false
    @State private var spin = false

    private enum Step: Equatable {
        case notInTG, waiting, addingTG(Double?), partTG(Double), failed, inTG, loading(Double), partPhone(Double), onPhone
    }

    private var step: Step {
        if album == nil, let catalog {
            switch CatalogAlbumStatus.of(catalog, library: library, requests: requests) {
            case .none: return .notInTG
            case .waiting: return .waiting
            case .adding(let part): return .addingTG(part)
            case .failed: return .failed
            case .partial(let have, let of): return .partTG(Double(have) / Double(max(of, 1)))
            case .inLibrary: return .inTG
            }
        }
        if let album {
            switch AlbumState.of(album, total: catalog?.count, library: library, requests: requests) {
            case .waiting?: return .waiting
            case .adding(let have, let of)?: return .addingTG(of > 0 ? Double(have) / Double(of) : nil)
            case .failed?: return .failed
            default: break
            }
        }
        let have = songs.filter(\.isDownloaded).count
        if songs.contains(where: { library.downloading.contains($0.id) }) { return .loading(Double(have) / Double(max(songs.count, 1))) }
        if !songs.isEmpty && have == songs.count { return .onPhone }
        if have > 0 { return .partPhone(Double(have) / Double(songs.count)) }
        if let total = catalog?.count, total > songs.count, !songs.isEmpty { return .partTG(Double(songs.count) / Double(total)) }
        return .inTG
    }

    var body: some View {
        // A guest (no storage yet) has nothing to download from or order; the action is hidden.
        if library.storage != nil {
            let step = step
            Button { act(step) } label: { icon(step).frame(width: 34, height: 34).tapTarget() }
                .buttonStyle(.plain)
                .disabled(step == .waiting || isBusy(step))
                .accessibilityLabel(label(step))
                .confirmationDialog("Remove from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible) {
                    Button("Remove Downloads", role: .destructive) { songs.forEach { library.removeDownload($0.id) } }
                } message: {
                    Text("The songs stay in your TG Library and play from Telegram.")
                }
        }
    }

    private func isBusy(_ step: Step) -> Bool {
        switch step {
        case .addingTG, .loading: return true
        default: return false
        }
    }

    private func act(_ step: Step) {
        switch step {
        case .notInTG, .partTG:
            if let catalog { requests.request(album: catalog) } else { download() }
        case .failed:
            if let id = catalog?.id ?? album?.itunesId, let request = requests.latest(album: id) { requests.retry(request) }
        case .inTG, .partPhone: download()
        case .onPhone: confirmRemove = true
        default: break
        }
    }

    private func download() { songs.filter { !$0.isDownloaded }.forEach { library.download($0.id) } }

    @ViewBuilder
    private func icon(_ step: Step) -> some View {
        switch step {
        case .notInTG:
            Image(systemName: "plus.circle").font(.system(size: 27)).foregroundColor(.fg)
        case .waiting:
            Image(systemName: "clock").font(.system(size: 24)).foregroundColor(.fg2)
        case .addingTG(let part):
            ZStack {
                Circle().stroke(Color.fill, lineWidth: 2.2)
                if let part {
                    Circle().trim(from: 0, to: part).stroke(Color.fg, style: StrokeStyle(lineWidth: 2.4, lineCap: .round)).rotationEffect(.degrees(-90))
                } else {
                    Circle().trim(from: 0, to: 0.3).stroke(Color.fg, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                        .rotationEffect(.degrees(spin ? 360 : 0))
                        .animation(.linear(duration: 1.1).repeatForever(autoreverses: false), value: spin)
                        .onAppear { spin = true }
                }
                TGCloud(size: 15, filled: true, ink: .bg).foregroundColor(.fg)
            }
            .padding(3)
        case .partTG(let part):
            ZStack {
                Circle().stroke(Color.fill, lineWidth: 2.2)
                Circle().trim(from: 0, to: part).stroke(Color.fg, style: StrokeStyle(lineWidth: 2.4, lineCap: .round)).rotationEffect(.degrees(-90))
                TGCloud(size: 15, filled: true, ink: .bg).foregroundColor(.fg)
            }
            .padding(3)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 23)).foregroundColor(.orange)
        case .inTG:
            Image(systemName: "arrow.down.circle").font(.system(size: 27)).foregroundColor(.fg)
        case .loading(let part), .partPhone(let part):
            ZStack {
                Circle().stroke(Color.fill, lineWidth: 2.2)
                Circle().trim(from: 0, to: max(part, 0.03)).stroke(Color.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: part)
                Image(systemName: "arrow.down").font(.system(size: 13, weight: .bold)).foregroundColor(.accent)
            }
            .padding(3)
        case .onPhone:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 27)).foregroundColor(.accent)
        }
    }

    private func label(_ step: Step) -> String {
        switch step {
        case .notInTG: return String(localized: "Add to TG Library")
        case .waiting: return String(localized: "Waiting for server")
        case .addingTG: return String(localized: "Adding to TG Library")
        case .partTG: return String(localized: "Add Missing to TG Library")
        case .failed: return String(localized: "Couldn't add · Get Missing")
        case .inTG: return String(localized: "Download to this iPhone")
        case .loading: return String(localized: "Downloading")
        case .partPhone: return String(localized: "Download the Rest")
        case .onPhone: return String(localized: "Downloaded. Remove from this iPhone")
        }
    }
}
