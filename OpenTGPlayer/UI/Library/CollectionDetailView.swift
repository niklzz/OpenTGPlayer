import SwiftUI

/// An album, a playlist, Liked Songs or Downloaded (v2 prototype): a centred cover, title, the actions bar,
/// then the songs. Albums show what's on the phone; long lists can be filtered and narrowed to downloads.
struct CollectionDetailView: View {
    let collection: SongCollection

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var playlistTarget: Song?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var query = ""
    @State private var offline = false

    private var playlist: Playlist? {
        if case .playlist(let id) = collection { return library.playlist(id) }
        return nil
    }

    private var album: Album? {
        if case .album(let key) = collection { return library.album(key) }
        return nil
    }

    private var title: String {
        switch collection {
        case .all: return String(localized: "Songs")
        case .telegram: return "Telegram"
        case .liked: return String(localized: "Liked Songs")
        case .downloaded: return String(localized: "Downloaded")
        case .playlist: return playlist?.name ?? String(localized: "Playlist")
        case .album(let key): return library.album(key)?.title ?? String(localized: "Album")
        case .artist(let id): return library.artist(id)?.name ?? String(localized: "Artist")
        }
    }

    var body: some View {
        let all = library.songs(in: collection)
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let songs = album != nil ? all : LibraryStore.filter(all.filter { !offline || $0.isDownloaded }, query: trimmed)
        let currentId = player.current?.id

        ScrollView {
            VStack(spacing: 0) {
                header(all: all)
                if album == nil && all.count > 12 {
                    filterBar.padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { offset, song in
                        Button { player.play(songs, startAt: offset) } label: {
                            let number = song.trackNo > 0 ? song.trackNo : offset + 1
                            SongRow(song: song, isCurrent: song.id == currentId, showArtwork: album == nil,
                                    number: album != nil ? number : nil, popular: album?.hot.contains(number) ?? false, divider: true)
                                .padding(.leading, 20)
                                .padding(.trailing, 20)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 },
                                          removeFromPlaylist: removeAction(for: song))
                        }
                    }
                }
                .padding(.top, 6)
                Text(songs.isEmpty ? (all.isEmpty ? emptyText : String(localized: "Nothing found")) : footer(songs))
                    .font(.system(size: 13))
                    .foregroundColor(.fg2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: songs.isEmpty ? .center : (album != nil ? .leading : .center))
                    .padding(.horizontal, 20)
                    .padding(.top, songs.isEmpty ? 30 : 14)
            }
        }
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let playlist { library.renamePlaylist(playlist.id, to: newName) } }
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                if let playlist {
                    dismiss()
                    library.deletePlaylist(playlist.id)
                }
            }
        } message: {
            Text("The songs stay in your library.")
        }
    }

    private var emptyText: String {
        switch collection {
        case .liked: return String(localized: "Songs you like show up here.\nTap ♥ in the player, or hold a song.")
        case .downloaded: return String(localized: "Downloaded songs play without a connection.\nHold a song and choose Download.")
        case .playlist: return String(localized: "This playlist is empty.\nHold a song and choose Add to Playlist.")
        default: return String(localized: "No songs here yet.")
        }
    }

    private func removeAction(for song: Song) -> (() -> Void)? {
        guard let playlist else { return nil }
        return { library.remove(song.id, from: playlist.id) }
    }

    private func footer(_ songs: [Song]) -> String {
        Format.songCount(songs.count) + ", " + Format.length(seconds: songs.reduce(0) { $0 + $1.duration })
    }

    @ViewBuilder
    private func header(all: [Song]) -> some View {
        VStack(spacing: 0) {
            Group {
                switch collection {
                case .liked:
                    LikedCover(size: 240, corner: 10)
                case .playlist:
                    if let playlist { PlaylistCover(playlist: playlist, size: 240, corner: 10, small: false) }
                case .album:
                    ArtworkView(url: album?.coverURL ?? all.first?.artworkURL, size: 240, corner: 10, small: false)
                        .overlay(alignment: .bottomTrailing) {
                            if let album, let state = AlbumState.of(album, library: library, requests: requests) {
                                AlbumBadge(state: state, size: 26).padding(8)
                            }
                        }
                default:
                    ArtworkView(url: all.first?.artworkURL, size: 240, corner: 10, small: false)
                }
            }
            .shadow(color: .black.opacity(0.28), radius: 20, y: 14)
            .padding(.top, 10)

            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(.fg)
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            if let album {
                if let artist = library.artist(album.topicId) {
                    NavigationLink { ArtistView(topicId: artist.id) } label: {
                        Text(artist.name).font(.system(size: 20)).foregroundColor(.accent)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                Text(albumMeta(album))
                    .font(.system(size: 13))
                    .foregroundColor(.fg2)
                    .padding(.top, 4)
            } else {
                let downloaded = all.filter(\.isDownloaded).count
                Text([Format.songCount(all.count), Format.length(seconds: all.reduce(0) { $0 + $1.duration }),
                      downloaded > 0 ? String(localized: "\(downloaded) downloaded") : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundColor(.fg2)
                    .padding(.top, 4)
            }
            if let album {
                AlbumActionsBar(album: album, songs: all, onRemoved: { dismiss() }).padding(.top, 16)
            } else {
                AlbumActionsBar(songs: all, showDownload: collection != .downloaded,
                                onRename: playlist.map { p in { newName = p.name; renaming = true } },
                                onDelete: playlist.map { _ in { confirmDelete = true } })
                    .padding(.top, 16)
            }
        }
        .padding(.horizontal, 20)
    }

    private func albumMeta(_ album: Album) -> String {
        let kind = album.kind == "album" ? String(localized: "Album") : album.kind.uppercased() == "EP" ? "EP" : String(localized: "Single")
        return [kind, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
                TextField("Find in Playlist", text: $query)
                    .font(.system(size: 16))
                    .foregroundColor(.fg)
                    .textInputAutocapitalization(.never)
            }
            .foregroundColor(.fg2)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.fill))
            Button { offline.toggle() } label: {
                Label("Offline", systemImage: "arrow.down.to.line")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(offline ? .accentInk : .fg)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(offline ? Color.accent : Color.fill))
            }
            .buttonStyle(.plain)
        }
    }
}

struct PlaylistsView: View {
    @EnvironmentObject private var library: LibraryStore
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        List {
            Button {
                newName = ""
                naming = true
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.raised)
                        Image(systemName: "plus").font(.system(size: 22, weight: .medium)).foregroundColor(.accent)
                    }
                    .frame(width: 56, height: 56)
                    Text("New Playlist…").font(.system(size: 17)).foregroundColor(.accent)
                }
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.bg)
            .listRowSeparatorTint(Color.hairline)

            ForEach(library.playlists) { playlist in
                NavigationLink {
                    CollectionDetailView(collection: .playlist(playlist.id))
                } label: {
                    HStack(spacing: 14) {
                        PlaylistCover(playlist: playlist, size: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name).font(.system(size: 17)).lineLimit(1)
                            Text(Format.songCount(playlist.songIds.count))
                                .font(.system(size: 13)).foregroundColor(.secondaryText)
                        }
                    }
                }
                .listRowBackground(Color.bg)
                .listRowSeparatorTint(Color.hairline)
                .swipeActions {
                    Button(role: .destructive) { library.deletePlaylist(playlist.id) } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .darkList()
        .navigationTitle("Playlists")
        .dockSpace()
        .alert("New Playlist", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { library.createPlaylist(newName) }
        }
    }
}
