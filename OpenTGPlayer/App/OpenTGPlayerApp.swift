import SwiftUI

@main
struct OpenTGPlayerApp: App {
    @StateObject private var telegram = TelegramService.shared
    @StateObject private var library = LibraryStore.shared
    @StateObject private var player = PlayerController.shared

    init() {
        Log.start()
        URLCache.shared = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(telegram)
                .environmentObject(library)
                .environmentObject(player)
                .onAppear {
                    telegram.startIfPossible()
                }
        }
    }
}
