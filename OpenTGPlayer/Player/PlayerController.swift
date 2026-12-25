import AVFoundation
import Combine
import MediaPlayer
import UIKit

enum RepeatMode {
    case off, all, one
}

/// The playback position, kept apart so only views that show it redraw as it moves.
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
}

/// How a song comes from Telegram (docs/mockups/stream-progress.html), kept apart like the clock.
@MainActor
final class StreamStatus: ObservableObject {
    /// How much of the song has come, 0…1 in whole percents; nil: it doesn't come from Telegram.
    @Published private(set) var share: Double?
    /// The song should play but waits for its bytes.
    @Published private(set) var waiting = false
    /// It waits, and nothing has come for a while.
    @Published private(set) var silent = false

    /// Seconds the song has been waiting though all of it is here: the player is stuck, not Telegram.
    private(set) var stuck = 0.0

    static let silence = 8.0
    private var wasLoading = false
    private var lastReady: Int64 = -1
    private var lastChange = Date()

    /// What to show in place of the source or the artist while the song waits.
    var text: String? {
        guard waiting else { return nil }
        if silent { return String(localized: "Telegram isn't responding") }
        guard let share, share > 0 else { return String(localized: "Loading…") }
        return String(localized: "Loading \(Int((share * 100).rounded()))%")
    }

    func reset() {
        wasLoading = false
        lastReady = -1
        lastChange = Date()
        stuck = 0
        show(share: nil, waiting: false, silent: false)
    }

    /// Fed every half a second. A wait shows from its second tick on, so a quick start doesn't flash.
    func update(ready: Int64, size: Int64, loading: Bool, now: Date = Date()) {
        if ready != lastReady || !loading {
            lastReady = ready
            lastChange = now
        }
        let waits = loading && wasLoading
        wasLoading = loading
        let whole = size > 0 && ready >= size
        stuck = waits && whole ? now.timeIntervalSince(lastChange) : 0
        show(share: size > 0 ? min(1, (Double(ready) / Double(size) * 100).rounded(.down) / 100) : nil,
             waiting: waits, silent: waits && !whole && now.timeIntervalSince(lastChange) >= Self.silence)
    }

    private func show(share: Double?, waiting: Bool, silent: Bool) {   // only what changed: each one redraws
        if self.share != share { self.share = share }
        if self.waiting != waiting { self.waiting = waiting }
        if self.silent != silent { self.silent = silent }
    }
}

/// One place in the queue. The same song can be queued twice: each copy is its own entry, moved and removed alone.
struct QueueEntry: Identifiable, Equatable {
    let id: Int
    var song: Song
}

/// The queue as it plays: the entries already played, the current one at `index`, and what comes next.
struct QueueState {
    var entries: [QueueEntry] = []
    var index = 0
    var shuffle = false
    /// Entry ids in the order they play unshuffled; turning shuffle off sorts what is still to come by it.
    var order: [Int] = []
    /// Where the music was started from (an album, a playlist), shown over the player.
    var source: String?
    /// The collection it was started from, for the listening history (an album is known from the song itself).
    var collection: SongCollection?

    var current: QueueEntry? { entries.indices.contains(index) ? entries[index] : nil }
    var upcoming: ArraySlice<QueueEntry> { entries.indices.contains(index) ? entries[(index + 1)...] : [] }

    /// Adds songs after the current entry (in their own order) or at the end; the unshuffled order gets them at
    /// the same place, so they still come next once shuffle is off.
    mutating func insert(_ new: [QueueEntry], next: Bool) {
        if next, current != nil {
            entries.insert(contentsOf: new, at: index + 1)
            let after = current.flatMap { order.firstIndex(of: $0.id) }.map { $0 + 1 } ?? order.count
            order.insert(contentsOf: new.map(\.id), at: after)
        } else {
            entries.append(contentsOf: new)
            order.append(contentsOf: new.map(\.id))
        }
    }

    /// Takes out the entries whose songs are gone. Returns whether the current one was among them; the entry that
    /// followed it is current then.
    mutating func drop(_ gone: Set<String>) -> Bool {
        let currentGone = current.map { gone.contains($0.song.id) } ?? false
        let removedBefore = entries.prefix(index).filter { gone.contains($0.song.id) }.count
        entries.removeAll { gone.contains($0.song.id) }
        let kept = Set(entries.map(\.id))
        order.removeAll { !kept.contains($0) }
        index = max(0, min(index - removedBefore, entries.count - 1))
        return currentGone
    }

    /// The library's newer copies of the queued songs (a like, a download, a new title).
    mutating func refresh(_ fresh: [String: Song]) -> Bool {
        var changed = false
        for position in entries.indices {
            if let song = fresh[entries[position].song.id], song != entries[position].song {
                entries[position].song = song
                changed = true
            }
        }
        return changed
    }
}

/// Counts a song as listened to once enough of it has actually played: half of it, at most 4 minutes, on songs of
/// 30 s and more. Seeks and jumps add nothing, so skipping ahead or a quick skip never counts.
struct ListenCounter {
    private(set) var heard: Double = 0
    private(set) var counted = false
    /// Heard to its end: 90 % of it has played. Not the song's end: a seek gets there too.
    private(set) var through = false
    private var last: Double?

    mutating func reset() { self = ListenCounter() }

    /// Feeds the playing position; true once, when the song has been heard enough.
    mutating func advance(to time: Double, duration: Double) -> Bool {
        defer { last = time }
        guard let last else { return false }
        let step = time - last
        if step > 0 && step < 2 { heard += step }
        if duration > 0 && heard >= duration * 0.9 { through = true }
        guard !counted, duration >= 30, heard >= min(duration / 2, 240) else { return false }
        counted = true
        return true
    }
}

/// Where a sample returns to: the queue as it was, the second it was at, and whether it was playing.
struct ReturnPoint {
    var state: QueueState
    var time: Double
    var wasPlaying: Bool
    var repeatMode: RepeatMode
}

@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()

    @Published private(set) var state = QueueState()
    /// Set while a sample plays over a queue: its end, its failure, Next or "Return" bring that queue back, once.
    @Published private(set) var returnPoint: ReturnPoint?
    /// The queue before the last removal or clearing, while it can still be put back.
    @Published private(set) var undoState: (state: QueueState, cleared: Bool)?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var duration: Double = 0
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var artwork: UIImage?
    @Published var errorText: String?

    let clock = PlaybackClock()
    let stream = StreamStatus()
    private var streamWatch: Task<Void, Never>?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    /// The current entry was loaded again by itself after it failed or got stuck: that happens once.
    private var reloaded = false
    private var streamLoader: TelegramStreamLoader?
    private var loadToken = UUID()
    private var currentFileId: Int?
    private var currentFileSongId: String?
    private var nextEntryId = 0
    private var listen = ListenCounter()
    /// The loaded song has been heard to its end: it is saved once the player leaves it.
    private var heardThrough = false
    /// The Telegram file the player reads, if it does: cleaning up must leave it alone.
    var streamingPath: String? {
        currentFileId.flatMap { FileHub.shared.file($0)?.object("local")?.string("path") }.flatMap { $0.isEmpty ? nil : $0 }
    }
    /// Where a full listen goes (tests catch it here).
    var recordListen: (String, SongCollection?) -> Void = { LibraryStore.shared.recordListen(songId: $0, collection: $1) }
    var recordHeardThrough: (String) -> Void = { LibraryStore.shared.markHeard($0) }
    var saveHeard: (String, Int) -> Void = { LibraryStore.shared.autoSave($0, fileId: $1) }
    /// What the listener asked for: play or pause. An interruption that ends resumes only when this is set.
    private(set) var wantsPlayback = false {
        didSet {
            #if DEBUG
            if !Self.loadsMedia { isPlaying = wantsPlayback }
            #endif
        }
    }

    #if DEBUG
    /// Tests and UI scenarios exercise the real queue without AVPlayer or TDLib.
    static var loadsMedia = Fixtures.uiScenario == nil
    #endif

    var queue: [Song] { state.entries.map(\.song) }
    var entries: [QueueEntry] { state.entries }
    var index: Int { state.index }
    var shuffle: Bool { state.shuffle }
    var source: String? { state.source }
    var current: Song? { state.current?.song }
    var upcoming: ArraySlice<QueueEntry> { state.upcoming }
    var hasNext: Bool { index + 1 < state.entries.count || repeatMode == .all || returnPoint != nil }
    /// The song a sample returns to.
    var returnSong: Song? { returnPoint?.state.current?.song }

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
                self.recover("stopped mid-song", error: error)
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            Task { @MainActor in
                guard let self else { return }
                // Only music the listener left playing comes back after a call: never a paused one.
                if type == .ended, options.contains(.shouldResume), self.wantsPlayback, self.player.currentItem != nil {
                    self.activateSession()
                    self.player.play()
                }
            }
        }
        setupRemoteCommands()
    }

    // MARK: Queue

    private func makeEntries(_ songs: [Song]) -> [QueueEntry] {
        songs.map { song in
            nextEntryId += 1
            return QueueEntry(id: nextEntryId, song: song)
        }
    }

    /// Starts a new queue. Explicitly playing full songs drops a sample's way back and the last undo.
    func play(_ songs: [Song], startAt start: Int = 0, from source: String? = nil, collection: SongCollection? = nil) {
        guard songs.indices.contains(start) else { return }
        let entries = makeEntries(songs)
        returnPoint = nil
        undoState = nil
        state = QueueState(entries: entries, index: start, shuffle: false, order: entries.map(\.id), source: source,
                           collection: collection)
        loadCurrent(autoPlay: true)
    }

    /// A catalog song that isn't yours: its 30-second preview, alone, like any song. Its own row again pauses or
    /// resumes. The queue it interrupts is kept (the first sample's moment, not a later sample's) and comes back
    /// when the sample ends, fails, or on Next or Return.
    func playSample(_ track: Catalog.Track) {
        if current?.sample?.id == track.id { return togglePlay() }
        if returnPoint == nil, let song = current, !song.isSample {
            returnPoint = ReturnPoint(state: state, time: clock.time, wasPlaying: wantsPlayback, repeatMode: repeatMode)
        }
        undoState = nil
        let entries = makeEntries([Song(sample: track)])
        state = QueueState(entries: entries, index: 0, shuffle: false, order: entries.map(\.id), source: nil)
        loadCurrent(autoPlay: true)
    }

    /// Back from a sample to the queue it interrupted: the same entry at the same second, playing only if it was.
    func returnFromSample() {
        guard let point = returnPoint else { return }
        Log.info("player", "back from the sample to \(point.state.current?.song.id ?? "-") at \(Int(point.time)) s")
        returnPoint = nil
        undoState = nil
        state = point.state
        repeatMode = point.repeatMode
        loadCurrent(autoPlay: point.wasPlaying, startTime: point.time)
    }

    /// A sample that couldn't play (an expired or missing preview) returns to its queue. True when it did.
    private func sampleFailed() -> Bool {
        guard current?.isSample == true, returnPoint != nil else { return false }
        returnFromSample()
        return true
    }

    func playShuffled(_ songs: [Song], from source: String? = nil, collection: SongCollection? = nil) {
        guard !songs.isEmpty else { return }
        let entries = makeEntries(songs)
        returnPoint = nil
        undoState = nil
        state = QueueState(entries: entries.shuffled(), index: 0, shuffle: true, order: entries.map(\.id), source: source,
                           collection: collection)
        loadCurrent(autoPlay: true)
    }

    /// Plays these songs right after the current one, in their order, as one change. During a sample they go
    /// into the queue it returns to.
    func playNext(_ songs: [Song]) { insert(songs, next: true) }
    func playNext(_ song: Song) { insert([song], next: true) }

    /// Adds these songs at the end of the queue.
    func playLast(_ songs: [Song]) { insert(songs, next: false) }
    func addToQueue(_ song: Song) { insert([song], next: false) }

    private func insert(_ songs: [Song], next: Bool) {
        guard !songs.isEmpty else { return }
        if returnPoint != nil {
            returnPoint?.state.insert(makeEntries(songs), next: next)
            return
        }
        guard current != nil else { return play(songs) }
        undoState = nil
        state.insert(makeEntries(songs), next: next)
    }

    /// Moves songs among those still to come (offsets count from the first of them). A hand-made order ends
    /// shuffle and becomes the order itself.
    func moveUpcoming(from offsets: IndexSet, to destination: Int) {
        let start = index + 1
        var upcoming = Array(state.upcoming)
        guard !offsets.isEmpty, offsets.allSatisfy(upcoming.indices.contains),
              (0...upcoming.count).contains(destination) else { return }
        let moving = offsets.map { upcoming[$0] }
        upcoming = upcoming.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        upcoming.insert(contentsOf: moving, at: destination - offsets.filter { $0 < destination }.count)
        undoState = nil
        var updated = state
        updated.entries.replaceSubrange(start..., with: upcoming)
        updated.shuffle = false
        updated.order = updated.entries.map(\.id)
        state = updated
    }

    /// Removes songs still to come (offsets count from the first of them); Undo puts them back.
    func removeUpcoming(at offsets: IndexSet) {
        let ids = Set(offsets.compactMap { state.upcoming.dropFirst($0).first?.id })
        guard !ids.isEmpty else { return }
        undoState = (state, false)
        var updated = state
        updated.entries.removeAll { ids.contains($0.id) }
        updated.order.removeAll { ids.contains($0) }
        state = updated
    }

    /// Removes everything still to come; the current song plays on. Undo puts it back.
    func clearUpcoming() {
        guard !state.upcoming.isEmpty else { return }
        undoState = (state, true)
        var updated = state
        let ids = Set(updated.upcoming.map(\.id))
        updated.entries.removeAll { ids.contains($0.id) }
        updated.order.removeAll { ids.contains($0) }
        state = updated
    }

    /// Puts back what the last removal or clearing took, while the same entry is still playing.
    func undoQueueChange() {
        guard let undo = undoState else { return }
        undoState = nil
        guard undo.state.current?.id == state.current?.id, undo.state.index == state.index else { return }
        state = undo.state
    }

    /// Shuffles what is still to come; off again, what is still to come plays in its unshuffled order. Songs
    /// played meanwhile stay played either way.
    func toggleShuffle() {
        guard current != nil else { return }
        var updated = state
        var upcoming = Array(updated.upcoming)
        if updated.shuffle {
            let rank = Dictionary(uniqueKeysWithValues: updated.order.enumerated().map { ($1, $0) })
            upcoming.sort { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
        } else {
            upcoming.shuffle()
        }
        updated.entries.replaceSubrange((updated.index + 1)..., with: upcoming)
        updated.shuffle.toggle()
        undoState = nil
        state = updated
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    /// Drops songs that are gone from the library (hidden or deleted from Telegram) out of the queue and out of
    /// the queue a sample returns to; songs still there (other copies included) and samples stay. When the current
    /// song is one of them, playback pauses and the next remaining song becomes current, paused.
    func dropFromQueue(_ gone: Set<String>) {
        guard !gone.isEmpty else { return }
        if var point = returnPoint {
            if point.state.drop(gone) { point.time = 0 }
            returnPoint = point.state.entries.isEmpty ? nil : point
        }
        undoState = nil
        guard !state.entries.isEmpty else { return }
        var updated = state
        let currentGone = updated.drop(gone)
        state = updated
        guard currentGone else { return }
        pause()
        isPlaying = false
        if state.entries.isEmpty {
            loadToken = UUID()
            streamLoader?.cancelAll()
            streamLoader = nil
            player.replaceCurrentItem(with: nil)
            heardThrough = false
            LibraryStore.shared.playerLeft(playing: nil)
            isLoading = false
            streamWatch?.cancel()
            stream.reset()
            clock.time = 0
            duration = 0
            errorText = nil
            artwork = nil
            updateNowPlaying()
        } else {
            loadCurrent(autoPlay: false)
        }
    }

    /// The queue's songs as the library has them now (a like, a download, a new title), matched by id
    /// in the new list itself: the library's lookups may still belong to the old one while it changes.
    func refresh(from songs: [Song]) {
        guard !state.entries.isEmpty else { return }
        var wanted = Set(state.entries.map(\.song.id))
        if let point = returnPoint { wanted.formUnion(point.state.entries.map(\.song.id)) }
        var fresh: [String: Song] = [:]
        for song in songs where wanted.contains(song.id) { fresh[song.id] = song }
        guard !fresh.isEmpty else { return }
        var updated = state
        if updated.refresh(fresh) { state = updated }
        if var point = returnPoint, point.state.refresh(fresh) { returnPoint = point }
    }

    /// An ordered album is played while it still comes: samples whose songs are in the library by now become those
    /// songs, in place. The one playing stays a sample till it is loaded again.
    func takeArrived(_ library: LibraryStore, currentToo: Bool = false) {
        var updated = state
        for position in updated.entries.indices where currentToo || position != updated.index {
            guard let track = updated.entries[position].song.sample, let song = library.song(of: track) else { continue }
            updated.entries[position].song = song
        }
        if updated.entries != state.entries { state = updated }
    }

    // MARK: Controls

    func togglePlay() {
        if isPlaying { pause() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        wantsPlayback = true
        #if DEBUG
        if !Self.loadsMedia { return }
        #endif
        if player.currentItem == nil || errorText != nil {   // a failed item never plays again
            loadCurrent(autoPlay: true, startTime: clock.time)
            return
        }
        activateSession()
        player.play()
    }

    func pause() {
        wantsPlayback = false
        player.pause()
    }

    func next() {
        if current?.isSample == true, returnPoint != nil { return returnFromSample() }
        guard !state.entries.isEmpty else { return }
        if index + 1 < state.entries.count {
            state.index += 1
        } else {
            state.index = 0
            if repeatMode != .all {
                loadCurrent(autoPlay: false)
                return
            }
        }
        loadCurrent(autoPlay: true)
    }

    func previous() {
        guard !state.entries.isEmpty else { return }
        if clock.time > 3 || index == 0 {
            seek(to: 0)
            return
        }
        state.index -= 1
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
    func stage(_ songs: [Song], at start: Int = 0, playing: Bool = true, time: Double = 0, from source: String? = nil) {
        let entries = makeEntries(songs)
        state = QueueState(entries: entries, index: start, shuffle: false, order: entries.map(\.id), source: source)
        returnPoint = nil
        undoState = nil
        repeatMode = .off
        wantsPlayback = playing
        isPlaying = playing
        isLoading = false
        stream.reset()
        errorText = nil
        duration = songs.indices.contains(start) ? Double(songs[start].duration) : 0
        clock.time = time
    }
    #endif

    /// Jumps to an entry of the queue; the ones skipped count as played.
    func play(at queueIndex: Int) {
        guard state.entries.indices.contains(queueIndex) else { return }
        if !(state.entries[queueIndex].song.isSample) { returnPoint = nil }
        state.index = queueIndex
        loadCurrent(autoPlay: true)
    }

    /// Jumps to the entry with this id (a row of the queue).
    func play(entry id: Int) {
        if let position = state.entries.firstIndex(where: { $0.id == id }) { play(at: position) }
    }

    func trackEnded() {   // UI scenarios call it too
        Log.info("player", "ended \(current?.id ?? "-")")
        if current?.isSample == true, returnPoint != nil {
            returnFromSample()
        } else if repeatMode == .one {
            listen.reset()   // each time round is a listen of its own
            seek(to: 0)
            player.play()
        } else {
            next()
        }
    }

    // MARK: Loading

    /// Loads the current entry; `startTime`: the second to start from (back from a sample); `again`: see `recover`.
    private func loadCurrent(autoPlay: Bool, startTime: Double = 0, again: Bool = false) {
        if current?.isSample == true { takeArrived(LibraryStore.shared, currentToo: true) }
        guard let song = current else { return }
        wantsPlayback = autoPlay
        listen.reset()
        #if DEBUG
        if !Self.loadsMedia {
            duration = Double(song.duration)
            clock.time = startTime
            return
        }
        #endif
        Log.info("player", "load \(song.id) \"\(song.title)\" · \(song.displayArtist), \(song.fileExtension), autoplay \(autoPlay), queue \(index + 1)/\(state.entries.count)")
        let token = UUID()
        loadToken = token
        reloaded = again
        itemObservation = nil
        errorText = nil
        isLoading = true
        duration = Double(song.duration)
        clock.time = startTime
        streamLoader?.cancelAll()
        streamLoader = nil
        player.replaceCurrentItem(with: nil)
        // Only now: while it played, asking for the whole file could have moved the download from where the player reads.
        if heardThrough, let old = currentFileId, let oldSong = currentFileSongId { saveHeard(oldSong, old) }
        heardThrough = false
        LibraryStore.shared.playerLeft(playing: song.id)
        if let old = currentFileId, let oldSong = currentFileSongId, oldSong != song.id,
           !LibraryStore.shared.downloading.contains(oldSong), !LibraryStore.shared.saving.contains(oldSong) {
            Task { await TGApi.cancelDownload(fileId: old) }
        }
        currentFileId = nil
        currentFileSongId = nil
        artwork = nil
        updateNowPlaying()
        loadArtwork(for: song, token: token)
        watchStream(of: song)

        Task {
            do {
                let item = try await makeItem(for: song, token: token)
                guard token == loadToken else { return }
                if startTime > 0 { seeksRunning += 1 }   // the new item's first ticks say 0 until the seek lands
                observe(item)
                player.replaceCurrentItem(with: item)
                if startTime > 0 {
                    await Self.waitUntilReady(item)
                    seeksRunning -= 1
                    guard token == loadToken else { return }
                    seek(to: startTime)
                }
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
                if sampleFailed() { return }
                isLoading = false
                errorText = TelegramService.friendly(error)
                // A song deleted from its chat can't come back: go on to the next one.
                if (error as? TDError)?.code == 404, autoPlay, index + 1 < state.entries.count {
                    state.index += 1
                    loadCurrent(autoPlay: true)
                }
            }
        }
    }

    /// A failed item leaves the player "waiting" for ever: `timeControlStatus` doesn't change, so it is watched itself.
    private func observe(_ item: AVPlayerItem) {
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                self.recover("item failed", error: item.error)
            }
        }
    }

    /// The song failed, or it is all here and doesn't start: loads it again from the same second, once (what Next and
    /// Previous did by hand on 25 December). The second time it stops with an error; Play tries again.
    private func recover(_ reason: String, error: Error?) {
        guard let song = current, errorText == nil else { return }
        let time = clock.time
        Log.error("player", "\(reason) \(song.id) at \(Int(time)) s, \(reloaded ? "again, giving up" : "loading it again"): "
            + "\(error.map { "\($0)" } ?? "no error"); item \(player.currentItem?.status.rawValue ?? -1), "
            + "waiting for \(player.reasonForWaitingToPlay?.rawValue ?? "-"), "
            + "buffered \(player.currentItem?.loadedTimeRanges.map { Int($0.timeRangeValue.end.seconds) } ?? []) s, "
            + "requests open \(streamLoader?.openRequests ?? 0), "
            + "output \(AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue))")
        if sampleFailed() { return }
        if reloaded {
            pause()
            isLoading = false
            errorText = error?.localizedDescription ?? String(localized: "The song didn't start. Tap Play to try again.")
            return
        }
        let heard = listen
        loadCurrent(autoPlay: wantsPlayback, startTime: time, again: true)
        listen = heard   // the same listen goes on: it counts once
    }

    /// Follows how the song comes from Telegram until it has come whole.
    private func watchStream(of song: Song) {
        streamWatch?.cancel()
        stream.reset()
        guard !song.isSample, LibraryStore.shared.localURL(for: song) == nil else { return }
        streamWatch = Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled else { return }
                let file = self.currentFileId.flatMap { FileHub.shared.file($0) }
                let local = file?.object("local")
                let size = max(file?.int64("size") ?? 0, file?.int64("expected_size") ?? 0)
                let done = local?.bool("is_downloading_completed") ?? false
                let loading = self.isLoading && self.errorText == nil
                self.stream.update(ready: done ? size : local?.int64("downloaded_size") ?? 0, size: size, loading: loading)
                // The second time longer: a slow AirPlay speaker may be what it waits for.
                if self.stream.stuck >= (self.reloaded ? 15 : 3) { return self.recover("all here but not playing", error: nil) }
                if !loading, done || self.errorText != nil { return }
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

    /// A seek before the item is ready may be dropped: wait for it (at most 10 s, then seek anyway).
    private static func waitUntilReady(_ item: AVPlayerItem) async {
        guard item.status == .unknown else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await status in item.publisher(for: \.status).values where status != .unknown { break } }
            group.addTask { try? await Task.sleep(nanoseconds: 10_000_000_000) }
            await group.next()
            group.cancelAll()
        }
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
        heard(seconds)
        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0,
           abs(itemDuration - duration) > 0.5 {
            duration = itemDuration
            updateNowPlaying()
        }
    }

    /// Counts the current song into the listening history once enough of it has played, and notes when it was heard to
    /// its end; samples never count.
    func heard(_ seconds: Double) {
        guard isPlaying, let song = current, !song.isSample else { return }
        let wasThrough = listen.through
        let counts = listen.advance(to: seconds, duration: duration)
        if listen.through && !wasThrough {
            heardThrough = true
            recordHeardThrough(song.id)
        }
        guard counts else { return }
        let collection = state.collection ?? song.albumKey.map(SongCollection.album)
        Log.info("player", "listened \(song.id) from \(collection?.historyKey ?? "-")")
        recordListen(song.id, collection)
    }

    private func statusChanged(_ status: AVPlayer.TimeControlStatus) {
        #if DEBUG
        if !Self.loadsMedia { return }   // the idle AVPlayer's first report would stop a staged queue
        #endif
        switch status {
        case .playing: Log.info("player", "playing")
        case .paused: Log.info("player", "paused at \(Int(clock.time)) s")
        case .waitingToPlayAtSpecifiedRate:
            Log.info("player", "waiting: \(player.reasonForWaitingToPlay?.rawValue ?? "?")")
        @unknown default: break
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
