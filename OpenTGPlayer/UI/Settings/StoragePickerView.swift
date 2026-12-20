import SwiftUI

/// "Where's your music?" (v2 prototype): pick the Telegram group with topics that holds it — a topic per artist.
/// The OpenTGPlayer helper creates it; the one named OpenTGPlayer is suggested when nothing is chosen yet. A failed
/// list request is shown as such (with Retry), never as "no groups"; the lone unrelated group is never picked for you.
/// On first launch the library is read right away and opens when it's done — a failed or timed-out read keeps this
/// screen with Retry instead of opening an empty library.
struct StoragePickerView: View {
    var onDone: (() -> Void)? = nil
    var loadForums: () async throws -> [TGChat] = TGApi.loadForums

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var forums: [TGChat] = []
    @State private var selected: Int64?
    @State private var loading = true
    @State private var loadError: String?
    @State private var confirmSwitch = false
    @State private var reading = false
    @State private var syncError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Where's your music?").appFont(30, .bold).foregroundColor(.fg)
            Text("Choose a Telegram group with topics: topics become artists and playlists. We read its music into your library. Requests and album likes are sent to this group; removing music asks for your confirmation first.")
                .appFont(16).foregroundColor(.fg2).padding(.top, 8).fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 0) {
                    if loading {
                        HStack(spacing: 10) { ProgressView(); Text("Looking for groups with topics…").foregroundColor(.fg2) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    } else if let loadError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Telegram didn't answer").appFont(17, .semibold).foregroundColor(.fg)
                            Text(loadError).appFont(15).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
                            Text("Check the connection and try again.").appFont(13).foregroundColor(.fg2)
                            Button { Task { await load() } } label: {
                                Text("Retry")
                                    .appFont(15, .semibold)
                                    .foregroundColor(.fg)
                                    .padding(.horizontal, 16)
                                    .frame(height: 36)
                                    .background(Capsule().fill(Color.fill))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    } else if forums.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No groups with topics found").appFont(17, .semibold).foregroundColor(.fg)
                            Text("Connect OpenTGPlayer Helper, then refresh the group list.")
                                .appFont(15).foregroundColor(.fg2).fixedSize(horizontal: false, vertical: true)
                            Button { Task { await load() } } label: {
                                Text("Refresh List")
                                    .appFont(15, .semibold)
                                    .foregroundColor(.fg)
                                    .padding(.horizontal, 16)
                                    .frame(height: 36)
                                    .background(Capsule().fill(Color.fill))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }
                    ForEach(Array(forums.enumerated()), id: \.element.id) { offset, chat in
                        Button { selected = chat.id } label: {
                            HStack(spacing: 12) {
                                ChatAvatar(title: chat.title, kind: chat.kind)
                                Text(chat.title).appFont(17).foregroundColor(.fg).lineLimit(1)
                                Spacer()
                                ZStack {
                                    Circle().stroke(selected == chat.id ? Color.clear : Color.fg3, lineWidth: 2)
                                    if selected == chat.id {
                                        Circle().fill(Color.accent)
                                        Image(systemName: "checkmark").font(.system(size: 12, weight: .heavy)).foregroundColor(.accentInk)
                                    }
                                }
                                .frame(width: 22, height: 22)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .overlay(alignment: .bottom) {
                                if offset < forums.count - 1 { Rectangle().fill(Color.hairline).frame(height: 0.5).padding(.leading, 68) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bg2))
                .padding(.top, 28)
            }

            if reading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(library.syncStatus.isEmpty ? String(localized: "Reading topics…") : library.syncStatus)
                        .appFont(13).foregroundColor(.fg2).lineLimit(1)
                }
                .padding(.bottom, 14)
            }
            if let syncError {
                Text(syncError).appFont(14).foregroundColor(.red).padding(.bottom, 10)
            }
            Button {
                let current = library.storage?.id
                if current != nil, current != selected { confirmSwitch = true } else { save() }
            } label: {
                Text(buttonTitle)
                    .appFont(17, .semibold)
                    .foregroundColor(selected == nil || reading ? .fg3 : .accentInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected == nil || reading ? Color.fill : Color.accent))
            }
            .buttonStyle(.plain)
            .disabled(loading || selected == nil || reading)
            if onDone != nil {
                Button("Listen to Samples for Now") { onDone?() }
                    .appFont(14)
                    .foregroundColor(.fg2)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                    .disabled(reading)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 20)
        .background(Color.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Switch the storage?", isPresented: $confirmSwitch, titleVisibility: .visible) {
            Button("Switch", role: .destructive) { save() }
        } message: {
            Text("Songs of the current storage leave your library and playlists; downloads of them are removed.")
        }
        .task { await load() }
    }

    private var buttonTitle: String {
        if syncError != nil { return String(localized: "Retry") }
        return onDone == nil ? String(localized: "Save") : String(localized: "Open Library")
    }

    /// Asks Telegram for the groups with topics. An error goes into `loadError`; an empty answer into `forums`.
    private func load() async {
        loading = true
        loadError = nil
        do {
            let found = try await loadForums()
            forums = found
            if let current = library.storage?.id, found.contains(where: { $0.id == current }) {
                selected = current
            } else if let selected, found.contains(where: { $0.id == selected }) {
                // Keep the pick the user just made.
            } else {
                let named = found.filter { $0.title.localizedCaseInsensitiveContains("OpenTGPlayer") }
                selected = named.count == 1 ? named[0].id : nil
            }
        } catch {
            forums = []
            loadError = Self.message(for: error)
        }
        loading = false
    }

    private static func message(for error: Error) -> String {
        if let td = error as? TDError, td.code == 408 {
            return String(localized: "Telegram didn't answer in time.")
        }
        return TelegramService.friendly(error)
    }

    private func save() {
        guard let chat = forums.first(where: { $0.id == selected }) else { return }
        library.setStorage(chat)
        guard let onDone else {
            library.syncAll()
            return dismiss()
        }
        // First launch: open the library only after it has been read; a failure keeps this screen for Retry.
        reading = true
        syncError = nil
        Task {
            let outcome = await library.syncAndWait()
            reading = false
            switch outcome {
            case .success:
                onDone()
            case .failure(let message):
                syncError = message
            case .timeout:
                syncError = String(localized: "The library took too long to load. Check the connection and try again.")
            }
        }
    }
}

struct ChatAvatar: View {
    let title: String
    let kind: String

    var body: some View {
        let initial = title.first.map { String($0).uppercased() } ?? "?"
        ZStack {
            Circle().fill(kind == "Saved Messages" ? Color.blue : Color.accent.opacity(0.75))
            if kind == "Saved Messages" {
                Image(systemName: "bookmark.fill").foregroundColor(.white)
            } else {
                Text(initial).appFont(17, .semibold).foregroundColor(.white)
            }
        }
        .frame(width: 40, height: 40)
    }
}
