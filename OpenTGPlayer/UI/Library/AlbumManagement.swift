import SwiftUI

/// Album management actions that need a confirmation: removing the phone's files, hiding the album on this
/// iPhone, deleting it from Telegram for everyone.
enum AlbumConfirmKind: String {
    case removeDownloads, hide, delete
}

/// What a confirmation sheet shows and acts on: the library card snapshot (with its storage chat), artist,
/// cover and counts at the moment the menu was opened.
struct AlbumConfirmInfo: Hashable {
    let album: Album
    let catalog: Catalog.Album?
    let artist: String
    let cover: String?
    let counts: AlbumCounts
    let hasDownloads: Bool
}

struct AlbumConfirmation: Identifiable {
    let kind: AlbumConfirmKind
    let info: AlbumConfirmInfo

    var id: String { "\(kind.rawValue)-\(info.album.chatId)-\(info.album.id)" }
}

extension LibraryStore {
    /// Sheet info for a library card. With the catalog tracklist loaded the numbers are the album page's own
    /// (counted by track ids); otherwise the card's recordings are counted.
    func albumConfirmInfo(for album: Album, catalog: Catalog.Album? = nil, tracks: [Catalog.Track]? = nil,
                          counts: AlbumCounts? = nil, hasDownloads: Bool? = nil) -> AlbumConfirmInfo {
        let songs = songs(in: .album(album.id))
        let resolved: AlbumCounts
        if let counts {
            resolved = counts
        } else if let tracks, !tracks.isEmpty {
            resolved = albumCounts(tracks: tracks, total: catalog?.count ?? tracks.count)
        } else {
            let size = knownAlbumTotal(catalogId: album.itunesId)
            resolved = albumCounts(album: album, total: size > 0 ? size : nil)
        }
        let artistName = artist(album.topicId)?.name ?? catalog?.artist ?? songs.first?.displayArtist ?? ""
        let cover = catalog?.artwork ?? album.coverURL ?? songs.first?.artworkURL
        return AlbumConfirmInfo(album: album, catalog: catalog, artist: artistName, cover: cover, counts: resolved,
                                hasDownloads: hasDownloads ?? songs.contains(where: \.isDownloaded))
    }
}

/// Album management entries shared by the album page's ⋯ menu, its TG counter and the Library list/grid
/// context menu. With an active request it explains why hiding and deleting wait instead of offering them.
struct AlbumMenuManagement: View {
    let info: AlbumConfirmInfo
    var onConfirm: (AlbumConfirmKind) -> Void

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        let active = requests.isActive(album: info.album.itunesId)
        let deleting = library.isDeleting(info.album)
        Divider()
        if deleting {
            Text("Deleting from Telegram…")
        } else if active {
            Text("Hiding and deleting are available after the request finishes.")
        } else {
            if info.hasDownloads || info.counts.onPhone > 0 {
                Button { onConfirm(.removeDownloads) } label: {
                    Label("Remove Downloads from iPhone", systemImage: "arrow.down.circle")
                }
            }
            Button { onConfirm(.hide) } label: { Label("Hide from Library", systemImage: "eye.slash") }
            Button(role: .destructive) { onConfirm(.delete) } label: {
                Label("Delete from Telegram", systemImage: "trash")
            }
        }
    }
}

/// The bottom sheet for remove-downloads / hide / delete: cover, artist and title, tracks in TG and on the
/// iPhone, what will happen, then the confirm and Cancel buttons. The card is re-checked in the current
/// storage when confirming; a failed delete leaves the card and its downloads in place.
struct AlbumConfirmSheet: View {
    let confirmation: AlbumConfirmation
    var onFinished: (Bool) -> Void = { _ in }

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var working = false

    private var info: AlbumConfirmInfo { confirmation.info }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(sheetTitle).appFont(20, .bold).foregroundColor(.fg)
            HStack(spacing: 12) {
                ArtworkView(url: info.cover, size: 56, corner: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.album.title).appFont(17, .semibold).foregroundColor(.fg).lineLimit(1)
                    Text("\(info.artist) · TG \(info.counts.text(info.counts.inTG)) · iPhone \(info.counts.text(info.counts.onPhone))")
                        .appFont(13).foregroundColor(.fg2).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            Text(detail)
                .appFont(15).foregroundColor(.fg)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { confirm() } label: {
                ZStack {
                    if working { ProgressView().tint(.white) } else { Text(actionLabel) }
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(confirmation.kind == .delete ? Color.red : Color.accent))
            }
            .buttonStyle(.plain)
            .disabled(working)
            Button("Cancel") { dismiss() }
                .appFont(15, .medium)
                .foregroundColor(.accent)
                .frame(maxWidth: .infinity)
                .disabled(working)
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.bg2.ignoresSafeArea())
        .presentationDetents([.height(340)])
        .presentationDragIndicator(.visible)
    }

    private var sheetTitle: LocalizedStringKey {
        switch confirmation.kind {
        case .removeDownloads: return "Remove Downloads from iPhone?"
        case .hide: return "Hide Album?"
        case .delete: return "Delete from Telegram?"
        }
    }

    private var actionLabel: LocalizedStringKey {
        switch confirmation.kind {
        case .removeDownloads: return "Remove Downloads"
        case .hide: return "Hide from Library"
        case .delete: return "Delete Forever"
        }
    }

    private var detail: String {
        let downloaded = info.counts.onPhone
        let files = downloaded > 0
            ? String(localized: " Its downloads (\(Format.songCount(downloaded))) will also be deleted from this iPhone.")
            : ""
        switch confirmation.kind {
        case .removeDownloads:
            return String(localized: "You'll remove \(Format.songCount(downloaded)) from this iPhone. The album stays in Telegram and in your library; tracks can be downloaded again.")
        case .hide:
            return String(localized: "The album will disappear from your library on this iPhone only.") + files + " "
                + String(localized: "It stays in Telegram; you can bring it back in Account → Hidden. Downloads are not restored automatically.")
        case .delete:
            return String(localized: "The album's card and tracks will be removed from Telegram on all devices.") + files + " "
                + String(localized: "Separate copies in playlist topics stay. This can't be undone.")
        }
    }

    private func confirm() {
        guard !working else { return }
        working = true
        let kind = confirmation.kind
        let album = info.album
        switch kind {
        case .removeDownloads:
            _ = library.removeAlbumDownloads(album)
            working = false
            dismiss()
            onFinished(false)
        case .hide:
            let removed = library.hide(album)
            working = false
            dismiss()
            onFinished(removed)
        case .delete:
            Task {
                let removed = await library.deleteFromTelegram(album)
                working = false
                dismiss()
                onFinished(removed)
            }
        }
    }
}

extension View {
    /// Presents the shared album confirmation sheet; `onRemoved` runs after a successful hide or delete
    /// (an album page closes; a list simply loses the card).
    func albumConfirmationSheet(_ confirmation: Binding<AlbumConfirmation?>, onRemoved: (() -> Void)? = nil) -> some View {
        sheet(item: confirmation) { item in
            AlbumConfirmSheet(confirmation: item) { removed in
                confirmation.wrappedValue = nil
                if removed { onRemoved?() }
            }
        }
    }
}
