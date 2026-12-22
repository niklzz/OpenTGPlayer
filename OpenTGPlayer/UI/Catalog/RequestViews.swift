import SwiftUI

// MARK: Toasts

/// The short notes over the mini player (v2 prototype): a request sent, done or failed, a like.
@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()

    enum Kind { case sent, done, failed, like }

    struct Toast: Identifiable {
        let id = UUID()
        let kind: Kind
        let text: String
        let detail: String
        var action: String?
        var perform: (() -> Void)?
    }

    @Published private(set) var current: Toast?

    func show(_ kind: Kind, _ text: String, _ detail: String, action: String? = nil, perform: (() -> Void)? = nil) {
        let toast = Toast(kind: kind, text: text, detail: detail, action: action, perform: perform)
        current = toast
        Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if current?.id == toast.id { current = nil }
        }
    }

    func dismiss() { current = nil }
}

struct ToastView: View {
    let toast: ToastCenter.Toast

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(tint))
            VStack(alignment: .leading, spacing: 1) {
                Text(toast.text).appFont(14, .semibold)
                Text(toast.detail).appFont(13).opacity(0.7).lineLimit(1)
            }
            .foregroundColor(.white)
            Spacer(minLength: 4)
            if let action = toast.action, let perform = toast.perform {
                Button(action) {
                    perform()
                    ToastCenter.shared.dismiss()
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Color(dark: 0x39A3FF, light: 0x39A3FF))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(dark: 0x3A3A3C, light: 0x1C1C1E)))
        .shadow(color: .black.opacity(0.25), radius: 15, y: 10)
        .onTapGesture { ToastCenter.shared.dismiss() }
    }

    private var icon: String {
        switch toast.kind {
        case .sent: return "arrow.up"
        case .done: return "checkmark"
        case .failed: return "exclamationmark"
        case .like: return "heart.fill"
        }
    }

    private var tint: Color {
        switch toast.kind {
        case .done: return .green
        case .failed: return .red
        default: return .accent
        }
    }
}

// MARK: A catalog album and your server

/// Where a catalog album stands for you: not yours, asked for, arriving (how much of it is already in TG),
/// failed, partly or wholly in your library.
enum CatalogAlbumStatus: Equatable {
    case none, waiting, adding(Double?), failed(AlbumCounts), partial(have: Int, of: Int), inLibrary

    /// Status over the same counts as the album page: a card is found by its iTunes id; tracks are counted
    /// by distinct recordings (or catalog track ids when the tracklist is given). A server thumbs-up alone
    /// doesn't make the album complete — the actual tracks in the library decide.
    @MainActor static func of(_ album: Catalog.Album, library: LibraryStore, requests: RequestStore,
                              card: Album? = nil, tracks: [Catalog.Track]? = nil) -> CatalogAlbumStatus {
        let card = card ?? library.ownedAlbum(album)
        let counts: AlbumCounts
        if let tracks, !tracks.isEmpty {
            counts = library.albumCounts(tracks: tracks, total: album.count > 0 ? album.count : nil)
        } else if let card {
            let total = album.count > 0 ? album.count : (Catalog.cachedCount(id: album.id) ?? 0)
            counts = library.albumCounts(album: card, total: total > 0 ? total : nil)
        } else {
            let total = album.count > 0 ? album.count : (Catalog.cachedCount(id: album.id) ?? 0)
            counts = AlbumCounts(total: total, inTG: 0, onPhone: 0)
        }
        let total = counts.total > 0 ? max(counts.total, counts.inTG) : 0
        let complete = total > 0 && counts.inTG >= total
        if complete { return .inLibrary }
        if requests.isSending(album: album.id) { return .waiting }
        if let request = requests.latest(album: album.id) {
            switch request.status {
            case .sending, .queued: return .waiting
            case .working: return .adding(total > 0 ? Double(counts.inTG) / Double(total) : nil)
            case .failed: return .failed(counts)
            case .done: break
            }
        }
        if total == 0 { return counts.inTG > 0 ? .inLibrary : .none }
        return counts.inTG > 0 ? .partial(have: counts.inTG, of: total) : .none
    }

    /// The tail of the line under an album in search results.
    var note: String? {
        switch self {
        case .waiting: return String(localized: "waiting on your server")
        case .adding: return String(localized: "downloading")
        case .failed: return String(localized: "didn't work")
        default: return nil
        }
    }
}

/// The pill beside a catalog album: Add, Waiting, n %, Get N (after a failure), ✓ In Library.
struct AlbumActionButton: View {
    let album: Catalog.Album
    var large = false

    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        let status = CatalogAlbumStatus.of(album, library: library, requests: requests)
        // A guest (no storage yet) can't order anything: the action is hidden, not shown broken.
        if library.storage != nil {
            Button { act(status) } label: {
                Text(label(status))
                    .font(.system(size: large ? 14 : 13, weight: .semibold))
                    .foregroundColor(foreground(status))
                    .padding(.horizontal, large ? 14 : 11)
                    .frame(height: large ? 34 : 28)
                    .background(Capsule().fill(status == .none || isPartial(status) ? Color.accent : Color.fill))
            }
            .buttonStyle(.plain)
            .disabled(!(status == .none || isFailed(status) || isPartial(status)))
        }
    }

    private func isPartial(_ status: CatalogAlbumStatus) -> Bool {
        if case .partial = status { return true }
        return false
    }

    private func isFailed(_ status: CatalogAlbumStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func label(_ status: CatalogAlbumStatus) -> String {
        switch status {
        case .none: return String(localized: "+ Add")
        case .partial(let have, let of): return String(localized: "+ Add \(of - have)")
        case .waiting: return String(localized: "Waiting")
        case .adding(let part): return part.map { "\(Int($0 * 100)) %" } ?? "…"
        case .failed(let counts): return counts.retryTitle
        case .inLibrary: return String(localized: "✓ In Library")
        }
    }

    private func foreground(_ status: CatalogAlbumStatus) -> Color {
        switch status {
        case .none, .partial: return .accentInk
        case .waiting: return .fg2
        case .adding: return .accent
        case .failed: return .red
        case .inLibrary: return .fg
        }
    }

    private func act(_ status: CatalogAlbumStatus) {
        switch status {
        case .none, .partial: requests.request(album: album)
        case .failed: if let request = requests.latest(album: album.id) { requests.retry(request) }
        default: break
        }
    }
}

extension View {
    /// After iTunes doesn't return an album for "The Whole Album": says so and offers Retry; nothing was ordered.
    func albumLookupFailedAlert(_ failed: Binding<Bool>, retry: @escaping () -> Void) -> some View {
        alert("Couldn't Get the Album", isPresented: failed) {
            Button("Retry", action: retry)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("iTunes didn't return the album. Nothing was requested.")
        }
    }
}

// MARK: Requests under the mini player

/// The count of requests at work (or failed) on the mini player; tap shows the list.
struct RequestsBadge: View {
    @Binding var open: Bool
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        let recent = requests.recent
        let active = recent.filter { $0.status.isOpen }.count
        let failed = recent.filter { $0.status == .failed }.count
        if active + failed > 0 {
            Button { open.toggle() } label: {
                HStack(spacing: 4) {
                    if active > 0 {
                        ProgressView().scaleEffect(0.55).frame(width: 13, height: 13).tint(.accent)
                    } else {
                        Text("!")
                    }
                    Text("\(active > 0 ? active : failed)")
                }
                .font(.system(size: 13, weight: .bold).monospacedDigit())
                .foregroundColor(active > 0 ? .accent : .white)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Capsule().fill(active > 0 ? Color.fill : Color.red))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(active > 0 ? "Requests in progress" : "Requests failed")
        }
    }
}

struct RequestsPanel: View {
    var close: () -> Void
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Download Requests").appFont(15, .semibold).foregroundColor(.fg)
                Spacer()
                Button("Hide", action: close).appFont(14).foregroundColor(.accent)
            }
            .padding(.bottom, 6)
            // As tall as its rows, then it scrolls: big text or many requests never push it off the screen.
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            .frame(maxHeight: UIScreen.main.bounds.height * 0.45)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.bg2))
        .shadow(color: .black.opacity(0.3), radius: 20, y: 16)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(requests.recent) { request in
                HStack(spacing: 12) {
                    ArtworkView(url: request.artwork, size: 40, corner: 5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(request.title) · \(request.subtitle)").appFont(15).foregroundColor(.fg).lineLimit(1)
                        Text(status(request.status)).appFont(13).foregroundColor(color(request.status))
                    }
                    Spacer(minLength: 4)
                    if request.status == .failed {
                        Button(request.retryTitle) { requests.retry(request) }
                            .appFont(14, .semibold)
                            .foregroundColor(.accent)
                    } else if request.status == .done {
                        Button("Open") {
                            close()
                            Task { await SongLinks.openAlbum(id: request.itunesAlbum) }
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.accent)
                    }
                }
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 0.5) }
            }
        }
    }

    private func status(_ status: RequestStore.Status) -> String {
        switch status {
        case .sending, .queued: return String(localized: "Waiting on your server")
        case .working: return String(localized: "Adding to TG…")
        case .done: return String(localized: "Finished — checking your library")
        case .failed: return String(localized: "Didn't work")
        }
    }

    private func color(_ status: RequestStore.Status) -> Color {
        switch status {
        case .working: return .accent
        case .failed: return .red
        default: return .fg2
        }
    }
}
