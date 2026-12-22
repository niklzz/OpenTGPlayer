import Foundation

/// Requests the app sent to the user's own server: a text message "#tmrequest …" in the storage's
/// "📥 Заказы" topic, with catalog ids only (docs/catalog-search.md). Their status is the server's
/// reaction on that message: 👀 working, 👍 done, 👎 failed.
@MainActor
final class RequestStore: ObservableObject {
    #if DEBUG
    static let shared = Fixtures.uiScenario == nil ? RequestStore() : Fixtures.requests()
    #else
    static let shared = RequestStore()
    #endif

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

        /// The button after a failure: an album gets what is missing, a song is simply asked for again. No number:
        /// the songs that did come may not be in the library yet.
        var retryTitle: String { itunesTrack == nil ? String(localized: "Get Missing") : String(localized: "Retry") }
    }

    @Published private(set) var requests: [Request] = []
    @Published var sendError: String?
    /// Keys of requests being looked up or sent right now, before their row exists in `requests`.
    @Published private(set) var sending: Set<String> = []

    private let db: SQLiteDB
    private var polling: Task<Void, Never>?

    private let library: LibraryStore
    private let lookup: @MainActor (Int64) async throws -> Catalog.Album
    private let resolve: @MainActor (String, String) async -> Catalog.Album?
    private let submit: @MainActor (String, Int64, Int64) async throws -> Int64
    private let live: Bool

    private convenience init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.init(library: .shared, path: support.appendingPathComponent("requests.sqlite").path,
                  lookup: { try await Catalog.album($0).0 }, resolve: Catalog.itunesAlbum,
                  submit: { try await TGApi.sendText($0, chatId: $1, topicId: $2).int64("id") })
    }

    /// Without a persistent path, keep requests in memory and never poll Telegram.
    init(library: LibraryStore, path: String? = nil,
         lookup: @escaping @MainActor (Int64) async throws -> Catalog.Album,
         resolve: @escaping @MainActor (String, String) async -> Catalog.Album?,
         submit: @escaping @MainActor (String, Int64, Int64) async throws -> Int64) {
        self.library = library
        self.lookup = lookup
        self.resolve = resolve
        self.submit = submit
        live = path != nil
        db = SQLiteDB(path: path ?? ":memory:")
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

    private static func key(album: Int64, track: Int64?) -> String {
        track.map { "t\(album)/\($0)" } ?? "a\(album)"
    }

    private static func lookupKey(title: String, artist: String) -> String {
        "d:\(CatalogMatch.key(title))|\(CatalogMatch.key(artist))"
    }

    /// True while a request for the whole album (or, with `track`, for this track too) is being prepared or sent.
    func isSending(album: Int64, track: Int64? = nil) -> Bool {
        if sending.contains(Self.key(album: album, track: nil)) { return true }
        if let track, sending.contains(Self.key(album: album, track: track)) { return true }
        return false
    }

    /// True while an album found by name (Deezer, no iTunes id yet) is being resolved and sent.
    func isLookingUp(title: String, artist: String) -> Bool {
        sending.contains(Self.lookupKey(title: title, artist: artist))
    }

    /// True while a request for this album (whole, or any track of it) is being sent or is open on the server.
    /// Hiding or deleting that album has to wait: the server may still be writing its tracks.
    func isActive(album: Int64?) -> Bool {
        guard let album else { return false }
        if sending.contains(Self.key(album: album, track: nil)) { return true }
        if sending.contains(where: { $0.hasPrefix("t\(album)/") }) { return true }
        return requests.contains { $0.status.isOpen && $0.itunesAlbum == album }
    }

    /// The same for anything by this artist: their topic can't go while the server may still be writing into it.
    func isActive(artist name: String) -> Bool {
        let key = CatalogMatch.key(name)
        return sending.contains { $0.hasSuffix("|\(key)") } || requests.contains { $0.status.isOpen && CatalogMatch.key($0.subtitle) == key }
    }

    /// An open request for the same thing — or, for a track, an open whole-album request that covers it.
    private func hasOpen(album: Int64, track: Int64?) -> Bool {
        requests.contains {
            $0.status.isOpen && $0.itunesAlbum == album
                && ($0.itunesTrack == track || (track != nil && $0.itunesTrack == nil))
        }
    }

    /// What the UI shows for an album/track: being looked up or sent, else the newest request's status.
    func status(album: Int64, track: Int64? = nil) -> Status? {
        if isSending(album: album, track: track) { return .sending }
        return latest(album: album, track: track)?.status
    }

    var hasServer: Bool { library.serverTopics.orders != 0 }

    func request(album: Catalog.Album) {
        send(albumText(album), album: album.id, track: nil, title: album.title, subtitle: album.artist,
             artwork: album.artwork, total: album.count)
    }

    func request(track: Catalog.Track) {
        var albumLine = track.album + (track.year.map { " (\($0))" } ?? "")
        if let sequence = track.sequence ?? (track.disc == 1 ? track.number : nil) { albumLine += " · №\(sequence)" }
        let text = "#tmrequest\ntrack: \(track.artist) — \(track.title)\nalbum: \(albumLine)\nitunes: \(track.albumId)/\(track.id)"
        send(text, album: track.albumId, track: track.id, title: track.title, subtitle: track.artist, artwork: track.artwork)
    }

    /// Orders the whole album by its iTunes id ("The Whole Album" in search and the catalog). Returns false when
    /// iTunes doesn't give the album: nothing is ordered as a song then. While the lookup and send run, repeat taps
    /// are ignored; an open request for the same album is not sent again.
    @discardableResult
    func requestAlbum(itunesId: Int64) async -> Bool {
        guard let key = begin(album: itunesId, track: nil) else { return true }
        guard let album = try? await lookup(itunesId) else {
            sending.remove(key)
            return false
        }
        await sendStarted(key: key, text: albumText(album), album: album.id, track: nil, title: album.title,
                          subtitle: album.artist, artwork: album.artwork, total: album.count)
        return true
    }

    /// The same for an album found by name (Deezer rows and results carry no iTunes ids yet).
    @discardableResult
    func requestAlbum(foundByName title: String, artist: String) async -> Bool {
        guard library.serverTopics.orders != 0 else {
            sendError = "Your storage has no server yet. Set up OpenTGPlayer Helper, then sync."
            return true
        }
        let lookup = Self.lookupKey(title: title, artist: artist)
        guard !sending.contains(lookup) else { return true }
        sending.insert(lookup)
        defer { sending.remove(lookup) }
        guard let album = await resolve(title, artist) else { return false }
        guard let key = begin(album: album.id, track: nil) else { return true }
        await sendStarted(key: key, text: albumText(album), album: album.id, track: nil, title: album.title,
                          subtitle: album.artist, artwork: album.artwork, total: album.count)
        return true
    }

    private func albumText(_ album: Catalog.Album) -> String {
        "#tmrequest\nalbum: \(album.artist) — \(album.title)\(album.year.map { " (\($0))" } ?? "")\nitunes: \(album.id)"
    }

    /// An album liked (or unliked) in the app: the server puts the like into your services (Yandex, YouTube Music…).
    /// Kept until Telegram takes it (LibraryStore.queueCommand): no server yet or no network, it goes out later.
    func sendLike(artist: String, album: String, year: Int?, itunes: Int64?, like: Bool) {
        guard !artist.isEmpty else { return Log.error("like", "album «\(album)»: no artist, its like can't be sent") }
        let text = "\(like ? "#tmlike" : "#tmunlike")\nalbum: \(artist) — \(album)\(year.map { " (\($0))" } ?? "")"
            + (itunes.map { "\nitunes: \($0)" } ?? "")
        library.queueCommand(key: "album:" + (itunes.map(String.init) ?? "\(artist) — \(album)"), text)
    }

    /// Asks the server to try a failed request again: the "повтор" reply it understands.
    func retry(_ request: Request) {
        guard requests.first(where: { $0.id == request.id })?.status == .failed else { return }   // tapped twice
        let topics = library.serverTopics
        retried[request.id] = Date()
        update(request.id, status: .queued)
        Task {
            do {
                _ = try await TGApi.sendText("повтор", chatId: topics.chat, topicId: topics.orders, replyTo: request.id)
                startPolling()
            } catch {
                retried[request.id] = nil
                update(request.id, status: .failed)
                sendError = TelegramService.friendly(error)
                Log.warn("request", "send failed: \(error)")
            }
        }
    }

    /// Requests asked for again, till the server takes the last try's 👎 off (it does on getting "повтор").
    private var retried: [Int64: Date] = [:]

    /// Is a 👎 on the message still the last try's? Not after a minute: the server isn't there, or it failed again.
    static func isOldAnswer(_ status: Status, retriedAt: Date?, now: Date = Date()) -> Bool {
        guard status == .failed, let retriedAt else { return false }
        return now.timeIntervalSince(retriedAt) < 60
    }

    /// Marks a request as on its way and returns its key. Nil: the same one is already open or on its way,
    /// or the storage has no server yet (the error is shown).
    private func begin(album: Int64, track: Int64?) -> String? {
        let topics = library.serverTopics
        guard topics.orders != 0 else {
            sendError = "Your storage has no server yet. Set up OpenTGPlayer Helper, then sync."
            return nil
        }
        guard !isSending(album: album, track: track), !hasOpen(album: album, track: track) else { return nil }
        let key = Self.key(album: album, track: track)
        sending.insert(key)
        return key
    }

    private func send(_ text: String, album: Int64, track: Int64?, title: String, subtitle: String, artwork: String?, total: Int = 0) {
        guard let key = begin(album: album, track: track) else { return }
        Task {
            await self.sendStarted(key: key, text: text, album: album, track: track, title: title, subtitle: subtitle,
                                   artwork: artwork, total: total)
        }
    }

    private func sendStarted(key: String, text: String, album: Int64, track: Int64?, title: String, subtitle: String,
                             artwork: String?, total: Int) async {
        defer { sending.remove(key) }
        let topics = library.serverTopics
        do {
            let messageId = try await submit(text, topics.chat, topics.orders)
            db.run("INSERT OR REPLACE INTO requests(message_id, itunes_album, itunes_track, title, subtitle, status, created_at, artwork, total) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)",
                   [messageId, album, track, title, subtitle, Status.sending.rawValue, Date().timeIntervalSince1970, artwork, total])
            reload()
            guard live else { return }
            startPolling()
            ToastCenter.shared.show(.sent, String(localized: "Request sent"),
                                    String(localized: "“\(title)” will be in your library in a few minutes"))
        } catch {
            sendError = "Couldn't send the request: \(TelegramService.friendly(error))"
            Log.warn("request", "\(title) failed: \(error)")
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
        guard live, polling == nil, requests.contains(where: { $0.status.isOpen }) else { return }
        polling = Task {
            var rounds = 0
            while !Task.isCancelled, requests.contains(where: { $0.status.isOpen }) {
                await refresh()
                // The songs come in by themselves (LibraryStore.songArrived); a read every two minutes is for missed ones.
                rounds += 1
                if rounds % 20 == 0, requests.contains(where: { $0.status == .working }) { library.scheduleSync(after: 0, because: "a request is uploading") }
                try? await Task.sleep(nanoseconds: 6_000_000_000)
            }
            polling = nil
        }
    }

    func refresh() async {
        let chat = library.serverTopics.chat
        guard chat != 0, TelegramService.shared.isReady else { return }
        var finished = false
        for request in requests where request.status == .queued || request.status == .working {
            guard let status = await TGApi.requestStatus(chatId: chat, messageId: request.id),
                  !Self.isOldAnswer(status, retriedAt: retried[request.id]) else { continue }
            retried[request.id] = nil
            guard status != request.status else { continue }
            update(request.id, status: status)
            if status == .done {
                finished = true
                // Ordered from the search, its page never opened: the song list says how many songs make it whole.
                if request.itunesTrack == nil, Catalog.cachedCount(id: request.itunesAlbum) == nil { _ = try? await lookup(request.itunesAlbum) }
                // The server's thumbs-up doesn't mean every track has reached Telegram yet: the library is
                // synced below, and the toast leads to the album, where the actual counts are shown.
                ToastCenter.shared.show(.done, String(localized: "Request finished"), "“\(request.title)” · \(request.subtitle)",
                                        action: String(localized: "Open Album")) {
                    Task { await SongLinks.openAlbum(id: request.itunesAlbum) }
                }
            } else if status == .failed {
                ToastCenter.shared.show(.failed, String(localized: "Couldn't download"), "“\(request.title)” · \(request.subtitle)",
                                        action: request.retryTitle) { [weak self] in self?.retry(request) }
            }
        }
        if finished {
            // Telegram's search, which the library reads the forum through, takes a few minutes to see new messages:
            // read again until it does. ponytail: fixed delays; reading the newest history directly would be exact.
            library.syncAll()
            Task {
                for delay in [30, 90, 180] as [UInt64] {
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    library.scheduleSync(after: 0, because: "a finished request, \(delay) s on")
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
