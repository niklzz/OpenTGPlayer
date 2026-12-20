import SwiftUI

/// "Account" (v2 prototype), a sheet from the avatar: the Telegram account and its music group, the phone's cache,
/// the server, then playback and privacy settings.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var telegram: TelegramService
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("streamWhileDownloading") private var streaming = true
    @AppStorage(MetadataPrivacy.lyricsKey) private var onlineLyrics = true
    @State private var confirmLogOut = false
    @State private var confirmClearDownloads = false
    @State private var confirmClearHistory = false
    @State private var downloadsSize: Int64 = 0

    var body: some View {
        Form {
            Section {
                if telegram.isReady {
                    HStack(spacing: 12) {
                        AccountBadge(size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(telegram.accountName.isEmpty ? "Telegram" : telegram.accountName)
                                .font(.headline)
                            Text(telegram.connection.isEmpty ? telegram.accountPhone : telegram.connection)
                                .font(.subheadline)
                                .foregroundColor(.secondaryText)
                        }
                    }
                    .padding(.vertical, 4)
                    if !telegram.accountPhone.isEmpty {
                        HStack { Text("Number"); Spacer(); Text(telegram.accountPhone).foregroundColor(.secondaryText) }
                    }
                    NavigationLink {
                        StoragePickerView()
                    } label: {
                        HStack {
                            Text("Music Group")
                            Spacer()
                            Text(library.storage?.title ?? String(localized: "Not chosen")).foregroundColor(.secondaryText)
                        }
                    }
                    HStack { Text("Cache on iPhone"); Spacer(); Text(Format.bytes(downloadsSize)).foregroundColor(.secondaryText) }
                    NavigationLink {
                        ServerView()
                    } label: {
                        Text("Server")
                    }
                    Button {
                        library.syncAll()
                    } label: {
                        HStack {
                            Text("Sync Now")
                            Spacer()
                            if library.isSyncing { ProgressView() }
                        }
                    }
                    .disabled(library.isSyncing || library.storage == nil)
                } else {
                    NavigationLink {
                        LoginView()
                    } label: {
                        Label("Sign In to Telegram", systemImage: "paperplane.fill")
                    }
                }
            } header: {
                Text("Telegram")
            } footer: {
                if !library.syncStatus.isEmpty { Text(library.syncStatus) }
            }

            if !library.hiddenItems.isEmpty {
                Section {
                    ForEach(library.hiddenItems) { item in
                        HStack {
                            Image(systemName: item.kind == "artist" ? "music.mic" : "square.stack").foregroundColor(.secondaryText)
                            Text(item.title).lineLimit(1)
                            Spacer()
                            Button("Show") { library.unhide(item) }.foregroundColor(.accent)
                        }
                    }
                } header: {
                    Text("Hidden")
                } footer: {
                    Text("Hidden on this iPhone only; they're still in Telegram.")
                }
            }

            Section {
                Toggle("Play While Downloading", isOn: $streaming)
            } header: {
                Text("Playback")
            } footer: {
                Text("Songs start playing before they finish downloading from Telegram. FLAC files always download first.")
            }

            Section {
                Button("Remove All Downloads", role: .destructive) { confirmClearDownloads = true }
                    .disabled(downloadsSize == 0)
            } header: {
                Text("Library")
            }

            Section {
                Toggle("Online Lyrics", isOn: $onlineLyrics)
                Button("Clear History", role: .destructive) { confirmClearHistory = true }
                    .confirmationDialog("Clear listening history and recent searches?", isPresented: $confirmClearHistory,
                                        titleVisibility: .visible) {
                        Button("Clear History", role: .destructive) {
                            library.clearListeningHistory()
                            SearchHistory.save([], storage: library.storage?.id)
                        }
                    } message: {
                        Text("Continue Listening and You Play Often start over. Your music stays.")
                    }
            } header: {
                Text("Privacy")
            } footer: {
                Text("Lyrics searches send song information to LRCLIB when you open lyrics. What you listened to and searched for stays on this iPhone, apart for each music group.")
            }

            if telegram.isReady {
                Section {
                    Button("Log Out of Telegram", role: .destructive) { confirmLogOut = true }
                }
            }

            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                        .foregroundColor(.secondaryText)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.bg)
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
        }
        .onAppear { downloadsSize = library.downloadsSize() }
        .onChange(of: library.downloading) { _ in downloadsSize = library.downloadsSize() }
        .confirmationDialog("Log out of Telegram?", isPresented: $confirmLogOut, titleVisibility: .visible) {
            Button("Log Out", role: .destructive) { telegram.logOut() }
        } message: {
            Text("Your library, playlists and downloads stay on this phone.")
        }
        .confirmationDialog("Remove all downloaded songs?", isPresented: $confirmClearDownloads, titleVisibility: .visible) {
            Button("Remove Downloads", role: .destructive) {
                library.removeAllDownloads()
                downloadsSize = library.downloadsSize()
            }
        } message: {
            Text("The songs stay in your library and play from Telegram.")
        }
    }
}
