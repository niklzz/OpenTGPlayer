import SwiftUI

/// Your server (OpenTGPlayer Helper): whether it's answering, and the requests the app sent it.
struct ServerView: View {
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var requests = RequestStore.shared
    @State private var beat: (time: Date, version: String, queue: Int)?
    @State private var checked = false

    var body: some View {
        let topics = library.serverTopics
        List {
            Section {
                if topics.orders == 0 {
                    Label("Not connected", systemImage: "bolt.horizontal.circle").foregroundColor(.secondaryText)
                } else if let beat {
                    let online = Date().timeIntervalSince(beat.time) < 15 * 60
                    Label(online ? "Online" : "Not answering since \(beat.time.formatted(date: .abbreviated, time: .shortened))",
                          systemImage: online ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundColor(online ? .green : .orange)
                    HStack { Text("Waiting"); Spacer(); Text("\(beat.queue)").foregroundColor(.secondaryText) }
                    if !beat.version.isEmpty {
                        HStack { Text("Version"); Spacer(); Text(beat.version).foregroundColor(.secondaryText) }
                    }
                } else if checked {
                    Label("No heartbeat yet", systemImage: "questionmark.circle").foregroundColor(.secondaryText)
                } else {
                    ProgressView()
                }
            } header: {
                Text("Server")
            } footer: {
                Text(topics.orders == 0
                     ? "Requests need OpenTGPlayer Helper, a small open-source server you run yourself. It keeps your storage and fills it with what you ask for."
                     : "Requests go to your storage as a message; your server answers and the music appears in your library.")
            }

            Section {
                if requests.requests.isEmpty {
                    Text("Nothing added yet. Find something in Search and tap ⊕ to add it to your TG Library.").foregroundColor(.secondaryText)
                }
                ForEach(requests.requests.prefix(50)) { request in
                    HStack(spacing: 12) {
                        Image(systemName: icon(request.status)).foregroundColor(color(request.status)).frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(request.title).lineLimit(1)
                            Text(request.subtitle).font(.system(size: 13)).foregroundColor(.secondaryText).lineLimit(1)
                        }
                        Spacer()
                        if request.status == .failed {
                            Button("Retry") { requests.retry(request) }.buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                Text("Requests")
            }
        }
        .darkList()
        .navigationTitle("Server")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        let chat = library.serverTopics.chat
        if chat != 0 { beat = await TGApi.heartbeat(chatId: chat) }
        checked = true
        await requests.refresh()
    }

    private func icon(_ status: RequestStore.Status) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle"
        case .working: return "arrow.triangle.2.circlepath"
        default: return "clock"
        }
    }

    private func color(_ status: RequestStore.Status) -> Color {
        switch status {
        case .done: return .green
        case .failed: return .orange
        default: return .secondaryText
        }
    }
}
