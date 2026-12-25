import AVKit
import MediaPlayer
import SwiftUI

/// The player (docs/mockups/v3.html): on the cover's colour, where the music plays from over a big cover that
/// eases back on pause and swipes to the next or previous song, white controls, what plays next (or the way back
/// from a sample); lyrics, queue, AirPlay and volume besides.
struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var dragOffset: CGFloat = 0
    @State private var coverOffset: CGFloat = 0
    @State private var playlistTarget: Song?
    @State private var link: SongLink?   // the song's album or artist, over the player
    @State private var likeBeats = 0
    @State private var coverAway = false   // open on the whole screen
    @Environment(\.zoomedPage) private var zoomed   // iOS drags the page down itself
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                .onEnded(closeDragEnded),
            // While lyrics scroll, only the handle at the top closes the player.
            including: showLyrics || zoomed ? .subviews : .all
        )
        .keepsSidewaysMoves(zoomed)
        .sheet(item: $playlistTarget) { AddToPlaylistSheet(songs: [$0]) }
        .sheet(isPresented: $showQueue) { QueueSheet() }
        .sheet(item: $link) { SongLinkView(link: $0) }
    }

    @ViewBuilder
    private func content(_ song: Song) -> some View {
        let liked = library.isLiked(song.id)
        VStack(spacing: 0) {
            topBar(song)
                .padding(.top, 6)
                .padding(.bottom, 12)

            if showLyrics {
                HStack(spacing: 12) {
                    coverSlot(.small, song).frame(width: 56, height: 56)
                    titleBlock(song, liked: liked)
                }
                .padding(.bottom, 8)
                .transition(rises(0, in: 0.22, after: 0.12))   // on the row: inside it a transition isn't run; no offset, the cover aims here
                LyricsView(song: song, clock: player.clock)
                    .frame(maxHeight: .infinity)
                    .transition(rises(24, in: 0.32, after: 0.09))
            } else {
                Spacer(minLength: 0)
                coverSlot(.big, song)
                    .padding(.horizontal, 6)
                    .layoutPriority(-1)   // big text: the cover gives way first, the names and controls keep their size
                Spacer(minLength: 16)   // on a small phone the cover gives way, not this
                titleBlock(song, liked: liked)
                    .padding(.bottom, 18)
                    .transition(rises(6, in: 0.22, after: 0.12))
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

            PlaybackProgress(clock: player.clock, stream: player.stream, source: source(song))
            controls
                .padding(.vertical, 18)
            VolumeSlider()
                .frame(height: 34)
            upNext(song)
                .padding(.top, 4)
            bottomRow
                .padding(.top, 8)
                .padding(.bottom, 8)
        }
        .backgroundPreferenceValue(CoverSlots.self) { slots in
            GeometryReader { geometry in
                if let slot = slots[showLyrics ? .small : .big] ?? slots.values.first {
                    let place = geometry[slot]
                    cover(song)
                        .frame(width: place.width, height: place.height)
                        .position(x: place.midX, y: place.midY)
                        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.85), value: showLyrics)
                }
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 26)
    }

    /// The names and the lyrics make way at once and come up after the cover has set off, so nothing reads through
    /// anything else (docs/mockups/motion.html).
    private func rises(_ distance: CGFloat, in duration: Double, after delay: Double) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .offset(y: distance).combined(with: .opacity).animation(.easeOut(duration: duration).delay(delay)),
                           removal: .opacity.animation(.easeOut(duration: 0.1)))
    }

    /// Room for the cover. The cover itself is one view behind the page (its shadow must not fall on the names), so it
    /// moves between the two places whole.
    private func coverSlot(_ slot: CoverSlot, _ song: Song) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .anchorPreference(key: CoverSlots.self, value: .bounds) { [slot: $0] }
            .contentShape(Rectangle())
            .gesture(coverSwipe, including: slot == .big ? .all : .subviews)
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .accessibilityLabel(Text(String(localized: "Cover of \(song.album.isEmpty ? song.title : song.album)")))
            .accessibilityIdentifier("playerCover")
            .opensCover(song.artworkURL, corner: slot == .big ? 12 : 6, scale: slot == .big ? coverScale : 1,
                        shadow: slot == .big ? 0.35 : 0) { coverAway = $0 }
            .accessibilityAction(named: Text("Next Song")) { player.next() }
            .accessibilityAction(named: Text("Previous Song")) { player.previous() }
    }

    private var coverScale: CGFloat { player.isPlaying || showLyrics ? 1 : 0.86 }

    private func cover(_ song: Song) -> some View {
        SongCover(spot: .init(entry: player.state.current?.id ?? 0, index: player.state.index, count: player.state.entries.count,
                               url: song.artworkURL),
                  corner: showLyrics ? 6 : 12, slides: !showLyrics && !reduceMotion)
            .scaleEffect(coverScale)
            .shadow(color: .black.opacity(showLyrics ? 0 : 0.35), radius: 24, y: 12)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: player.isPlaying)
            .offset(x: coverOffset)
            .opacity(coverAway ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)   // its slot, in front, takes the swipes and speaks for it
    }

    /// Close, where the music plays from (an album, a playlist; "Sample · 30 s"), and the song's menu.
    private func topBar(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Player")
            Text(song.isSample ? String(localized: "Sample · 30 s") : player.source ?? "")
                .appFont(13, .semibold)
                .foregroundColor(Color.white.opacity(0.75))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("playerSource")
            Menu {
                SongMenuItems(song: song, onAddToPlaylist: { playlistTarget = $0 }, onLink: { link = $0 })
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .bold))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("More")
        }
    }

    /// Under the controls: the way back from a sample, else what plays next, which opens the queue.
    @ViewBuilder
    private func upNext(_ song: Song) -> some View {
        if song.isSample, let back = player.returnSong {
            Button { player.returnFromSample() } label: {
                Label(String(localized: "Return to \(back.title)"), systemImage: "arrow.uturn.backward")
                    .appFont(14, .semibold)
                    .lineLimit(1)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("returnFromSample")
        } else {
            Button { showQueue = true } label: {
                Text(player.upcoming.first.map { String(localized: "Next · \($0.song.title)") } ?? String(localized: "Queue is empty"))
                    .appFont(13)
                    .foregroundColor(Color.white.opacity(0.6))
                    .lineLimit(1)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the queue")
            .accessibilityIdentifier("upNext")
        }
    }

    /// Down far enough closes the player, else it springs back.
    private func closeDragEnded(_ value: DragGesture.Value) {
        if value.translation.height > 140 || value.predictedEndTranslation.height > 380 {
            dismiss()
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { dragOffset = 0 }
        }
    }

    /// Sideways over the cover: left for the next song, right for the previous one. Down still closes the
    /// player (the cover's gesture takes the drag from the page's).
    private var coverSwipe: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                if abs(value.translation.width) > abs(value.translation.height) {
                    coverOffset = value.translation.width * 0.5
                } else if !zoomed {
                    dragOffset = max(0, value.translation.height)
                }
            }
            .onEnded { value in
                let width = value.translation.width
                if abs(width) > abs(value.translation.height) {
                    if abs(width) > 70 {
                        if width < 0 {
                            if player.hasNext { player.next() }
                        } else {
                            player.previous()
                        }
                    }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { coverOffset = 0; dragOffset = 0 }
                } else {
                    closeDragEnded(value)
                }
            }
    }

    /// The title the whole width; under it the artist and the album, with ♥ (and ⊕ on a sample) beside them
    /// (docs/mockups/sample-like.html).
    private func titleBlock(_ song: Song, liked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(song.title)
                    .appFont(22, .semibold)
                    .lineLimit(1)
                    .accessibilityIdentifier("playerTitle")
                if song.isSample { SampleTag() }
            }
            .dissolves(on: player.state.current?.id)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    // The artist and the album open their pages (yours, else the catalog's).
                    Button { SongLinks.go(.artist, from: song) { link = $0 } } label: {
                        Text(song.displayArtist).appFont(20).foregroundColor(Color.white.opacity(0.62)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    if !song.album.isEmpty {
                        Button { SongLinks.go(.album, from: song) { link = $0 } } label: {
                            Text(song.album).appFont(15).foregroundColor(Color.white.opacity(0.5)).lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .dissolves(on: player.state.current?.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                likeButton(song, liked: liked)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// ♡ on your song. On a sample ♡ too (the helper keeps the like and brings the song in, already liked), and ⊕
    /// beside it asks for it in the TG library, with its state there (waiting, TG cloud).
    @ViewBuilder
    private func likeButton(_ song: Song, liked: Bool) -> some View {
        if let sample = song.sample {
            if library.storage != nil {
                HStack(spacing: 8) {
                    heartButton(liked: library.isLiked(sample)) { library.toggleLike(sample) }
                    sampleLikeButton(sample)
                }
            }
        } else {
            heartButton(liked: liked) { library.toggleLike(song.id) }
        }
    }

    @ViewBuilder
    private func sampleLikeButton(_ sample: Catalog.Track) -> some View {
        let state = OwnedState.of(sample, library: library, requests: requests)
        let added: Bool = {
            switch state {
            case .missing, .requested(.failed): return false
            default: return true
            }
        }()
        if added {
            StateBadge(state: state)   // waiting, then the TG cloud
                .frame(width: 44, height: 44)
        } else {
            Button { requests.request(sample: sample) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add to TG Library")
        }
    }

    private func heartButton(liked: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            LikeFeedback.tap(&likeBeats, liked: liked)
            action()
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.17), value: liked)
                .font(.system(size: 18, weight: .semibold))
                .likeSwell(likeBeats)
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.14)))
                .tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }

    /// Where the song plays from, between the times: the phone, or Telegram.
    private func source(_ song: Song) -> String {
        if let sample = song.sample { return sample.id < 0 ? String(localized: "Sample · Deezer") : String(localized: "Sample · iTunes") }
        if song.isDownloaded { return String(localized: "↓ On iPhone") }
        return String(localized: "From TG")
    }

    private var controls: some View {
        HStack {
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 36)).tapTarget()
            }
            .accessibilityLabel("Previous Song")
            Spacer()
            Button { player.togglePlay() } label: {
                PlayButtonFace(stream: player.stream).frame(width: 70, height: 70)
            }
            .buttonStyle(HaloButtonStyle())
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 36)).tapTarget()
            }
            .accessibilityLabel("Next Song")
            .disabled(!player.hasNext)
            .opacity(player.hasNext ? 1 : 0.4)
            Spacer()
        }
        .buttonStyle(.plain)
    }

    private var bottomRow: some View {
        HStack {
            toggle("Shuffle", icon: "shuffle", on: player.shuffle) { player.toggleShuffle() }
            Spacer()
            toggle("Lyrics", icon: showLyrics ? "quote.bubble.fill" : "quote.bubble", on: showLyrics) {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showLyrics.toggle() }
            }
            Spacer()
            RoutePicker().frame(width: 44, height: 44)
                .accessibilityLabel("AirPlay")
            Spacer()
            toggle("Queue", icon: "list.bullet", on: nil) { showQueue = true }
            Spacer()
            toggle("Repeat", icon: player.repeatMode == .one ? "repeat.1" : "repeat", on: player.repeatMode != .off,
                   value: player.repeatMode == .one ? "One song" : player.repeatMode == .all ? "All" : "Off") {
                player.cycleRepeat()
            }
        }
    }

    /// A round icon button of the bottom row; `on` nil: a plain button, not a switch. VoiceOver reads the name and
    /// whether it's on (or `value`, for repeat's three states).
    private func toggle(_ name: LocalizedStringKey, icon: String, on: Bool?, value: LocalizedStringKey? = nil,
                        action: @escaping () -> Void) -> some View {
        let lit = on ?? true
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(on == false ? Color.white.opacity(0.45) : .white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(on == true ? Color.white.opacity(0.14) : Color.clear))
                .tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(name))
        .accessibilityValue(value.map { Text($0) } ?? (on == nil ? Text("") : Text(lit ? "On" : "Off")))
    }
}

/// Where the player's cover stands: over the names, or small beside them while the lyrics show.
private enum CoverSlot { case big, small }

private struct CoverSlots: PreferenceKey {
    static let defaultValue: [CoverSlot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [CoverSlot: Anchor<CGRect>], nextValue: () -> [CoverSlot: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Play or pause, or a spinner while the song waits for its bytes (a tap still pauses).
private struct PlayButtonFace: View {
    @ObservedObject var stream: StreamStatus
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        ZStack {
            if stream.waiting || (player.isLoading && !player.isPlaying) {
                ProgressView().tint(.white).scaleEffect(1.6)
            } else {
                PlayPauseIcon(isPlaying: player.isPlaying)
                    .font(.system(size: 50))
            }
        }
    }
}

/// The scrubber with elapsed and remaining time; grey: how much has come from Telegram.
struct PlaybackProgress: View {
    @ObservedObject var clock: PlaybackClock
    @ObservedObject var stream: StreamStatus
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
                    Capsule().fill(Color.white.opacity(0.3))
                        .frame(width: geometry.size.width * (stream.share ?? 0))
                        .animation(.easeOut(duration: 0.5), value: stream.share)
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
                if let label = stream.text ?? source { Text(label) }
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
        /// MPVolumeView lays its own slider out ~40 pt wide whatever its frame, and the knob's shadow ignored the
        /// 0.01 alpha: a shade moving along the first tenth of our slider. One clipped point draws nothing outside.
        private let clip = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

        override init(frame: CGRect) {
            super.init(frame: frame)
            view.alpha = 0.01   // hidden or alpha 0 counts as off screen: iOS would show its HUD again
            view.isUserInteractionEnabled = false
            clip.clipsToBounds = true
            clip.isUserInteractionEnabled = false
            clip.addSubview(view)
            addSubview(clip)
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

/// What plays next (docs/mockups/v3.html): the current song pinned on top, then the songs still to come. Each of
/// those moves (drag the row after a long press, or the handle's menu) and goes (−, a swipe); Clear empties the
/// rest. The last removal or clearing can be undone. Played songs aren't listed.
struct QueueSheet: View {
    @EnvironmentObject private var player: PlayerController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let upcoming = Array(player.upcoming)
        NavigationStack {
            List {
                if let current = player.current {
                    Section {
                        Button { dismiss() } label: {
                            SongRow(song: current, isCurrent: true)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.bg)
                        .accessibilityHint("Back to the player")
                    } header: {
                        Text("Now Playing")
                    }
                }
                Section {
                    ForEach(Array(upcoming.enumerated()), id: \.element.id) { offset, entry in
                        row(entry, at: offset, count: upcoming.count)
                    }
                    .onMove { player.moveUpcoming(from: $0, to: $1) }
                    .onDelete { player.removeUpcoming(at: $0) }
                    if upcoming.isEmpty {
                        Text("No more songs")
                            .foregroundColor(.fg2)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.bg)
                            .accessibilityIdentifier("queueEmpty")
                    }
                } header: {
                    HStack {
                        Text("Next · \(upcoming.count)")
                        Spacer()
                        if !upcoming.isEmpty {
                            Button("Clear") { player.clearUpcoming() }
                                .appFont(13, .semibold)
                                .textCase(nil)
                                .accessibilityIdentifier("clearQueue")
                        }
                    }
                }
            }
            .darkList()
            .navigationTitle("Playing Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) { undoBar }
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: player.undoState != nil)
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ entry: QueueEntry, at offset: Int, count: Int) -> some View {
        HStack(spacing: 4) {
            // Only what tells the songs apart (docs/mockups/v3.html): room for the title next to − and the handle.
            Button { player.play(entry: entry.id) } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: entry.song.artworkURL, size: 44, corner: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.song.title).appFont(16).foregroundColor(.fg).lineLimit(1)
                        Text(entry.song.displayArtist).appFont(13).foregroundColor(.fg2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            Button { player.removeUpcoming(at: [offset]) } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 18))
                    .foregroundColor(.fg2)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "Remove \(entry.song.title)"))
            .accessibilityIdentifier("remove-\(offset)")
            Menu {
                if offset > 0 {
                    Button { player.moveUpcoming(from: [offset], to: offset - 1) } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                }
                if offset < count - 1 {
                    Button { player.moveUpcoming(from: [offset], to: offset + 2) } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                }
                Button(role: .destructive) { player.removeUpcoming(at: [offset]) } label: {
                    Label("Remove from Queue", systemImage: "minus.circle")
                }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 17))
                    .foregroundColor(.fg2)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(String(localized: "Move \(entry.song.title)"))
            .accessibilityIdentifier("move-\(offset)")
        }
        .listRowBackground(Color.bg)
        .listRowSeparatorTint(Color.hairline)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 6))
    }

    @ViewBuilder
    private var undoBar: some View {
        if let undo = player.undoState {
            HStack {
                Text(undo.cleared ? "Queue cleared" : "Song removed")
                    .appFont(14, .semibold)
                    .foregroundColor(.fg)
                Spacer()
                Button("Undo") { player.undoQueueChange() }
                    .appFont(15, .semibold)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("undoQueue")
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.mini))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.hairline, lineWidth: 0.5))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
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
