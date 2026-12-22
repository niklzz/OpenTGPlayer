import SwiftUI

enum AppTab: Hashable {
    case home, search, library
}

struct RootView: View {
    @EnvironmentObject private var telegram: TelegramService
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("didFinishSetup") private var didFinishSetup = false

    var body: some View {
        Group {
            if didFinishSetup {
                MainView()
            } else {
                WelcomeFlow { didFinishSetup = true }
            }
        }
        .tint(.accent)
        .onChange(of: telegram.step) { step in
            guard step == .ready else { return }
            if library.storage == nil {
                Task { await library.pickStorageIfObvious() }
            } else {
                library.syncAll()
            }
        }
        .onReceive(library.$songs) { songs in player.refresh(from: songs) }
        .onChange(of: library.songs.count) { _ in player.takeArrived(library) }   // after the change: it needs the new lookups
        .onChange(of: scenePhase) { phase in
            Log.setActive(phase == .active)
            Log.info("app", "scene \(phase)")
            if phase == .active && telegram.isReady { library.syncIfStale() }
        }
    }
}

struct MainView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerController
    @State private var tab: AppTab = .home
    @State private var stacks = TabStacks()
    @State private var showPlayer = false
    @State private var requestsOpen = false
    @ObservedObject private var requests = RequestStore.shared
    @ObservedObject private var links = SongLinks.shared
    @State private var showCreate = false
    @State private var namingPlaylist = false
    @State private var newPlaylistName = ""
    @State private var searchFocus = 0
    @Namespace private var playerZoom   // the player grows out of the mini player

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                page(.home) { HomeView(openSearch: { tab = .search }) }
                page(.search) { SearchView(focusRequest: searchFocus) }
                page(.library) { LibraryHomeView(openSearch: { tab = .search }, newPlaylist: askPlaylistName) }
            }
            if requestsOpen {
                // A touch beside the requests closes them, and does nothing else.
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .gesture(DragGesture(minimumDistance: 0).onEnded { _ in requestsOpen = false })
                    .accessibilityHidden(true)   // VoiceOver has the panel's Hide button
            }
            FloatingDock(tab: $tab, showPlayer: $showPlayer, requestsOpen: $requestsOpen, onCreate: { showCreate = true },
                         onReselect: { stacks.popToRoot($0) })
                .environment(\.zoomNamespace, playerZoom)
        }
        .background(Color.bg.ignoresSafeArea())
        .sheet(isPresented: $showCreate) {
            CreateSheet(
                playlist: {
                    showCreate = false
                    askPlaylistName()
                },
                album: {
                    // The search tab's first page, its field focused; other tabs keep their pages.
                    showCreate = false
                    tab = .search
                    stacks.popToRoot(.search)
                    searchFocus += 1
                })
        }
        .alert("Add to TG Library", isPresented: Binding(get: { requests.sendError != nil }, set: { if !$0 { requests.sendError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(requests.sendError ?? "")
        }
        .alert("New Playlist", isPresented: $namingPlaylist) {
            TextField("Name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                guard let id = library.createPlaylist(newPlaylistName) else {
                    return ToastCenter.shared.show(.failed, String(localized: "The playlist could not be saved."), newPlaylistName)
                }
                // Opens over the page it was made from, in this tab, its song picker up (see DockSpace).
                PlaylistOpener.shared.request = .init(tab: tab, id: id)
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .fullScreenCover(isPresented: $showPlayer) {
            NowPlayingView().zoomPage(from: playerZoom, hasBar: false)
        }
        .sheet(item: $links.target) { SongLinkView(link: $0) }
        .alert("Download failed", isPresented: Binding(
            get: { library.downloadError != nil },
            set: { if !$0 { library.downloadError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.downloadError ?? "")
        }
    }

    private func askPlaylistName() {
        newPlaylistName = ""
        namingPlaylist = true
    }

    /// Every tab keeps its own navigation history while another tab is showing.
    private func page<Content: View>(_ which: AppTab, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content()
                .background(NavigationFinder { stacks.found($0, for: which) })
        }
        .environment(\.appTab, which)
            .opacity(tab == which ? 1 : 0)
            .allowsHitTesting(tab == which)
            .accessibilityHidden(tab != which)
    }
}

/// Each tab's UIKit navigation controller under its NavigationStack: tapping the tab that already shows takes it
/// back to its first page, as everywhere in iOS. The pages are pushed by plain NavigationLinks, which a path binding
/// can't pop; UIKit's pop is the one the back swipe and the back button's menu use, so SwiftUI follows it.
final class TabStacks {
    private var stacks: [AppTab: () -> UINavigationController?] = [:]
    private static weak var anyStack: UINavigationController?

    /// How far down a navigation bar reaches, also while it's hidden; 0 outside the tabs.
    static var barBottom: CGFloat {
        guard let stack = anyStack, let window = stack.view.window else { return 0 }
        return window.safeAreaInsets.top + stack.navigationBar.frame.height
    }

    /// Weak: the stack holds the finder that holds this.
    func found(_ navigation: UINavigationController, for tab: AppTab) {
        stacks[tab] = { [weak navigation] in navigation }
        Self.anyStack = navigation
    }

    func popToRoot(_ tab: AppTab) {
        stacks[tab]?()?.popToRootViewController(animated: true)
    }
}

/// Hands over the navigation controller of the stack it sits in, once it is in one.
struct NavigationFinder: UIViewControllerRepresentable {
    var found: (UINavigationController) -> Void

    final class Finder: UIViewController {
        var found: ((UINavigationController) -> Void)?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            report()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            report()
        }

        private func report() {
            if let navigationController { found?(navigationController) }
        }
    }

    func makeUIViewController(context: Context) -> Finder {
        let finder = Finder()
        finder.found = found
        finder.view.isUserInteractionEnabled = false
        return finder
    }

    func updateUIViewController(_ finder: Finder, context: Context) {}
}

/// "Create" in the tab bar: a playlist of your songs, or an album from the catalog for your server to fetch.
struct CreateSheet: View {
    var playlist: () -> Void
    var album: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row("Playlist", "Gather songs from your library", icon: "music.note.list", action: playlist)
            row("Album from the Catalog", "Find an album and your server adds it to your library", icon: "square.and.arrow.down", action: album)
        }
        .padding(.horizontal, 16)
        .padding(.top, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.bg2.ignoresSafeArea())
        .presentationDetents([.height(200)])
        .presentationDragIndicator(.visible)
    }

    private func row(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 21))
                    .foregroundColor(.fg)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color.fill))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).appFont(17, .semibold).foregroundColor(.fg)
                    Text(subtitle).appFont(13).foregroundColor(.fg2)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
