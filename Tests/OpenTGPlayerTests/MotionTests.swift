import XCTest
@testable import OpenTGPlayer

/// The parts of the movements that decide something (docs/mockups/motion.html).
@MainActor
final class MotionTests: XCTestCase {
    private func deck(_ entry: Int, _ index: Int, of count: Int) -> CoverDeck { CoverDeck(.init(entry: entry, index: index, count: count, url: "\(entry)")) }

    func testCoverComesFromTheSideItWasSwipedFrom() {
        var deck = deck(11, 1, of: 4)
        deck.show(.init(entry: 12, index: 2, count: 4, url: nil))
        XCTAssertEqual(deck.place, 1)
        deck.show(.init(entry: 11, index: 1, count: 4, url: nil))
        XCTAssertEqual(deck.place, 0)
        deck.show(.init(entry: 10, index: 0, count: 4, url: nil))
        XCTAssertEqual(deck.place, -1)
    }

    func testQueueStartingOverAndANewQueueGoForward() {
        var deck = deck(13, 3, of: 4)
        deck.show(.init(entry: 10, index: 0, count: 4, url: nil))   // repeat all
        XCTAssertEqual(deck.place, 1)
        deck.show(.init(entry: 50, index: 0, count: 1, url: nil))   // a sample
        XCTAssertEqual(deck.place, 2)
    }

    func testTheSameSongMovedInTheQueueStaysAndOldCoversGo() {
        var deck = deck(1, 5, of: 9)
        deck.show(.init(entry: 1, index: 2, count: 6, url: nil))
        XCTAssertEqual(deck.place, 0)
        deck.show(.init(entry: 2, index: 1, count: 6, url: nil))   // compared with where it is now
        XCTAssertEqual(deck.place, -1)
        for entry in 3...20 { deck.show(.init(entry: entry, index: entry, count: 30, url: nil)) }
        XCTAssertEqual(deck.slots.count, 3)
        XCTAssertEqual(deck.slots.last?.id.entry, 20)
    }

    func testEachCoverKeepsItsOwnPicture() {
        var deck = deck(1, 0, of: 3)
        deck.show(.init(entry: 1, index: 0, count: 3, url: "better"))   // the same song, a better cover
        deck.show(.init(entry: 2, index: 1, count: 3, url: "2"))
        deck.show(.init(entry: 3, index: 2, count: 3, url: "3"))
        XCTAssertEqual(deck.slots.map(\.url), ["better", "2", "3"])
    }

    func testHeartSwellsAndComesBackToItsSize() {
        XCTAssertEqual(LikeSwell.scale(0), 1, accuracy: 0.001)
        XCTAssertEqual(LikeSwell.scale(0.5), 1.45, accuracy: 0.001)
        XCTAssertEqual(LikeSwell.scale(1), 1, accuracy: 0.001)
        XCTAssertLessThan(LikeSwell.scale(0.08), 1)
    }

    func testOpenCoverClosesOnlyWhenPulledDown() {
        XCTAssertFalse(CoverDrag.closes(60, thrown: 80), "a little: it springs back")
        XCTAssertTrue(CoverDrag.closes(120, thrown: 130), "far enough")
        XCTAssertTrue(CoverDrag.closes(40, thrown: 500), "a quick throw")
        XCTAssertFalse(CoverDrag.closes(-300, thrown: -900), "never upwards")
        XCTAssertEqual([-50, 0, 160, 900].map(CoverDrag.pulled), [0, 0, 0.5, 1])
    }
}
