import AVKit
import MediaPlayer
import SwiftUI

/// The player, variant A of the v2 prototype: on the cover's colour, a big cover that eases back on pause,
/// white controls; lyrics, queue, AirPlay and volume besides.
struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var dragOffset: CGFloat = 0
    @State private var playlistTarget: Song?
    @State private var link: SongLink?   // the song's album or artist, over the player
    @ObservedObject private var requests = RequestStore.shared

    var body: some View {
        ZStack {
            PlayerBackground(url: player.current?.artworkURL)
                .ignoresSafeArea()
            if let song = player.current {
                content(song)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .offset(y: dragOffset)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in dragOffset = max(0, value.translation.height) }
                .onEnded { value in
                    if value.translation.height > 140 || value.predictedEndTranslation.height > 380 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dragOffset = 0 }
                    }
                },
            // While lyrics scroll, only the handle at the top closes the player.
            including: showLyrics ? .subviews : .all
        )
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .sheet(isPresented: $showQueue) { QueueSheet() }
        .sheet(item: $link) { SongLinkView(link: $0) }
    }

    @ViewBuilder
    private func content(_ song: Song) -> some View {
        let liked = library.isLiked(song.id)
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 18)
                .onTapGesture { dismiss() }

            if showLyrics {
                HStack(spacing: 12) {
                    ArtworkView(url: song.artworkURL, size: 56, corner: 6)
                    titleBlock(song)
                    likeButton(song, liked: liked)
                }
                .padding(.bottom, 8)
                LyricsView(song: song, clock: player.clock)
                    .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
                ArtworkView(url: song.artworkURL, corner: 12, small: false)
                    .scaleEffect(player.isPlaying ? 1 : 0.86)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                    .animation(.spring(response: 0.45, dampingFraction: 0.8), value: player.isPlaying)
                    .padding(.horizontal, 6)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    titleBlock(song)
                    likeButton(song, liked: liked)
                    Menu {
                        SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }, onLink: { link = $0 })
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 17, weight: .bold))
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                }
                .padding(.bottom, 18)
            }

            if let error = player.errorText {
                Text(error)
                    .font(.footnote)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accent.opacity(0.8)))
                    .padding(.bottom, 8)
            }

            PlaybackProgress(clock: player.clock, source: source(song))
            controls
                .padding(.vertical, 18)
            VolumeSlider()
                .frame(height: 34)
            if player.queue.count > 1 {
                Button { showQueue = true } label: {
                    Text("\(player.index + 1) of \(player.queue.count) in queue")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            bottomRow
                .padding(.top, 8)
                .padding(.bottom, 8)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 26)
    }

    private func titleBlock(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(song.title)
                    .font(.system(size: 22, weight: .semibold))
                    .lineLimit(1)
                if song.isSample { SampleTag() }
            }
            // The artist and the album open their pages (yours, else the catalog's).
            Button { SongLinks.go(.artist, from: song) { link = $0 } } label: {
                Text(song.displayArtist).font(.system(size: 20)).foregroundColor(Color.white.opacity(0.62)).lineLimit(1)
            }
            .buttonStyle(.plain)
            if !song.album.isEmpty {
                Button { SongLinks.go(.album, from: song) { link = $0 } } label: {
                    Text(song.album).font(.system(size: 15)).foregroundColor(Color.white.opacity(0.5)).lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// ♡; on a sample it adds the song to the TG library, with the song's state beside it (⊕, waiting, TG cloud).
    @ViewBuilder
    private func likeButton(_ song: Song, liked: Bool) -> some View {
        if let sample = song.sample {
            let state = OwnedState.of(sample, library: library, requests: requests)
            let added: Bool = {
                switch state {
                case .missing, .requested(.failed): return false
                default: return true
                }
            }()
            StateBadge(state: state)
            Button { if !added { requests.request(sample: sample) } } label: {
                Image(systemName: added ? "heart.fill" : "heart")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add to TG Library")
        } else {
            libraryLikeButton(song, liked: liked)
        }
    }

    private func libraryLikeButton(_ song: Song, liked: Bool) -> some View {
        Button { library.toggleLike(song.id) } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }

    /// Where the song plays from, between the times: the phone, or Telegram.
    private func source(_ song: Song) -> String {
        if let sample = song.sample { return sample.id < 0 ? String(localized: "Sample · Deezer") : String(localized: "Sample · iTunes") }
        if song.isDownloaded { return String(localized: "↓ On iPhone") }
        return player.isLoading ? String(localized: "Loading…") : String(localized: "From TG")
    }

    private var controls: some View {
        HStack {
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 36))
            }
            Spacer()
            Button { player.togglePlay() } label: {
                ZStack {
                    if player.isLoading && !player.isPlaying {
                        ProgressView().tint(.white).scaleEffect(1.6)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 50))
                    }
                }
                .frame(width: 70, height: 70)
            }
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 36))
            }
            .disabled(!player.hasNext)
            .opacity(player.hasNext ? 1 : 0.4)
            Spacer()
        }
        .buttonStyle(.plain)
    }

    private var bottomRow: some View {
        HStack {
            toggle(icon: "shuffle", on: player.shuffle) { player.toggleShuffle() }
            Spacer()
            toggle(icon: showLyrics ? "quote.bubble.fill" : "quote.bubble", on: showLyrics) {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showLyrics.toggle() }
            }
            Spacer()
            RoutePicker().frame(width: 36, height: 36)
            Spacer()
            toggle(icon: "list.bullet", on: false) { showQueue = true }
            Spacer()
            toggle(icon: player.repeatMode == .one ? "repeat.1" : "repeat", on: player.repeatMode != .off) {
                player.cycleRepeat()
            }
        }
    }

    private func toggle(icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(on ? .white : Color.white.opacity(0.45))
                .frame(width: 36, height: 36)
                .background(Circle().fill(on ? Color.white.opacity(0.14) : Color.clear))
        }
        .buttonStyle(.plain)
    }
}

/// The scrubber with elapsed and remaining time.
struct PlaybackProgress: View {
    @ObservedObject var clock: PlaybackClock
    var source: String? = nil
    @EnvironmentObject private var player: PlayerController
    @State private var scrubbing: Double?

    var body: some View {
        let duration = max(player.duration, 1)
        let time = scrubbing ?? clock.time
        let fraction = min(max(time / duration, 0), 1)
        VStack(spacing: 6) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                    Capsule().fill(Color.white.opacity(scrubbing == nil ? 0.85 : 1))
                        .frame(width: geometry.size.width * fraction)
                }
                .frame(height: scrubbing == nil ? 6 : 10)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let x = min(max(value.location.x / max(geometry.size.width, 1), 0), 1)
                            scrubbing = x * duration
                        }
                        .onEnded { _ in
                            if let target = scrubbing { player.seek(to: target) }
                            scrubbing = nil
                        }
                )
                .animation(.easeOut(duration: 0.15), value: scrubbing == nil)
            }
            .frame(height: 22)
            HStack {
                Text(Format.time(time))
                Spacer()
                if let source { Text(source) }
                Spacer()
                Text("-" + Format.time(max(duration - time, 0)))
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundColor(Color.white.opacity(0.6))
        }
    }
}

/// The system volume. Drawn by SwiftUI's Slider: MPVolumeView's own slider drew its knob ~14 pt right of its track
/// (short of the start at 0%, past the end at 100%). The MPVolumeView stays, all but invisible: its slider is how an
/// app sets the system volume, and while it is on screen iOS doesn't cover the player with its volume HUD.
struct VolumeSlider: View {
    @StateObject private var volume = SystemVolume()

    var body: some View {
        Slider(value: Binding(get: { volume.level }, set: { volume.set($0) }), in: 0...1,
               onEditingChanged: { volume.dragging = $0 })
            .tint(.white)
            .background(HiddenVolumeView(volume: volume))
    }
}

/// The phone's volume: follows the buttons, and sets it through the hidden MPVolumeView's slider.
final class SystemVolume: ObservableObject {
    @Published var level = Double(AVAudioSession.sharedInstance().outputVolume)
    /// While the knob is held the buttons' reports, a step behind the finger, would pull it back.
    var dragging = false
    weak var view: MPVolumeView?
    private var observation: NSKeyValueObservation?

    init() {
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume) { [weak self] session, _ in
            let level = Double(session.outputVolume)
            DispatchQueue.main.async {
                guard let self, !self.dragging else { return }
                self.level = level
            }
        }
    }

    func set(_ value: Double) {
        level = value
        view?.subviews.compactMap { $0 as? UISlider }.first?.value = Float(value)
    }
}

private struct HiddenVolumeView: UIViewRepresentable {
    let volume: SystemVolume

    final class Container: UIView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

        override init(frame: CGRect) {
            super.init(frame: frame)
            view.alpha = 0.01   // hidden or alpha 0 counts as off screen: iOS would show its HUD again
            view.isUserInteractionEnabled = false
            addSubview(view)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    func makeUIView(context: Context) -> Container {
        let container = Container()
        volume.view = container.view
        container.isUserInteractionEnabled = false
        return container
    }

    func updateUIView(_ container: Container, context: Context) {}
}

/// AirPlay and Bluetooth output picker.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.7)
        view.activeTintColor = UIColor(Color.accent)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// What plays next.
struct QueueSheet: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.offset) { offset, song in
                    Button { player.play(at: offset) } label: {
                        SongRow(song: song, isCurrent: offset == player.index)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.bg)
                    .listRowSeparatorTint(Color.hairline)
                }
            }
            .darkList()
            .navigationTitle("Playing Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The player's background, in both themes: the cover's colour at the top, deepening down the screen.
struct PlayerBackground: View {
    let url: String?
    @State private var tint: UIColor?

    var body: some View {
        let base = tint ?? url.flatMap { ImageCache.shared.cachedTint($0) } ?? UIColor(white: 0.22, alpha: 1)
        LinearGradient(stops: [.init(color: Color(base), location: 0),
                               .init(color: Color(Self.deeper(base, 0.62)), location: 0.65),
                               .init(color: Color(Self.deeper(base, 0.43)), location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .animation(.easeOut(duration: 0.4), value: tint)
            .task(id: url) {
                guard let url else { return tint = nil }
                if let found = await ImageCache.shared.tint(url), !Task.isCancelled { tint = found }
            }
    }

    private static func deeper(_ color: UIColor, _ factor: CGFloat) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return UIColor(hue: hue, saturation: saturation * 0.85, brightness: brightness * factor, alpha: 1)
    }
}
