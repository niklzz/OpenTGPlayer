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

    /// Unit and snapshot tests run inside the app: it then stays blank, without Telegram or a sync.
    private static let underTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let scenario = Fixtures.uiScenario {
                ScenarioView(scenario: scenario)
            } else {
                content
            }
            #else
            content
            #endif
        }
    }

    @ViewBuilder private var content: some View {
        if Self.underTests {
            Color.clear
        } else {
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
