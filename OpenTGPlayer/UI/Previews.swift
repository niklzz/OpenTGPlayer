#if DEBUG
import SwiftUI

// Every main screen over the fixture library (Debug/Fixtures.swift): open this file and the canvas shows them all.
// The snapshot tests (Tests/OpenTGPlayerTests/ScreenSnapshotTests.swift) draw the same screens.

#Preview("Storage · timeout") {
    NavigationStack {
        StoragePickerView(onDone: {}, loadForums: { throw TDError(code: 408, message: "timeout") })
    }.fixtureEnvironment(Fixtures.library(empty: true))
}

#Preview("Search · guest") {
    NavigationStack { SearchView(loadCharts: { [] }) }.fixtureEnvironment(Fixtures.library(empty: true))
}

#Preview("Songs") {
    NavigationStack { SongsListView() }.fixtureEnvironment(Fixtures.library())
}

#Preview("Songs · empty") {
    NavigationStack { SongsListView() }.fixtureEnvironment(Fixtures.library(empty: true))
}

#Preview("Library") {
    NavigationStack { LibraryHomeView(openSearch: {}) }.fixtureEnvironment(Fixtures.library())
}

#Preview("Playlist") {
    let library = Fixtures.library()
    return NavigationStack { CollectionDetailView(collection: .playlist(library.playlists[0].id)) }.fixtureEnvironment(library)
}

#Preview("Liked Songs") {
    NavigationStack { CollectionDetailView(collection: .liked) }.fixtureEnvironment(Fixtures.library())
}

#Preview("iPhone Storage") {
    NavigationStack { PhoneStorageView(loadTemporary: { 240_000_000 }) }.fixtureEnvironment(Fixtures.autoSavedLibrary())
}

#Preview("Song rows") {
    let library = Fixtures.library()
    return List(library.songs) { song in
        SongRow(song: song, isCurrent: song.title == "Numb")
    }
    .darkList()
    .fixtureEnvironment(library)
}

#Preview("Mini player · long names") {
    let library = Fixtures.library()
    Fixtures.stagePlayer(library, long: true)
    return MiniPlayerBar(requestsOpen: .constant(false), onOpen: {})
        .padding()
        .fixtureEnvironment(library)
}

#Preview("Now Playing") {
    let library = Fixtures.library()
    Fixtures.stagePlayer(library)
    return NowPlayingView().fixtureEnvironment(library)
}

#Preview("Now Playing · sample") {
    let library = Fixtures.library()
    PlayerController.loadsMedia = false
    Fixtures.stageSample(library)
    return NowPlayingView().fixtureEnvironment(library)
}

#Preview("Queue") {
    let library = Fixtures.library()
    Fixtures.stagePlayer(library)
    PlayerController.shared.playLast([library.song(Fixtures.id(201))!])
    return QueueSheet().fixtureEnvironment(library)
}
#endif
