import SnapshotTesting
import SwiftUI
import XCTest
@testable import OpenTGPlayer

/// The main screens drawn over the fixture library and compared with the pictures in __Snapshots__/.
/// A change that moves a pixel fails here with a diff; when the change is meant, record again:
///   scripts/test.sh --record   (then look at the new PNGs in git diff before committing them)
/// Pictures depend on the simulator and iOS version: always run through scripts/test.sh, which pins them.
@MainActor
final class ScreenSnapshotTests: XCTestCase {
    /// Small and big iPhone, light and dark, and the worst case: small with huge text.
    /// In Russian (scripts/test.sh runs the app with -testLanguage ru): the user's language, and the longer one.
    private static let looks: [(String, ViewImageConfig, UITraitCollection)] = [
        ("small-light", .iPhone8, .init(userInterfaceStyle: .light)),
        ("small-dark", .iPhone8, .init(userInterfaceStyle: .dark)),
        ("big-light", .iPhone13ProMax, .init(userInterfaceStyle: .light)),
        ("big-dark", .iPhone13ProMax, .init(userInterfaceStyle: .dark)),
        ("small-dark-hugetext", .iPhone8,
         .init(traitsFrom: [.init(userInterfaceStyle: .dark), .init(preferredContentSizeCategory: .accessibilityExtraLarge)])),
    ]

    override func setUp() async throws {
        // The screens keep their sort, filter and grid choices in UserDefaults: start from the defaults.
        for key in ["songSort", "libraryFilter", "libraryOrder", "libraryGrid", "libraryPins", "libraryOffline"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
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
}
