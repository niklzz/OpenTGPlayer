import SwiftUI

/// "Where's your music?" (v2 prototype): pick the Telegram group with topics that holds it — a topic per artist.
/// The OpenTGPlayer helper creates it; the one named OpenTGPlayer is picked when nothing is yet. On first launch the
/// library is read right away and opens when it's done.
struct StoragePickerView: View {
    var onDone: (() -> Void)? = nil

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var forums: [TGChat] = []
    @State private var selected: Int64?
    @State private var loading = true
    @State private var confirmSwitch = false
    @State private var reading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Where's your music?").font(.system(size: 30, weight: .bold)).foregroundColor(.fg)
            Text("Your music lives in a Telegram group with topics: topics become artists and playlists. Nothing is sent or changed in Telegram.")
                .font(.system(size: 16)).foregroundColor(.fg2).padding(.top, 8).fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(spacing: 0) {
                    if loading {
                        HStack(spacing: 10) { ProgressView(); Text("Looking for groups with topics…").foregroundColor(.fg2) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    }
                    ForEach(Array(forums.enumerated()), id: \.element.id) { offset, chat in
                        Button { selected = chat.id } label: {
                            HStack(spacing: 12) {
                                ChatAvatar(title: chat.title, kind: chat.kind)
                                Text(chat.title).font(.system(size: 17)).foregroundColor(.fg).lineLimit(1)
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
                    if !loading && forums.isEmpty {
                        Text("No groups with topics yet. The OpenTGPlayer helper creates one for you.")
                            .font(.system(size: 15)).foregroundColor(.fg2).padding(16)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.bg2))
                .padding(.top, 28)
            }

            if reading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(library.syncStatus.isEmpty ? String(localized: "Reading topics…") : library.syncStatus)
                        .font(.system(size: 13)).foregroundColor(.fg2).lineLimit(1)
                }
                .padding(.bottom, 14)
            }
            Button {
                let current = library.storage?.id
                if current != nil, current != selected { confirmSwitch = true } else { save() }
            } label: {
                Text(onDone == nil ? "Save" : "Open Library")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(selected == nil ? .fg3 : .accentInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected == nil ? Color.fill : Color.accent))
            }
            .buttonStyle(.plain)
            .disabled(loading || selected == nil || reading)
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
        .task {
            forums = await TGApi.loadForums()
            selected = library.storage?.id
                ?? forums.first(where: { $0.title.localizedCaseInsensitiveContains("OpenTGPlayer") })?.id
                ?? (forums.count == 1 ? forums.first?.id : nil)
            loading = false
        }
    }

    private func save() {
        guard let chat = forums.first(where: { $0.id == selected }) else { return }
        library.setStorage(chat)
        guard let onDone else {
            library.syncAll()
            return dismiss()
        }
        // First launch: open the library once it has been read, so it isn't empty.
        reading = true
        Task {
            await library.syncAndWait()
            onDone()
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
                Text(initial).font(.system(size: 17, weight: .semibold)).foregroundColor(.white)
            }
        }
        .frame(width: 40, height: 40)
    }
}
