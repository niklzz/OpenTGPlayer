import AVFoundation
import Foundation

/// Plays a catalog song's 30-second preview, apart from the main player: the main player pauses and
/// keeps its queue; the preview never enters the queue, history or Now Playing. Streamed, not stored.
@MainActor
final class PreviewPlayer: ObservableObject {
    static let shared = PreviewPlayer()

    @Published private(set) var currentId: Int64?
    @Published private(set) var progress: Double = 0

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    func toggle(_ track: Catalog.Track) {
        if currentId == track.id { stop() } else { play(track) }
    }

    private func play(_ track: Catalog.Track) {
        guard let url = track.preview else { return }
        stop()
        if PlayerController.shared.isPlaying { PlayerController.shared.pause() }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            let length = item.duration.seconds
            Task { @MainActor in
                self?.progress = length.isFinite && length > 0 ? time.seconds / length : 0
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }
        self.player = player
        currentId = track.id
        progress = 0
        player.play()
    }

    func stop() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        currentId = nil
        progress = 0
    }
}
