import SwiftUI

/// Every song in the library, with search and sorting.
struct SongsListView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @AppStorage("songSort") private var sortRaw = SongSort.recent.rawValue
    @State private var query = ""
    @State private var playlistTarget: Song?

    private var sort: SongSort { SongSort(rawValue: sortRaw) ?? .recent }

    var body: some View {
        let shown = library.songs(sortedBy: sort, matching: query)
        let currentId = player.current?.id
        List {
            if query.isEmpty && !shown.isEmpty {
                PlayShuffleButtons(songs: shown)
                    .listRowBackground(Color.bg)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 10, trailing: 20))
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { offset, song in
                Button { player.play(shown, startAt: offset, from: String(localized: "Songs")) } label: {
                    SongRow(song: song, isCurrent: song.id == currentId)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.bg)
                .listRowSeparatorTint(Color.hairline)
                .contextMenu { SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }) }
                .swipeActions(edge: .leading) {
                    Button { library.toggleLike(song.id) } label: {
                        Image(systemName: song.liked ? "heart.slash" : "heart.fill")
                    }
                    .tint(.accent)
                }
                .swipeActions(edge: .trailing) {
                    DownloadSwipe(song: song)
                    Button { player.playNext(song) } label: { Image(systemName: "text.insert") }
                        .tint(.indigo)
                        .accessibilityLabel("Play Next")
                    Button { player.addToQueue(song) } label: { Image(systemName: "text.append") }
                        .tint(.teal)
                        .accessibilityLabel("Play Last")
                    Button { playlistTarget = song } label: { Image(systemName: "text.badge.plus") }
                        .tint(.gray)
                }
            }
            if shown.isEmpty {
                Text(query.isEmpty ? "No songs yet." : "No songs match “\(query)”.")
                    .foregroundColor(.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .listRowBackground(Color.bg)
                    .listRowSeparator(.hidden)
            }
        }
        .darkList()
        .navigationTitle("Songs")
        .searchable(text: $query, prompt: "Find in Songs")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Sort By", selection: $sortRaw) {
                        ForEach(SongSort.allCases) { option in
                            Text(option.rawValue).tag(option.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
        }
        .dockSpace()
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
    }
}

/// The Play and Shuffle buttons at the top of a list of songs.
struct PlayShuffleButtons: View {
    let songs: [Song]
    var source: String? = String(localized: "Songs")
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side; one over the other when the text is too big for two in a row.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            button("Play", "play.fill") { player.play(songs, from: source) }
            button("Shuffle", "shuffle") { player.playShuffled(songs, from: source) }
        }
    }

    private func button(_ title: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .appFont(17, .semibold)
                .foregroundColor(.accent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.fill))
        }
        .buttonStyle(.plain)
        .disabled(songs.isEmpty)
    }
}

/// An album's songs on the phone: where they stand, and one button to fetch the rest or take them off.
struct AlbumDownloadCard: View {
    let songs: [Song]

    @EnvironmentObject private var library: LibraryStore
    @State private var confirmRemove = false

    var body: some View {
        let done = songs.filter(\.isKept).count
        let busy = songs.contains { library.downloading.contains($0.id) }
        let all = !songs.isEmpty && done == songs.count
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 16))
                .foregroundColor(done > 0 || busy ? .accent : .fg3)
            Text(all ? String(localized: "The whole album is on this iPhone")
                 : busy ? String(localized: "Downloading \(done) of \(songs.count)…")
                 : done > 0 ? String(localized: "Downloaded \(done) of \(songs.count)")
                 : String(localized: "Not downloaded — plays from TG"))
                .font(.system(size: 14))
                .foregroundColor(.fg2)
                .lineLimit(1)
            Spacer(minLength: 4)
            if !busy {
                Button(all ? "Remove" : "Download All") {
                    if all { confirmRemove = true } else { songs.filter { !$0.isKept }.forEach { library.download($0.id) } }
                }
                .appFont(14, .semibold)
                .foregroundColor(.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bg2))
        .confirmationDialog("Remove from this iPhone?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove Downloads", role: .destructive) { songs.forEach { library.removeDownload($0.id) } }
        } message: {
            Text("The songs stay in your TG Library and play from Telegram.")
        }
    }
}

/// Swipe left on a song: keep it on the phone, or take it off.
struct DownloadSwipe: View {
    let song: Song
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        if song.isDownloaded {
            Button(role: .destructive) { library.removeDownload(song.id) } label: {
                Label(song.isKept ? "Remove Download" : "Remove from iPhone", systemImage: "trash")
            }
            if !song.isKept {
                Button { library.download(song.id) } label: { Label("Keep on iPhone", systemImage: "arrow.down.circle") }
                    .tint(.green)
            }
        } else if !library.downloading.contains(song.id) {
            Button { library.download(song.id) } label: { Label("Download", systemImage: "arrow.down.circle") }
                .tint(.green)
        }
    }
}
