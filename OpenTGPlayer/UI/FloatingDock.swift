import SwiftUI

/// The bottom of the app (v2 prototype): the mini player floating over an iOS tab bar.
struct FloatingDock: View {
    @Binding var tab: AppTab
    @Binding var showPlayer: Bool
    @Binding var requestsOpen: Bool
    var onCreate: () -> Void
    /// The tab that already shows was tapped again.
    var onReselect: (AppTab) -> Void
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var toasts = ToastCenter.shared

    var body: some View {
        VStack(spacing: 8) {
            if requestsOpen {
                RequestsPanel { requestsOpen = false }
                    .padding(.horizontal, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let toast = toasts.current {
                ToastView(toast: toast)
                    .padding(.horizontal, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if player.current != nil {
                MiniPlayerBar(requestsOpen: $requestsOpen) {
                    requestsOpen = false
                    showPlayer = true
                }
                    .padding(.horizontal, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                // Nothing playing: the requests count still shows, on its own over the tab bar.
                RequestsBadge(open: $requestsOpen)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 16)
            }
            HStack(spacing: 0) {
                item("Home", "house", selected: tab == .home) { select(.home) }
                item("Search", "magnifyingglass", selected: tab == .search) { select(.search) }
                item("Library", "books.vertical", selected: tab == .library) { select(.library) }
                item("Create", "plus.app", selected: false) {
                    requestsOpen = false
                    onCreate()
                }
            }
            .padding(.top, 7)
            .frame(height: 49, alignment: .top)
            .background(Material.bar, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 0.5) }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.current != nil)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: toasts.current?.id)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: requestsOpen)
    }

    private func select(_ which: AppTab) {
        requestsOpen = false
        if tab == which { onReselect(which) } else { tab = which }
    }

    private func item(_ label: LocalizedStringKey, _ icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 21, weight: .regular)).frame(height: 26)
                Text(label).font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(selected ? .fg : .fg3)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MiniPlayerBar: View {
    @Binding var requestsOpen: Bool
    var onOpen: () -> Void
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var stream = PlayerController.shared.stream

    var body: some View {
        if let song = player.current {
            HStack(spacing: 10) {
                ArtworkView(url: song.artworkURL, size: 42, corner: 7)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(song.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.fg)
                            .lineLimit(1)
                            .accessibilityIdentifier("miniTitle")
                        if song.isSample { SampleTag() }
                    }
                    Text(player.errorText ?? stream.text ?? song.displayArtist)
                        .font(.system(size: 13))
                        .foregroundColor(player.errorText == nil ? .fg2 : .accent)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                RequestsBadge(open: $requestsOpen)
                if song.isSample, player.returnPoint != nil {
                    Button { player.returnFromSample() } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(String(localized: "Return to \(player.returnSong?.title ?? "")"))
                }
                Button { player.togglePlay() } label: {
                    ZStack {
                        if stream.waiting || (player.isLoading && !player.isPlaying) {
                            ProgressView()
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 21))
                        }
                    }
                    .frame(width: 44, height: 44)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 21)).frame(width: 44, height: 44)
                }
                .disabled(!player.hasNext)
                .accessibilityLabel("Next Song")
            }
            .foregroundColor(.fg)
            .buttonStyle(.plain)
            .padding(.leading, 9)
            .padding(.trailing, 6)
            .frame(height: 60)
            .background(Color.mini)
            .overlay(alignment: .bottom) { MiniProgress(clock: player.clock, stream: stream, duration: player.duration) }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.hairline, lineWidth: 0.5))
            .zoomSource(corner: 14)
            .shadow(color: .black.opacity(0.2), radius: 12, y: 8)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .gesture(DragGesture(minimumDistance: 20).onEnded { value in
                if value.translation.height < -30 { onOpen() }
            })
        }
    }
}

/// The thin accent line along the mini player's bottom, over a grey one of what has come from Telegram; only it
/// redraws as the song plays.
private struct MiniProgress: View {
    @ObservedObject var clock: PlaybackClock
    @ObservedObject var stream: StreamStatus
    let duration: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.fg.opacity(0.42))
                    .frame(width: geometry.size.width * (stream.share ?? 0), height: 2)
                    .animation(.easeOut(duration: 0.5), value: stream.share)
                Rectangle().fill(Color.accent)
                    .frame(width: geometry.size.width * (duration > 0 ? CGFloat(min(1, max(0, clock.time / duration))) : 0), height: 2)
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}
