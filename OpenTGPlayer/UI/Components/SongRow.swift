import SwiftUI

/// A song in a list (v2 prototype): number or cover, title and artist, then where it plays from and its length.
struct SongRow: View {
    let song: Song
    var isCurrent = false
    var showArtwork = true
    var number: Int? = nil
    var popular = false           // ⚡ left of the number, in the page's margin (docs/mockups/popular-tracks.html)
    var subtitle: String? = nil   // instead of the artist, e.g. the album on an artist's page
    var divider = false           // a hairline under the text, for rows outside a List

    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        HStack(spacing: number == nil ? 12 : 14) {
            if let number {
                Text("\(number)")
                    .appFont(15, mono: true)
                    .foregroundColor(isCurrent ? .accent : .fg2)
                    .frame(width: 22, alignment: .trailing)
                    .overlay(alignment: .leading) {
                        if popular {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.accent)
                                .offset(x: -14)
                                .accessibilityLabel("Popular")
                        }
                    }
            }
            if showArtwork {
                ArtworkView(url: song.artworkURL, size: 44, corner: 6)
                    .overlay { if isCurrent { PlayingBars(corner: 6) } }
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .appFont(16)
                        .foregroundColor(isCurrent ? .accent : .fg)
                        .lineLimit(1)
                    if number == nil {
                        Text(subtitle ?? song.displayArtist)
                            .appFont(13)
                            .foregroundColor(.fg2)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if song.liked {   // a button: tapping it takes the like off (docs/mockups/album-track-like.html)
                    HeartButton(liked: true, size: 11) { library.toggleLike(song.id) }
                }
                SongStateIcon(song: song)
                // Room for "00:00" whatever the length (or none), so the icons before it stay in one column.
                ZStack(alignment: .trailing) {
                    Text("00:00").hidden()
                    if song.duration > 0 { Text(Format.time(Double(song.duration))) }
                }
                .font(.system(size: 13).monospacedDigit())
                .foregroundColor(.fg2)
            }
            .frame(minHeight: number == nil ? 58 : 48)
            .overlay(alignment: .bottom) {
                if divider { Rectangle().fill(Color.hairline).frame(height: 0.5) }
            }
        }
        .contentShape(Rectangle())
    }
}

/// Where a song plays from (docs/mockups/library-badges.html): downloading, on the phone (accent arrow; grey: it saved itself)
/// or from the TG Library (the cloud).
struct SongStateIcon: View {
    let song: Song
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        Group {
            if library.downloading.contains(song.id) {
                ProgressView().scaleEffect(0.6)
            } else if song.isDownloaded {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 14)).foregroundColor(song.isKept ? .accent : .autoSaved)
                    .accessibilityLabel(song.isKept ? "Downloaded" : "Saved automatically")
            } else {
                TGCloud(size: 16, filled: true, ink: .bg).foregroundColor(.fg)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// The actions every song offers, for context menus and "…" buttons.
struct SongMenuItems: View {
    let song: Song
    var onAddToPlaylist: (Song) -> Void
    var removeFromPlaylist: (() -> Void)? = nil
    var onLink: ((SongLink) -> Void)? = nil   // the player opens links in its own sheet; lists use SongLinks.shared

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        Button { player.playNext(song) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.addToQueue(song) } label: { Label("Play Last", systemImage: "text.append") }
        Divider()
        Button { go(.album) } label: { Label("Go to Album", systemImage: "square.stack") }
        Button { go(.artist) } label: { Label("Go to Artist", systemImage: "music.mic") }
        if !song.isSample { libraryItems }
    }

    private func go(_ kind: SongLinks.Kind) {
        SongLinks.go(kind, from: song, open: onLink)
    }

    @ViewBuilder
    private var libraryItems: some View {
        Divider()
        Button { library.toggleLike(song.id) } label: {
            Label(song.liked ? "Unlike" : "Like", systemImage: song.liked ? "heart.slash" : "heart")
        }
        Button { onAddToPlaylist(song) } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
        if song.isKept {
            Button(role: .destructive) { library.removeDownload(song.id) } label: {
                Label("Remove Download", systemImage: "trash")
            }
        } else if song.isDownloaded {
            Button { library.download(song.id) } label: { Label("Keep on iPhone", systemImage: "arrow.down.circle") }
            Button(role: .destructive) { library.removeDownload(song.id) } label: {
                Label("Remove from iPhone", systemImage: "trash")
            }
        } else {
            Button { library.download(song.id) } label: { Label("Download", systemImage: "arrow.down.circle") }
        }
        if let removeFromPlaylist {
            Button(role: .destructive, action: removeFromPlaylist) {
                Label("Remove from Playlist", systemImage: "minus.circle")
            }
        }
    }
}

/// Picks a playlist to add songs to, or makes a new one.
struct AddToPlaylistSheet: View {
    let songs: [Song]

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Button {
                    newName = ""
                    naming = true
                } label: {
                    Label("New Playlist…", systemImage: "plus")
                        .foregroundColor(.accent)
                }
                .listRowBackground(Color.card)
                ForEach(library.playlists) { playlist in
                    Button {
                        library.add(songs.map { $0.id }, to: playlist.id)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            PlaylistCover(playlist: playlist, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(playlist.name).foregroundColor(.fg)
                                Text(Format.songCount(playlist.songIds.count))
                                    .font(.footnote).foregroundColor(.secondaryText)
                            }
                        }
                    }
                    .listRowBackground(Color.card)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.bg)
            .navigationTitle("Add to Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .alert("New Playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    guard let id = library.createPlaylist(newName) else {
                        return ToastCenter.shared.show(.failed, String(localized: "The playlist could not be saved."), newName)
                    }
                    library.add(songs.map { $0.id }, to: id)
                    dismiss()
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A playlist's cover: its first song's artwork, or a note on a dark square.
struct PlaylistCover: View {
    let playlist: Playlist
    var size: CGFloat? = nil
    var corner: CGFloat = 6
    var small = true

    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        let art = playlist.songIds.lazy.compactMap { library.song($0)?.artworkURL }.first
        if let art {
            ArtworkView(url: art, size: size, corner: corner, small: small)
        } else {
            ZStack {
                LinearGradient(colors: [Color(white: 0.25), Color(white: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note.list")
                    .font(.system(size: (size ?? 120) * 0.36, weight: .medium))
                    .foregroundColor(.white.opacity(0.55))
            }
            .frame(width: size, height: size)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        }
    }
}

/// The Liked Songs cover.
struct LikedCover: View {
    var size: CGFloat? = nil
    var corner: CGFloat = 6

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0x06 / 255, green: 0x47 / 255, blue: 0xC1 / 255), Color(red: 0x13 / 255, green: 0xDC / 255, blue: 0xF6 / 255)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "heart.fill")
                .font(.system(size: (size ?? 120) * 0.38, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: size, height: size)
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// ♡ / ♥ in a row of songs: its own tap inside a row whose tap plays. The hit area reaches past the icon without
/// taking room from the row's text.
struct HeartButton: View {
    let liked: Bool
    var size: CGFloat = 18
    let action: () -> Void
    @State private var beats = 0

    var body: some View {
        Button {
            LikeFeedback.tap(&beats, liked: liked)
            action()
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.17), value: liked)
                .likeSwell(beats)
                .font(.system(size: size, weight: liked ? .regular : .light))
                .foregroundColor(liked ? .accent : .fg2)
                .padding(size < 16 ? 0 : 6)   // small (in a song's row): no room taken beyond the icon's own
                .contentShape(Rectangle().inset(by: -(32 - size) / 2))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }
}
