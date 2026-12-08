import SwiftUI

/// Under an album's title, Yandex Music style (docs/mockups/album-actions-icons.html): ♡, the download button, ⋯,
/// and a big Play on the right. For an album of yours (`album`) or one from the catalog (`catalog`), or both.
/// With neither it heads a playlist, Liked or Downloaded (docs/mockups/playlist-actions.html): no ♡.
struct AlbumActionsBar: View {
    var album: Album?
    var catalog: Catalog.Album?
    let songs: [Song]
    var onPlay: (() -> Void)? = nil          // the catalog page plays previews when nothing is yours
    var onRemoved: (() -> Void)? = nil       // after "delete from Telegram": the page closes
    var showDownload = true                  // Downloaded is all on the phone already
    var onRename: (() -> Void)? = nil        // a playlist's own items in ⋯
    var onDelete: (() -> Void)? = nil

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @State private var playlistTarget = false
    @State private var removing = false
    @State private var showArtist = false

    var body: some View {
        let liked = album?.liked ?? catalog.map(library.isLiked) ?? false
        HStack(spacing: 22) {
            if album != nil || catalog != nil {
                Button {
                    if let album { library.toggleLike(album) } else if let catalog { library.toggleLike(catalog) }
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundColor(liked ? .accent : .fg)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(liked ? "Unlike" : "Like")
            }

            if showDownload && (album != nil || catalog != nil || !songs.isEmpty) {
                AlbumDownloadButton(album: album, catalog: catalog, songs: songs)
            }

            Menu { menu } label: {
                Image(systemName: "ellipsis").font(.system(size: 21, weight: .bold)).foregroundColor(.fg).frame(width: 34, height: 34)
            }
            .accessibilityLabel("More")

            Spacer(minLength: 0)
            Button {
                if !songs.isEmpty { player.play(songs) } else { onPlay?() }
            } label: {
                Label("Play", systemImage: "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.accentInk)
                    .padding(.horizontal, 24)
                    .frame(height: 46)
                    .background(Capsule().fill(Color.accent))
            }
            .buttonStyle(.plain)
            .disabled(songs.isEmpty && onPlay == nil)
            .opacity(songs.isEmpty && onPlay == nil ? 0.4 : 1)
        }
        .sheet(isPresented: $playlistTarget) { AddToPlaylistSheet(songs: songs) }
        .sheet(isPresented: $showArtist) {
            if let album { NavigationStack { ArtistView(topicId: album.topicId) } }
        }
        .confirmationDialog("Remove “\(album?.title ?? "")”?", isPresented: $removing, titleVisibility: .visible) {
            Button("Hide on This iPhone") { if let album { library.hide(album); onRemoved?() } }
            Button("Delete from Telegram for Good", role: .destructive) {
                guard let album else { return }
                Task { if await library.deleteFromTelegram(album) { onRemoved?() } }
            }
        } message: {
            Text("Hidden albums stay in Telegram: Account → Hidden brings them back. Deleting removes the card and songs from the storage on every device. Songs downloaded to this iPhone are removed either way.")
        }
    }

    @ViewBuilder
    private var menu: some View {
        if !songs.isEmpty {
            Button { player.playShuffled(songs) } label: { Label("Shuffle", systemImage: "shuffle") }
            Button {
                if player.current == nil { player.play(songs) } else { songs.reversed().forEach { player.playNext($0) } }
            } label: { Label("Play Next", systemImage: "text.insert") }
            Button { playlistTarget = true } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
        }
        if onRename != nil || onDelete != nil {
            Divider()
            if let onRename { Button(action: onRename) { Label("Rename", systemImage: "pencil") } }
            if let onDelete { Button(role: .destructive, action: onDelete) { Label("Delete Playlist", systemImage: "trash") } }
        }
        if album != nil {
            Button { showArtist = true } label: { Label("Go to Artist", systemImage: "music.mic") }
            Divider()
            Button(role: .destructive) { removing = true } label: { Label("Remove from Library…", systemImage: "trash") }
        } else if let catalog, library.isLiked(catalog) {
            Divider()
            Button(role: .destructive) { library.toggleLike(catalog) } label: { Label("Remove from Library", systemImage: "heart.slash") }
        }
    }
}

/// One button for the whole way an album goes: into your TG Library (the server fetches it), then onto this phone.
/// White is Telegram, the accent is the phone; a ring shows how much of it is there.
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
        let step = step
        Button { act(step) } label: { icon(step).frame(width: 34, height: 34) }
            .buttonStyle(.plain)
            .disabled(step == .waiting || isBusy(step))
            .accessibilityLabel(label(step))
            .confirmationDialog("Remove from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove Downloads", role: .destructive) { songs.forEach { library.removeDownload($0.id) } }
            } message: {
                Text("The songs stay in your TG Library and play from Telegram.")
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
        case .failed: return String(localized: "Couldn't add · Retry")
        case .inTG: return String(localized: "Download to this iPhone")
        case .loading: return String(localized: "Downloading")
        case .partPhone: return String(localized: "Download the Rest")
        case .onPhone: return String(localized: "Downloaded. Remove from this iPhone")
        }
    }
}
