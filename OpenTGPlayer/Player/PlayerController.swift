import AVFoundation
import MediaPlayer
import UIKit

enum RepeatMode {
    case off, all, one
}

/// The playback position, kept apart so only views that show it redraw as it moves.
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
}

@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()

    @Published private(set) var queue: [Song] = []
    @Published private(set) var index = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var shuffle = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var artwork: UIImage?
    @Published var errorText: String?

    let clock = PlaybackClock()

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var streamLoader: TelegramStreamLoader?
    private var loadToken = UUID()
    private var unshuffled: [Song] = []
    private var currentFileId: Int?
    private var currentFileSongId: String?

    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    var hasNext: Bool { index + 1 < queue.count || repeatMode == .all }

    private init() {
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                                                      queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in self?.tick(seconds) }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.statusChanged(status) }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor in
                guard let self, let item, item === self.player.currentItem else { return }
                self.trackEnded()
            }
        }
        NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                guard let self, let item, item === self.player.currentItem else { return }
                Log.error("player", "stopped mid-song \(self.current?.id ?? "-"): \(error.map { "\($0)" } ?? "no error")")
                self.errorText = error?.localizedDescription ?? "Playback stopped."
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            Task { @MainActor in
                guard let self else { return }
                if type == .ended, options.contains(.shouldResume) {
                    self.activateSession()
                    self.player.play()
                }
            }
        }
        setupRemoteCommands()
    }

    // MARK: Queue

    func play(_ songs: [Song], startAt start: Int = 0) {
        guard songs.indices.contains(start) else { return }
        unshuffled = songs
        queue = songs
        index = start
        shuffle = false
        loadCurrent(autoPlay: true)
    }

    /// A catalog song that isn't yours: its 30-second preview, alone, like any song. Its own row again pauses or resumes.
    func playSample(_ track: Catalog.Track) {
        if current?.sample?.id == track.id { togglePlay() } else { play([Song(sample: track)]) }
    }

    func playShuffled(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        unshuffled = songs
        queue = songs.shuffled()
        index = 0
        shuffle = true
        loadCurrent(autoPlay: true)
    }

    func playNext(_ song: Song) {
        guard current != nil else { return play([song]) }
        queue.insert(song, at: index + 1)
        unshuffled.append(song)
    }

    func addToQueue(_ song: Song) {
        guard current != nil else { return play([song]) }
        queue.append(song)
        unshuffled.append(song)
    }

    func toggleShuffle() {
        guard let song = current else { return }
        if shuffle {
            queue = unshuffled
            index = unshuffled.firstIndex { $0.id == song.id } ?? 0
        } else {
            var rest = queue
            rest.remove(at: index)
            rest.shuffle()
            queue = [song] + rest
            index = 0
        }
        shuffle.toggle()
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    /// Keeps queued copies in step with the library (new artwork, a changed title).
    /// The queue's songs as the library has them now (a like, a download, a new title), matched by id
    /// in the new list itself: the library's lookups may still belong to the old one while it changes.
    func refresh(from songs: [Song]) {
        guard !queue.isEmpty else { return }
        let wanted = Set(queue.map(\.id))
        var fresh: [String: Song] = [:]
        for song in songs where wanted.contains(song.id) { fresh[song.id] = song }
        var changed = false
        var updated = queue
        for position in updated.indices {
            if let song = fresh[updated[position].id], song != updated[position] {
                updated[position] = song
                changed = true
            }
        }
        if changed { queue = updated }
    }

    // MARK: Controls

    func togglePlay() {
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        if player.currentItem == nil {
            loadCurrent(autoPlay: true)
            return
        }
        activateSession()
        player.play()
    }

    func pause() {
        player.pause()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1
        } else {
            index = 0
            if repeatMode != .all {
                loadCurrent(autoPlay: false)
                return
            }
        }
        loadCurrent(autoPlay: true)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if clock.time > 3 || index == 0 {
            seek(to: 0)
            return
        }
        index -= 1
        loadCurrent(autoPlay: true)
    }

    /// Seeks not finished yet. Until they are, the player still reports the old position: those ticks would throw
    /// the scrubber back to where it was before it returns to where it was let go.
    private var seeksRunning = 0

    func seek(to seconds: Double) {
        let target = max(0, min(seconds, duration > 0 ? duration : seconds))
        clock.time = target
        seeksRunning += 1
        // The completion comes for every seek, a later seek or a new song ends it with finished = false.
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeksRunning -= 1
                self.updateNowPlaying()
            }
        }
    }

    #if DEBUG
    /// Previews and tests: shows this queue as if it were playing, without loading anything.
    func stage(_ songs: [Song], at start: Int = 0, playing: Bool = true, time: Double = 0) {
        queue = songs
        index = start
        isPlaying = playing
        isLoading = false
        errorText = nil
        duration = songs.indices.contains(start) ? Double(songs[start].duration) : 0
        clock.time = time
    }
    #endif

    func play(at queueIndex: Int) {
        guard queue.indices.contains(queueIndex) else { return }
        index = queueIndex
        loadCurrent(autoPlay: true)
    }

    private func trackEnded() {
        Log.info("player", "ended \(current?.id ?? "-")")
        if repeatMode == .one {
            seek(to: 0)
            player.play()
        } else {
            next()
        }
    }

    // MARK: Loading

    private func loadCurrent(autoPlay: Bool) {
        guard let song = current else { return }
        Log.info("player", "load \(song.id) \"\(song.title)\" · \(song.displayArtist), \(song.fileExtension), autoplay \(autoPlay), queue \(index + 1)/\(queue.count)")
        let token = UUID()
        loadToken = token
        errorText = nil
        isLoading = true
        duration = Double(song.duration)
        clock.time = 0
        streamLoader?.cancelAll()
        streamLoader = nil
        player.replaceCurrentItem(with: nil)
        if let old = currentFileId, let oldSong = currentFileSongId, oldSong != song.id,
           !LibraryStore.shared.downloading.contains(oldSong) {
            Task { await TGApi.cancelDownload(fileId: old) }
        }
        currentFileId = nil
        currentFileSongId = nil
        artwork = nil
        updateNowPlaying()
        loadArtwork(for: song, token: token)

        Task {
            do {
                let item = try await makeItem(for: song, token: token)
                guard token == loadToken else { return }
                player.replaceCurrentItem(with: item)
                if autoPlay {
                    activateSession()
                    player.play()
                } else {
                    isLoading = false
                }
                updateNowPlaying()
            } catch {
                guard token == loadToken else { return }
                Log.error("player", "couldn't load \(song.id): \(error)")
                isLoading = false
                errorText = TelegramService.friendly(error)
                // A song deleted from its chat can't come back: go on to the next one.
                if (error as? TDError)?.code == 404, autoPlay, index + 1 < queue.count {
                    index += 1
                    loadCurrent(autoPlay: true)
                }
            }
        }
    }

    private func makeItem(for song: Song, token: UUID) async throws -> AVPlayerItem {
        if let sample = song.sample {
            guard let url = sample.preview else { throw TDError(code: 404, message: "This song has no preview.") }
            Log.info("player", "sample \(sample.id)")
            return AVPlayerItem(url: url)
        }
        if let url = LibraryStore.shared.localURL(for: song) {
            Log.info("player", "from the phone: \(url.lastPathComponent)")
            return AVPlayerItem(url: url)
        }
        guard TelegramService.shared.isReady else {
            throw TDError(code: 401, message: "Sign in to Telegram to play songs that aren't downloaded.")
        }
        let file = try await TGApi.audioFile(chatId: song.chatId, messageId: song.messageId)
        let fileId = file.int("id")
        guard token == loadToken else { throw CancellationError() }
        currentFileId = fileId
        currentFileSongId = song.id

        let ext = song.fileExtension
        if TGApi.isComplete(file), let path = file.object("local")?.string("path") {
            Log.info("player", "from Telegram's cache, file \(fileId)")
            return AVPlayerItem(url: playableURL(path: path, fileId: fileId, ext: ext))
        }
        let size = max(file.int64("size"), file.int64("expected_size"))
        let streaming = UserDefaults.standard.object(forKey: "streamWhileDownloading") as? Bool ?? true
        if streaming, size > 0, let type = TelegramStreamLoader.streamType(forExtension: ext),
           let url = URL(string: "\(TelegramStreamLoader.scheme)://song/\(fileId).\(ext)") {
            let loader = TelegramStreamLoader(fileId: fileId, size: size, contentType: type)
            streamLoader = loader
            let asset = AVURLAsset(url: url)
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
            await TGApi.startDownload(fileId: fileId, offset: 0)
            Log.info("player", "streaming file \(fileId), \(size) bytes, \(type)")
            return AVPlayerItem(asset: asset)
        }
        Log.info("player", "downloading whole file \(fileId) first (\(ext), stream \(streaming))")
        let path = try await TGApi.downloadWhole(fileId: fileId)
        guard token == loadToken else { throw CancellationError() }
        return AVPlayerItem(url: playableURL(path: path, fileId: fileId, ext: ext))
    }

    /// AVPlayer picks the format from the extension, so give extension-less files a linked name.
    private func playableURL(path: String, fileId: Int, ext: String) -> URL {
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension.isEmpty else { return url }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("play", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = folder.appendingPathComponent("\(fileId).\(ext)")
        try? FileManager.default.removeItem(at: link)
        if (try? FileManager.default.linkItem(at: url, to: link)) != nil { return link }
        if (try? FileManager.default.copyItem(at: url, to: link)) != nil { return link }
        return url
    }

    private func loadArtwork(for song: Song, token: UUID) {
        Task {
            guard let address = song.artworkURL, let image = await ImageCache.shared.load(address), token == loadToken else { return }
            artwork = image
            updateNowPlaying()
        }
    }

    /// Called before every start: a phone call or another app can take the audio session away,
    /// and playing again needs it back.
    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        }
        try? session.setActive(true)
    }

    // MARK: Updates

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, seeksRunning == 0 else { return }
        clock.time = seconds
        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0,
           abs(itemDuration - duration) > 0.5 {
            duration = itemDuration
            updateNowPlaying()
        }
    }

    private func statusChanged(_ status: AVPlayer.TimeControlStatus) {
        switch status {
        case .playing: Log.info("player", "playing")
        case .paused: Log.info("player", "paused at \(Int(clock.time)) s")
        case .waitingToPlayAtSpecifiedRate:
            Log.info("player", "waiting: \(player.reasonForWaitingToPlay?.rawValue ?? "?")")
        @unknown default: break
        }
        if let item = player.currentItem, item.status == .failed {
            Log.error("player", "item failed: \(item.error.map { "\($0)" } ?? "?")")
        }
        let playing = status != .paused
        let loading = status == .waitingToPlayAtSpecifiedRate || (player.currentItem == nil && current != nil && isLoading)
        if playing != isPlaying {
            isPlaying = playing
            updateNowPlaying()
        }
        if loading != isLoading { isLoading = loading }
    }

    private func updateNowPlaying() {
        guard let song = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.displayArtist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if song.isSample {
            info[MPMediaItemPropertyAlbumTitle] = String(localized: "Sample") + (song.album.isEmpty ? "" : " · \(song.album)")
        } else if !song.album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = song.album
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = Self.mediaArtwork(artwork) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    nonisolated private static func mediaArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
    }
}
