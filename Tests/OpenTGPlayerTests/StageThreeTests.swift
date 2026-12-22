import XCTest
@testable import OpenTGPlayer

/// Stage 3 (docs/v3-plan.md): a sample doesn't lose the queue, and queue edits touch only what is still to come.
@MainActor
final class StageThreeTests: XCTestCase {
    private var player: PlayerController { .shared }
    private var library: LibraryStore!

    override func setUp() async throws {
        PlayerController.loadsMedia = false
        library = Fixtures.library()
    }

    override func tearDown() async throws {
        PlayerController.shared.stage([])
        PlayerController.loadsMedia = Fixtures.uiScenario == nil
    }

    private func song(_ message: Int64) -> Song { library.song(Fixtures.id(message))! }
    private var upcomingTitles: [String] { player.upcoming.map(\.song.title) }

    private func sample(_ id: Int64, preview: URL? = URL(string: "https://example.invalid/s.m4a")) -> Catalog.Track {
        Catalog.Track(id: id, albumId: 1, title: "Sample \(id)", artist: "Band", album: "Album", number: 1, disc: 1,
                      duration: 200, preview: preview, artwork: nil, link: nil, year: nil)
    }

    // MARK: Samples

    func testTwoSamplesReturnToTheFirstMomentOnce() {
        Fixtures.stagePlayer(library)   // Road Trip: Numb at 1:01, then Группа крови
        let numbEntry = player.state.current?.id
        let next = upcomingTitles.first
        player.playSample(sample(1))
        player.clock.time = 12
        player.playSample(sample(2))   // the second sample keeps the first one's way back
        XCTAssertEqual(player.current?.sample?.id, 2)
        XCTAssertEqual(player.returnSong?.title, "Numb")

        player.next()   // Next on a sample = back
        XCTAssertEqual(player.state.current?.id, numbEntry)
        XCTAssertEqual(player.clock.time, 61)
        XCTAssertEqual(upcomingTitles.first, next)
        XCTAssertEqual(player.source, "Road Trip 🚗")
        XCTAssertTrue(player.isPlaying)
        XCTAssertNil(player.returnPoint)

        player.returnFromSample()   // only once
        XCTAssertEqual(player.state.current?.id, numbEntry)
    }

    /// An album played while it still comes: a sample still ahead becomes the song once that is in the library.
    func testSamplesAheadBecomeTheSongsThatArrived() {
        let library = Fixtures.library(), player = PlayerController.shared
        let numb = library.songs.first { $0.title == "Numb" }!
        // Deezer's ids are negative: found by names, so the fixture needs no iTunes links.
        let ahead = Catalog.Track(id: -5, albumId: 1, title: numb.title, artist: numb.artist, album: "", number: 1, disc: 1,
                                  duration: numb.duration, preview: URL(string: "https://example.invalid/s.m4a"), artwork: nil, link: nil, year: nil)
        player.play([Song(sample: sample(1)), Song(sample: ahead), Song(sample: sample(2))])
        let entries = player.entries.map(\.id)
        player.takeArrived(library)
        XCTAssertEqual(player.queue.map(\.isSample), [true, false, true])
        XCTAssertEqual(player.queue[1].title, "Numb")
        XCTAssertEqual(player.entries.map(\.id), entries)
        player.stage([])
    }

    func testPausedQueueStaysPausedAfterSample() {
        Fixtures.stagePlayer(library, playing: false)
        player.playSample(sample(1))
        XCTAssertTrue(player.isPlaying)
        player.returnFromSample()
        XCTAssertEqual(player.current?.title, "Numb")
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.clock.time, 61)
    }

    func testShuffleAndRepeatComeBackAfterSample() {
        player.stage((101...104).map(song) + [song(201), song(202)], at: 0, time: 30)
        player.toggleShuffle()
        player.cycleRepeat()
        let order = player.entries.map(\.id)
        player.playSample(sample(1))
        XCTAssertFalse(player.shuffle)
        player.returnFromSample()
        XCTAssertTrue(player.shuffle)
        XCTAssertEqual(player.repeatMode, .all)
        XCTAssertEqual(player.entries.map(\.id), order)
    }

    func testPlayingFullSongsDropsTheWayBack() {
        Fixtures.stagePlayer(library)
        player.playSample(sample(1))
        player.play([song(201), song(202)])
        XCTAssertNil(player.returnPoint)
        player.next()
        XCTAssertEqual(player.current?.title, "Закрой за мной дверь, я ухожу")
    }

    func testQueueCommandsDuringSampleGoToTheReturnQueue() {
        Fixtures.stagePlayer(library)
        player.playSample(sample(1))
        player.playNext([song(102), song(103)])
        XCTAssertEqual(player.entries.count, 1)
        player.returnFromSample()
        XCTAssertEqual(Array(upcomingTitles.prefix(3)), ["Don't Stay", "Somewhere I Belong", "Группа крови"])
    }

    /// A preview that can't load (no URL, an expired one) brings the queue back at the same second.
    func testFailedSampleReturns() async {
        Fixtures.stagePlayer(library)
        PlayerController.loadsMedia = true
        player.playSample(sample(9, preview: nil))
        for _ in 0..<100 where player.returnPoint != nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNil(player.returnPoint)
        XCTAssertEqual(player.current?.title, "Numb")
        XCTAssertEqual(player.clock.time, 61)
    }

    func testHiddenSongsLeaveTheReturnQueue() {
        Fixtures.stagePlayer(library)
        player.playSample(sample(1))
        player.dropFromQueue([Fixtures.id(201)])
        player.returnFromSample()
        XCTAssertEqual(player.current?.title, "Numb")
        XCTAssertFalse(upcomingTitles.contains("Группа крови"))
    }

    // MARK: Queue edits

    /// A/B/A/C: the second A moves and goes alone; Undo puts it back where it was.
    func testDuplicateEntriesMoveAndRemoveByPosition() {
        let a = song(101), b = song(102), c = song(103)
        player.stage([song(104), a, b, a, c], at: 0)
        let secondA = player.upcoming.dropFirst(2).first!.id
        player.moveUpcoming(from: [2], to: 0)
        XCTAssertEqual(player.upcoming.first?.id, secondA)
        XCTAssertEqual(upcomingTitles, ["Foreword", "Foreword", "Don't Stay", "Somewhere I Belong"])
        XCTAssertEqual(player.current?.title, "Numb")

        player.removeUpcoming(at: [0])
        XCTAssertFalse(player.upcoming.contains { $0.id == secondA })
        XCTAssertEqual(upcomingTitles, ["Foreword", "Don't Stay", "Somewhere I Belong"])
        player.undoQueueChange()
        XCTAssertEqual(player.upcoming.first?.id, secondA)
        XCTAssertNil(player.undoState)
    }

    func testMoveDownWithHandleMenu() {
        player.stage([song(104), song(101), song(102), song(103)], at: 0)
        player.moveUpcoming(from: [0], to: 2)   // "Move Down"
        XCTAssertEqual(upcomingTitles, ["Don't Stay", "Foreword", "Somewhere I Belong"])
    }

    func testClearLastSongThenUndoAndRepeat() {
        player.stage([song(101), song(102)], at: 0)
        player.removeUpcoming(at: [0])
        XCTAssertTrue(player.upcoming.isEmpty)
        XCTAssertFalse(player.hasNext)
        player.undoQueueChange()
        XCTAssertEqual(upcomingTitles, ["Don't Stay"])

        player.clearUpcoming()
        XCTAssertEqual(player.undoState?.cleared, true)
        XCTAssertEqual(player.current?.title, "Foreword")
        player.cycleRepeat()   // repeat all: the last song left starts over
        XCTAssertTrue(player.hasNext)
        player.next()
        XCTAssertEqual(player.current?.title, "Foreword")

        player.stage([song(101), song(102), song(103)], at: 0)
        player.clearUpcoming()
        player.playLast([song(104)])   // another change: the clearing can't come back over it
        XCTAssertNil(player.undoState)
        XCTAssertEqual(upcomingTitles, ["Numb"])
    }

    func testPlayNextInsertsCollectionInOrderAndPlayLastAppends() {
        player.stage([song(104), song(201)], at: 0)
        player.playNext([song(101), song(102), song(103)])
        XCTAssertEqual(upcomingTitles, ["Foreword", "Don't Stay", "Somewhere I Belong", "Группа крови"])
        player.playLast([song(202)])
        XCTAssertEqual(upcomingTitles.last, "Закрой за мной дверь, я ухожу")
    }

    /// Shuffle off: what is still to come in its original order, songs played meanwhile not again.
    func testUnshuffleKeepsPlayedSongsPlayed() {
        let songs = [song(101), song(102), song(103), song(104), song(201), song(202)]
        player.stage(songs, at: 0)
        player.toggleShuffle()
        XCTAssertEqual(player.current?.title, "Foreword")
        player.next()
        player.next()
        let played = Set(player.entries.prefix(player.index + 1).map(\.song.title))
        player.toggleShuffle()
        XCTAssertEqual(player.index, 2)
        let expected = songs.map(\.title).filter { !played.contains($0) }
        XCTAssertEqual(upcomingTitles, expected)
    }

    func testPlayNextDuringShuffleStillComesNextAfterUnshuffle() {
        player.stage([song(101), song(102), song(103), song(104)], at: 0)
        player.toggleShuffle()
        player.playNext([song(201)])
        XCTAssertEqual(upcomingTitles.first, "Группа крови")
        player.toggleShuffle()
        XCTAssertEqual(upcomingTitles, ["Группа крови", "Don't Stay", "Somewhere I Belong", "Numb"])
    }

    func testManualMoveEndsShuffle() {
        player.stage([song(101), song(102), song(103), song(104)], at: 0)
        player.toggleShuffle()
        player.moveUpcoming(from: [2], to: 0)
        let order = upcomingTitles
        XCTAssertFalse(player.shuffle)
        player.toggleShuffle()
        player.toggleShuffle()
        XCTAssertEqual(upcomingTitles, order)
    }

    func testJumpingToAnUpcomingRowKeepsTheSkippedOnesPlayed() {
        player.stage([song(101), song(102), song(103), song(104)], at: 0)
        let target = player.upcoming.dropFirst(2).first!.id
        player.play(entry: target)
        XCTAssertEqual(player.current?.title, "Numb")
        XCTAssertEqual(player.index, 3)
        player.previous()
        XCTAssertEqual(player.current?.title, "Somewhere I Belong")
    }
}
