import SwiftUI

/// An album, a playlist, Liked Songs or Downloaded (v2 prototype): a centred cover, title, the actions bar,
/// then the songs. Albums show what's on the phone; long lists can be filtered and narrowed to downloads.
struct CollectionDetailView: View {
    let collection: SongCollection
    /// Set by AlbumRouteView when the catalog couldn't be reached and the library card is shown instead.
    var catalogUnavailable = false

    /// `offline`: opened from the Library's Downloaded filter — a list starts narrowed to the phone; an album keeps
    /// every row and plays only what's on the phone. `pickSongs`: a playlist just made, its song picker open.
    init(collection: SongCollection, catalogUnavailable: Bool = false, offline: Bool = false, pickSongs: Bool = false) {
        self.collection = collection
        self.catalogUnavailable = catalogUnavailable
        _offline = State(initialValue: offline)
        _picking = State(initialValue: pickSongs)
    }

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var playlistTarget: Song?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var query = ""
    @State private var offline: Bool
    @State private var picking: Bool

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
        // One filtered list for the rows, Play, Shuffle and the queue commands; counters and file actions use `all`.
        let songs = album != nil ? all : library.songs(in: collection, offline: offline, query: trimmed)
        let currentId = player.current?.id

        ScrollView {
            VStack(spacing: 0) {
                header(all: all, visible: songs)
                if catalogUnavailable {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Catalog is unavailable").appFont(14, .semibold).foregroundColor(.fg)
                        Text("Showing tracks in your library.").appFont(13).foregroundColor(.fg2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                }
                if album == nil && !all.isEmpty {
                    filterBar.padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6)
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { offset, song in
                        Button { player.play(songs, startAt: offset, from: title, collection: collection) } label: {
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
                        .accessibilityIdentifier("row-\(song.id)")
                    }
                }
                .padding(.top, 6)
                if all.isEmpty, playlist != nil {
                    Button { picking = true } label: {
                        Label("Add Songs", systemImage: "plus")
                            .appFont(16, .semibold)
                            .foregroundColor(.fg)
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                            .background(Capsule().fill(Color.fill))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 24)
                    .accessibilityIdentifier("addSongs")
                }
                if songs.isEmpty && !all.isEmpty {
                    VStack(spacing: 10) {
                        Text("No matching songs")
                            .appFont(15)
                            .foregroundColor(.fg2)
                        Button("Reset Filters") {
                            query = ""
                            offline = false
                        }
                        .appFont(15, .semibold)
                        .foregroundColor(.accent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 30)
                } else {
                    Text(songs.isEmpty ? emptyText : footer(songs))
                        .appFont(13)
                        .foregroundColor(.fg2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: songs.isEmpty ? .center : (album != nil ? .leading : .center))
                        .padding(.horizontal, 20)
                        .padding(.top, songs.isEmpty ? 30 : 14)
                }
            }
        }
        .background(Color.bg)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .sheet(isPresented: $picking) {
            if case .playlist(let id) = collection { PlaylistSongPicker(playlistId: id) }
        }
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
        case .playlist: return String(localized: "This playlist is empty.")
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
    private func header(all: [Song], visible: [Song]) -> some View {
        VStack(spacing: 0) {
            Group {
                switch collection {
                case .liked:
                    LikedCover(size: 240, corner: 10)
                case .playlist:
                    if let playlist { PlaylistCover(playlist: playlist, size: 240, corner: 10, small: false) }
                case .album:
                    ArtworkView(url: album?.coverURL ?? all.first?.artworkURL, size: 240, corner: 10, small: false)
                        .accessibilityElement()
                        .accessibilityLabel("Cover of \(title)")
                        .accessibilityIdentifier("albumCover")
                        .opensCover(album?.coverURL ?? all.first?.artworkURL, corner: 10)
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
                .appFont(22, .bold)
                .foregroundColor(.fg)
                .multilineTextAlignment(.center)
                .padding(.top, 18)
                .accessibilityIdentifier("collectionTitle")
            if let album {
                if let artist = library.artist(album.topicId) {
                    NavigationLink { ArtistView(topicId: artist.id) } label: {
                        Text(artist.name).appFont(20).foregroundColor(.accent)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                Text(albumMeta(album))
                    .appFont(13)
                    .foregroundColor(.fg2)
                    .padding(.top, 4)
            } else {
                let downloaded = all.filter(\.isKept).count   // yours; what saved itself shows on its row
                Text([Format.songCount(all.count), Format.length(seconds: all.reduce(0) { $0 + $1.duration }),
                      downloaded > 0 ? String(localized: "\(downloaded) downloaded") : nil].compactMap { $0 }.joined(separator: " · "))
                    .appFont(13)
                    .foregroundColor(.fg2)
                    .padding(.top, 4)
            }
            if let album {
                // From Downloaded: every row stays, Play takes only what's on the phone.
                AlbumActionsBar(album: album, songs: offline ? visible.filter(\.isDownloaded) : visible, allSongs: all,
                                onRemoved: { dismiss() }).padding(.top, 16)
                if offline { OfflineSubsetNote(onPhone: all.filter(\.isDownloaded).count, total: all.count).padding(.top, 12) }
            } else {
                AlbumActionsBar(songs: visible, allSongs: all, source: title, collection: collection,
                                showDownload: collection != .downloaded,
                                onRename: playlist.map { p in { newName = p.name; renaming = true } },
                                onDelete: playlist.map { _ in { confirmDelete = true } },
                                onAddSongs: playlist.map { _ in { picking = true } })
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
                    .appFont(16)
                    .foregroundColor(.fg)
                    .textInputAutocapitalization(.never)
            }
            .foregroundColor(.fg2)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.fill))
            Button { offline.toggle() } label: {
                Label("Offline", systemImage: "arrow.down.to.line")
                    .appFont(14, .medium)
                    .foregroundColor(offline ? .accentInk : .fg)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(offline ? Color.accent : Color.fill))
            }
            .buttonStyle(.plain)
        }
    }
}

/// On an album opened from the Library's Downloaded filter: what Play takes, while the whole tracklist stays.
struct OfflineSubsetNote: View {
    let onPhone: Int
    let total: Int

    var body: some View {
        Label(total > 0 ? String(localized: "Offline: \(onPhone) of \(total) on this iPhone") : String(localized: "Offline: \(onPhone) on this iPhone"),
              systemImage: "arrow.down.circle.fill")
            .appFont(13, .medium)
            .foregroundColor(.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("offlineSubset")
    }
}

/// The library's songs to put into a playlist: find, tap ⊕ (✓ once it's in), Done. Lists everything, whatever
/// filters the Library or the playlist page have on.
struct PlaylistSongPicker: View {
    let playlistId: Int64

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var added: Set<String> = []

    var body: some View {
        let inside = Set(library.playlist(playlistId)?.songIds ?? []).union(added)
        let shown = library.songs(sortedBy: .recent, matching: query.trimmingCharacters(in: .whitespaces))
        NavigationStack {
            List {
                ForEach(shown) { song in
                    let isIn = inside.contains(song.id)
                    Button {
                        guard !isIn else { return }
                        added.insert(song.id)
                        library.add([song.id], to: playlistId)
                    } label: {
                        HStack(spacing: 10) {
                            SongRow(song: song)
                            Image(systemName: isIn ? "checkmark.circle.fill" : "plus.circle")
                                .font(.system(size: 22))
                                .foregroundColor(isIn ? .accent : .fg2)
                                .frame(width: 44, height: 44)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isIn ? String(localized: "\(song.title), in the playlist") : String(localized: "Add \(song.title)"))
                    .listRowBackground(Color.bg)
                    .listRowSeparatorTint(Color.hairline)
                }
                if shown.isEmpty {
                    Text(query.isEmpty ? "No songs yet." : "No songs match “\(query)”.")
                        .foregroundColor(.fg2)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.bg)
                }
            }
            .darkList()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find in Library")
            .navigationTitle("Add Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
