import SnapshotTesting
import SwiftUI
import XCTest
@testable import OpenTGPlayer

/// The main screens drawn over the fixture library and compared with the pictures in __Snapshots__/.
/// A change that moves a pixel fails here with a diff; when the change is meant, record again:
///   scripts/test.sh --record ScreenSnapshotTests/testPlaylist
/// Compare every failed variant with its local reference before recording, then run scripts/test.sh again.
/// Pictures depend on the simulator and iOS version: always run through scripts/test.sh, which pins them.
@MainActor
final class ScreenSnapshotTests: XCTestCase {
    /// Small light, big dark, and the worst case: small with huge text.
    /// In Russian (scripts/test.sh runs the app with -testLanguage ru): the user's language, and the longer one.
    private static let looks: [(String, ViewImageConfig, UITraitCollection)] = [
        // The phone's default text size spelled out: unset, scaled text (Dynamic Type) would draw a size smaller.
        ("small-light", .iPhone8, .init(traitsFrom: [.init(userInterfaceStyle: .light), .init(preferredContentSizeCategory: .large)])),
        ("big-dark", .iPhone13ProMax, .init(traitsFrom: [.init(userInterfaceStyle: .dark), .init(preferredContentSizeCategory: .large)])),
        ("small-dark-hugetext", .iPhone8,
         .init(traitsFrom: [.init(userInterfaceStyle: .dark), .init(preferredContentSizeCategory: .accessibilityExtraLarge)])),
    ]

    override func setUp() async throws {
        // The screens keep their sort, filter and grid choices in UserDefaults: start from the defaults.
        for key in ["songSort", "libraryFilter", "libraryOrder", "libraryGrid", "libraryPins", "libraryOffline",
                    AutoSaveLimit.key, "searchHistory.0", "searchHistory.\(Fixtures.chat)"] {   // recent searches left by UI scenarios
            UserDefaults.standard.removeObject(forKey: key)
        }
        PlayerController.loadsMedia = false   // a staged sample must not reach for its preview
        PlayerController.shared.stage([])
        // Artist photos come from Deezer: known as "none" here, so the pictures don't depend on the network.
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: ["Linkin Park", "Кино", Fixtures.longArtist].map { (CatalogMatch.key($0), "") }),
                                  forKey: "artistPhotos")
    }

    private func snap(_ view: some View, library: LibraryStore,
                      file: StaticString = #filePath, testName: String = #function, line: UInt = #line) async {
        await Fixtures.warmCovers(library)
        for (name, config, traits) in Self.looks {
            let screen = UIHostingController(rootView: view.fixtureEnvironment(library))
            // A moment for SwiftUI's second pass (a hidden navigation bar, toolbar items) before the picture.
            assertSnapshot(of: screen, as: .wait(for: 0.3, on: .image(on: config, perceptualPrecision: 0.98, traits: traits)),
                           named: name, file: file, testName: testName, line: line)
        }
    }

    func testStorageTimeout() async {
        await snap(NavigationStack {
            StoragePickerView(onDone: {}, loadForums: { throw TDError(code: 408, message: "timeout") })
        }, library: Fixtures.library(empty: true))
    }

    func testGuestSearch() async {
        await snap(NavigationStack { SearchView(loadCharts: { [] }) }, library: Fixtures.library(empty: true))
    }

    func testSongs() async {
        await snap(NavigationStack { SongsListView() }, library: Fixtures.library())
    }

    func testSongsEmpty() async {
        await snap(NavigationStack { SongsListView() }, library: Fixtures.library(empty: true))
    }

    func testLibrary() async {
        await snap(NavigationStack { LibraryHomeView(openSearch: {}) }, library: Fixtures.library())
    }

    func testPlaylist() async {
        let library = Fixtures.library()
        await snap(NavigationStack { CollectionDetailView(collection: .playlist(library.playlists[0].id)) }, library: library)
    }

    func testPhoneStorage() async {
        await snap(NavigationStack { PhoneStorageView(loadTemporary: { 4_000_000 }) }, library: Fixtures.autoSavedLibrary())
    }

    /// The grey arrow of songs that saved themselves beside the accent one of downloads.
    func testSongsSavedByThemselves() async {
        await snap(NavigationStack { SongsListView() }, library: Fixtures.autoSavedLibrary())
    }

    func testSongsWithMiniPlayer() async {
        let library = Fixtures.library()
        Fixtures.stagePlayer(library, long: true)
        let screen = ZStack(alignment: .bottom) {
            NavigationStack { SongsListView() }
            MiniPlayerBar(requestsOpen: .constant(false), onOpen: {}).padding(.horizontal, 8).padding(.bottom, 60)
        }
        await snap(screen, library: library)
    }

    func testNowPlaying() async {
        let library = Fixtures.library()
        Fixtures.stagePlayer(library)
        await snap(NowPlayingView(), library: library)
    }

    override func tearDown() async throws {
        PlayerController.shared.stage([])
        PlayerController.loadsMedia = Fixtures.uiScenario == nil
    }

    /// 19:00 on a fixed day: "Good evening" whenever the tests run.
    static let evening = Calendar.current.date(bySettingHour: 19, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_765_000_000))!

    func testHome() async {
        let library = Fixtures.library()
        await snap(NavigationStack { HomeView(recommendations: Fixtures.recommendations, loadCharts: { Fixtures.charts }, now: { Self.evening }) },
                   library: library)
    }

    /// No history, no suggestions, no chart: those shelves are left out without a gap.
    func testHomeEmpty() async {
        await snap(NavigationStack { HomeView(recommendations: [], loadCharts: { [] }, now: { Self.evening }) },
                   library: Fixtures.library(empty: true))
    }

    func testNowPlayingSample() async {
        let library = Fixtures.library()
        Fixtures.stageSample(library)
        await snap(NowPlayingView(), library: library)
    }

    func testQueue() async {
        let library = Fixtures.library()
        Fixtures.stagePlayer(library)
        PlayerController.shared.playLast([library.song(Fixtures.id(201))!])   // the same song twice
        await snap(QueueSheet(), library: library)
    }
}
