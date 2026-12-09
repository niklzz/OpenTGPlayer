import Foundation

/// Requests the app sent to the user's own server: a text message "#tmrequest …" in the storage's
/// "📥 Заказы" topic, with catalog ids only (docs/catalog-search.md). Their status is the server's
/// reaction on that message: 👀 working, 👍 done, 👎 failed.
@MainActor
final class RequestStore: ObservableObject {
    static let shared = RequestStore()

    enum Status: String {
        case sending, queued, working, done, failed
        var isOpen: Bool { self == .sending || self == .queued || self == .working }
    }

    struct Request: Identifiable, Hashable {
        var id: Int64              // message id (TDLib's temporary one until the send succeeds)
        let itunesAlbum: Int64
        let itunesTrack: Int64?    // nil: the whole album
        let title: String
        let subtitle: String
        var status: Status
        let createdAt: Double
        var artwork: String? = nil
        var total = 0              // the album's length in the catalog, 0 for a song or when unknown
    }

    @Published private(set) var requests: [Request] = []
    @Published var sendError: String?

    private let db: SQLiteDB
    private var polling: Task<Void, Never>?

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        db = SQLiteDB(path: support.appendingPathComponent("requests.sqlite").path)
        db.exec("""
        CREATE TABLE IF NOT EXISTS requests(message_id INTEGER PRIMARY KEY, itunes_album INTEGER, itunes_track INTEGER,
            title TEXT, subtitle TEXT, status TEXT, created_at REAL);
        """)
        db.exec("ALTER TABLE requests ADD COLUMN artwork TEXT")   // fails once it's there: expected
        db.exec("ALTER TABLE requests ADD COLUMN total INTEGER DEFAULT 0")
        reload()
        startPolling()
    }

    private func reload() {
        var loaded: [Request] = []
        db.query("SELECT message_id, itunes_album, itunes_track, title, subtitle, status, created_at, artwork, total FROM requests ORDER BY created_at DESC") { row in
            loaded.append(Request(id: row.int64(0), itunesAlbum: row.int64(1), itunesTrack: row.isNull(2) ? nil : row.int64(2),
                                  title: row.string(3) ?? "", subtitle: row.string(4) ?? "",
                                  status: Status(rawValue: row.string(5) ?? "") ?? .queued, createdAt: row.double(6),
                                  artwork: row.string(7), total: row.int(8)))
        }
        requests = loaded
    }

    // MARK: Asking

    /// The newest request for this album (whole) or this track, if any.
    func latest(album: Int64, track: Int64? = nil) -> Request? {
        requests.first { $0.itunesAlbum == album && (track == nil ? $0.itunesTrack == nil : $0.itunesTrack == track) }
    }

    var hasServer: Bool { LibraryStore.shared.serverTopics.orders != 0 }

    func request(album: Catalog.Album) {
        let text = "#tmrequest\nalbum: \(album.artist) — \(album.title)\(album.year.map { " (\($0))" } ?? "")\nitunes: \(album.id)"
        send(text, album: album.id, track: nil, title: album.title, subtitle: album.artist, artwork: album.artwork, total: album.count)
    }

    func request(track: Catalog.Track) {
        var albumLine = track.album + (track.year.map { " (\($0))" } ?? "")
        if let sequence = track.sequence ?? (track.disc == 1 ? track.number : nil) { albumLine += " · №\(sequence)" }
        let text = "#tmrequest\ntrack: \(track.artist) — \(track.title)\nalbum: \(albumLine)\nitunes: \(track.albumId)/\(track.id)"
        send(text, album: track.albumId, track: track.id, title: track.title, subtitle: track.artist, artwork: track.artwork)
    }

    /// An album liked (or unliked) in the app: the server puts the like into your services (Yandex, YouTube Music…).
    func sendLike(artist: String, album: String, year: Int?, itunes: Int64?, like: Bool) {
        let topics = LibraryStore.shared.serverTopics
        guard topics.orders != 0, !artist.isEmpty else { return }   // no server yet: the like stays in the app
        let text = "\(like ? "#tmlike" : "#tmunlike")\nalbum: \(artist) — \(album)\(year.map { " (\($0))" } ?? "")"
            + (itunes.map { "\nitunes: \($0)" } ?? "")
        Task { _ = try? await TGApi.sendText(text, chatId: topics.chat, topicId: topics.orders) }
    }

    /// Asks the server to try a failed request again: the "повтор" reply it understands.
    func retry(_ request: Request) {
        let topics = LibraryStore.shared.serverTopics
        Task {
            do {
                _ = try await TGApi.sendText("повтор", chatId: topics.chat, topicId: topics.orders, replyTo: request.id)
                update(request.id, status: .queued)
            } catch {
                sendError = TelegramService.friendly(error)
                Log.warn("request", "send failed: \(error)")
            }
        }
    }

    private func send(_ text: String, album: Int64, track: Int64?, title: String, subtitle: String, artwork: String?, total: Int = 0) {
        let topics = LibraryStore.shared.serverTopics
        guard topics.orders != 0 else {
            sendError = "Your storage has no server yet. Set up OpenTGPlayer Helper, then sync."
            return
        }
        Task {
            do {
                let message = try await TGApi.sendText(text, chatId: topics.chat, topicId: topics.orders)
                db.run("INSERT OR REPLACE INTO requests(message_id, itunes_album, itunes_track, title, subtitle, status, created_at, artwork, total) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                       [message.int64("id"), album, track, title, subtitle, Status.sending.rawValue, Date().timeIntervalSince1970, artwork, total])
                reload()
                startPolling()
                ToastCenter.shared.show(.sent, String(localized: "Request sent"),
                                        String(localized: "“\(title)” will be in your library in a few minutes"))
            } catch {
                sendError = "Couldn't send the request: \(TelegramService.friendly(error))"
                Log.warn("request", "\(title) failed: \(error)")
            }
        }
    }

    /// TDLib gives a sent message its real id once the server has it.
    func sendSucceeded(old: Int64, new: Int64) {
        guard requests.contains(where: { $0.id == old }) else { return }
        db.run("UPDATE requests SET message_id = ?, status = ? WHERE message_id = ?", [new, Status.queued.rawValue, old])
        reload()
    }

    private func update(_ id: Int64, status: Status) {
        db.run("UPDATE requests SET status = ? WHERE message_id = ?", [status.rawValue, id])
        reload()
    }

    /// What the requests list under the mini player shows: open ones, and finished ones from the last three days.
    var recent: [Request] {
        let since = Date().timeIntervalSince1970 - 3 * 86400
        return requests.filter { $0.status.isOpen || $0.createdAt > since }.prefix(12).map { $0 }
    }

    // MARK: Following the server

    /// While any request is open, its message is read every few seconds; a finished one syncs the library.
    func startPolling() {
        guard polling == nil, requests.contains(where: { $0.status.isOpen }) else { return }
        polling = Task {
            var rounds = 0
            while !Task.isCancelled, requests.contains(where: { $0.status.isOpen }) {
                await refresh()
                // While the server uploads, read the library every half minute so the album's progress shows.
                rounds += 1
                if rounds % 5 == 0, requests.contains(where: { $0.status == .working }) { LibraryStore.shared.scheduleSync(after: 0, because: "a request is uploading") }
                try? await Task.sleep(nanoseconds: 6_000_000_000)
            }
            polling = nil
        }
    }

    func refresh() async {
        let chat = LibraryStore.shared.serverTopics.chat
        guard chat != 0, TelegramService.shared.isReady else { return }
        var finished = false
        for request in requests where request.status == .queued || request.status == .working {
            guard let status = await TGApi.requestStatus(chatId: chat, messageId: request.id), status != request.status else { continue }
            update(request.id, status: status)
            if status == .done {
                finished = true
                ToastCenter.shared.show(.done, String(localized: "Added to your library"), "“\(request.title)” · \(request.subtitle)")
            } else if status == .failed {
                ToastCenter.shared.show(.failed, String(localized: "Couldn't download"), "“\(request.title)” · \(request.subtitle)",
                                        action: String(localized: "Retry")) { [weak self] in self?.retry(request) }
            }
        }
        if finished {
            // Telegram's search, which the library reads the forum through, takes a few minutes to see new messages:
            // read again until it does. ponytail: fixed delays; reading the newest history directly would be exact.
            LibraryStore.shared.syncAll()
            Task {
                for delay in [30, 90, 180] as [UInt64] {
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    LibraryStore.shared.scheduleSync(after: 0, because: "a finished request, \(delay) s on")
                }
            }
        }
    }
}

extension TGApi {
    /// Sends plain text into a forum topic (optionally as a reply); returns the message TDLib queued.
    static func sendText(_ text: String, chatId: Int64, topicId: Int64, replyTo: Int64 = 0) async throws -> TDObject {
        var request: TDObject = [
            "@type": "sendMessage", "chat_id": chatId,
            "topic_id": ["@type": "messageTopicForum", "forum_topic_id": topicId],
            "input_message_content": ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text]]
        ]
        if replyTo != 0 { request["reply_to"] = ["@type": "inputMessageReplyToMessage", "message_id": replyTo] }
        return try await send(request)
    }

    /// The server's answer on a request message, from its reaction.
    static func requestStatus(chatId: Int64, messageId: Int64) async -> RequestStore.Status? {
        guard let message = try? await send(["@type": "getMessage", "chat_id": chatId, "message_id": messageId]) else { return nil }
        let emojis = message.object("interaction_info")?.object("reactions")?.objects("reactions")
            .compactMap { $0.object("type")?.string("emoji") } ?? []
        if emojis.contains("👍") { return .done }
        if emojis.contains("👎") { return .failed }
        if emojis.contains("👀") { return .working }
        return .queued
    }

    /// The server's heartbeat "#tmheartbeat <unix time> v<version> queue=<n>" in the service topic.
    static func heartbeat(chatId: Int64) async -> (time: Date, version: String, queue: Int)? {
        let messages = (try? await tagged("#tmheartbeat", chatId: chatId)) ?? []
        guard let text = messages.map(caption(of:)).first else { return nil }
        let parts = text.split(separator: " ")
        guard parts.count >= 2, let seconds = Double(parts[1]) else { return nil }
        let version = parts.first { $0.hasPrefix("v") }.map(String.init) ?? ""
        let queue = parts.first { $0.hasPrefix("queue=") }.flatMap { Int($0.dropFirst(6)) } ?? 0
        return (Date(timeIntervalSince1970: seconds), version, queue)
    }
}
