import Foundation

struct TGChat: Identifiable, Hashable {
    let id: Int64
    let title: String
    let kind: String
}

struct TGAudio {
    let chatId: Int64
    let messageId: Int64
    let title: String
    let artist: String
    let duration: Int
    let fileName: String
    let mime: String
    let size: Int64
    let date: Int
    // Where it sits in a storage forum (0 / nil elsewhere).
    var topicId: Int64 = 0
    var replyTo: Int64 = 0
    var mediaAlbumId: Int64 = 0
    var tmId: String? = nil
    var trackUid: String? = nil
    var thumbRemote: String? = nil   // the cover inside the audio file, as Telegram's thumbnail of it
    var fileUniqueId: String = ""
}

/// A storage-forum topic: an artist, or one of the service topics.
struct TGTopic {
    let id: Int64
    let name: String
}

struct TGAudioPage {
    let items: [TGAudio]
    let rawCount: Int
    let next: Int64
}

/// Telegram requests the library and the player need. Nothing here touches UI state.
enum TGApi {
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "alac", "aiff", "aif", "mp4"]

    #if DEBUG
    /// Tests answer the requests here instead of TDLib (Tests/OpenTGPlayerTests/SyncTests.swift).
    static var fakeAnswer: ((TDObject) throws -> TDObject)?
    #endif

    static func send(_ request: TDObject) async throws -> TDObject {
        #if DEBUG
        if let fakeAnswer {
            let answer = try fakeAnswer(request)
            if answer.tdType == "file" { FileHub.shared.update(answer) }
            return answer
        }
        #endif
        return try await TDClient.shared.send(request)
    }

    // MARK: Account

    /// The signed-in user; `photo` is the file id of the small profile picture, if there is one.
    static func me() async -> (name: String, phone: String, photo: Int?)? {
        guard let user = try? await send(["@type": "getMe"]) else { return nil }
        let name = [user.string("first_name"), user.string("last_name")].filter { !$0.isEmpty }.joined(separator: " ")
        let phone = user.string("phone_number")
        let photo = user.object("profile_photo")?.object("small")?.int("id")
        return (name, phone.isEmpty ? "" : "+" + phone, photo.flatMap { $0 > 0 ? $0 : nil })
    }

    // MARK: Chats

    /// Every chat of the main list. Throws when Telegram can't give the list, so a failed
    /// request can't be mistaken for an account with no chats.
    static func loadChats() async throws -> [TGChat] {
        // getChats only returns chats TDLib already has, so ask it to load the list first.
        for _ in 0..<6 {
            do {
                _ = try await send(["@type": "loadChats", "chat_list": ["@type": "chatListMain"], "limit": 200])
            } catch let error as TDError where error.code == 404 {
                break // everything is loaded
            }
        }
        let result = try await send(["@type": "getChats", "chat_list": ["@type": "chatListMain"], "limit": 1000])
        let myId = (try? await send(["@type": "getMe"]))?.int64("id") ?? 0
        var chats: [TGChat] = []
        for id in result.int64s("chat_ids") {
            let chat = try await send(["@type": "getChat", "chat_id": id])
            guard let type = chat.object("type") else { continue }
            let kind: String
            switch type.tdType {
            case "chatTypeSupergroup": kind = type.bool("is_channel") ? "Channel" : "Group"
            case "chatTypeBasicGroup": kind = "Group"
            case "chatTypePrivate": kind = type.int64("user_id") == myId ? "Saved Messages" : "Chat"
            default: continue
            }
            let title = kind == "Saved Messages" ? "Saved Messages" : chat.string("title")
            chats.append(TGChat(id: id, title: title.isEmpty ? "Untitled" : title, kind: kind))
        }
        return chats
    }

    // MARK: Audio

    static func audioPage(chatId: Int64, from: Int64, documents: Bool, limit: Int = 100) async throws -> TGAudioPage {
        let filter = documents ? "searchMessagesFilterDocument" : "searchMessagesFilterAudio"
        let found = try await send([
            "@type": "searchChatMessages",
            "chat_id": chatId,
            "query": "",
            "from_message_id": from,
            "offset": 0,
            "limit": limit,
            "filter": ["@type": filter]
        ])
        let messages = found.objects("messages")
        let items = messages.compactMap { parseAudio($0, chatId: chatId) }
        return TGAudioPage(items: items, rawCount: messages.count, next: found.int64("next_from_message_id"))
    }

    static func parseAudio(_ message: TDObject, chatId: Int64) -> TGAudio? {
        guard var audio = parsePlainAudio(message, chatId: chatId) else { return nil }
        audio.topicId = topicId(of: message)
        if let reply = message.object("reply_to"), reply.tdType == "messageReplyToMessage",
           reply.int64("chat_id") == 0 || reply.int64("chat_id") == chatId {
            audio.replyTo = reply.int64("message_id")
        }
        audio.mediaAlbumId = message.int64("media_album_id")
        audio.tmId = ForumFormat.albumId(in: caption(of: message))
        audio.trackUid = ForumFormat.trackUid(in: caption(of: message))
        audio.thumbRemote = message.object("content")?.object("audio")?.object("album_cover_thumbnail")?
            .object("file")?.object("remote")?.string("id")
        audio.fileUniqueId = fileOf(message: message)?.object("remote")?.string("unique_id") ?? ""
        return audio
    }

    static func topicId(of message: TDObject) -> Int64 {
        guard let topic = message.object("topic_id"), topic.tdType == "messageTopicForum" else { return 0 }
        return topic.int64("forum_topic_id")
    }

    static func caption(of message: TDObject) -> String {
        guard let content = message.object("content") else { return "" }
        return (content.object("caption") ?? content.object("text"))?.string("text") ?? ""
    }

    private static func parsePlainAudio(_ message: TDObject, chatId: Int64) -> TGAudio? {
        guard let content = message.object("content") else { return nil }
        let messageId = message.int64("id")
        let date = message.int("date")
        switch content.tdType {
        case "messageAudio":
            guard let audio = content.object("audio"), let file = audio.object("audio") else { return nil }
            let fileName = audio.string("file_name")
            let ext = (fileName as NSString).pathExtension.lowercased()
            if ext == "ogg" || ext == "opus" || ext == "wma" { return nil }
            var title = audio.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = (fileName as NSString).deletingPathExtension }
            if title.isEmpty { title = "Untitled" }
            return TGAudio(chatId: chatId, messageId: messageId, title: title,
                           artist: audio.string("performer").trimmingCharacters(in: .whitespacesAndNewlines),
                           duration: audio.int("duration"), fileName: fileName, mime: audio.string("mime_type"),
                           size: max(file.int64("size"), file.int64("expected_size")), date: date)
        case "messageDocument":
            guard let document = content.object("document"), let file = document.object("document") else { return nil }
            let fileName = document.string("file_name")
            let ext = (fileName as NSString).pathExtension.lowercased()
            guard audioExtensions.contains(ext) else { return nil }
            let base = (fileName as NSString).deletingPathExtension
            // "Artist - Title" is the usual way audio files are named.
            var title = base, artist = ""
            if let range = base.range(of: " - ") {
                artist = String(base[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                title = String(base[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
            return TGAudio(chatId: chatId, messageId: messageId, title: title.isEmpty ? base : title, artist: artist,
                           duration: 0, fileName: fileName, mime: document.string("mime_type"),
                           size: max(file.int64("size"), file.int64("expected_size")), date: date)
        default:
            return nil
        }
    }

    static func fileOf(message: TDObject) -> TDObject? {
        guard let content = message.object("content") else { return nil }
        switch content.tdType {
        case "messageAudio": return content.object("audio")?.object("audio")
        case "messageDocument": return content.object("document")?.object("document")
        default: return nil
        }
    }

    /// The song's file as Telegram has it now (file ids are only valid for this session).
    static func audioFile(chatId: Int64, messageId: Int64) async throws -> TDObject {
        _ = try? await send(["@type": "getChat", "chat_id": chatId])
        let message = try await send(["@type": "getMessage", "chat_id": chatId, "message_id": messageId])
        guard let file = fileOf(message: message) else {
            throw TDError(code: 404, message: "This song is no longer in the chat.")
        }
        FileHub.shared.seed(file)
        return file
    }

    // MARK: Storage forum

    /// Whether the chat is a supergroup with topics, the shape of a storage. Throws when Telegram can't tell:
    /// an unreachable chat isn't the same as one without topics.
    static func isForum(chatId: Int64) async throws -> Bool {
        let chat = try await send(["@type": "getChat", "chat_id": chatId])
        guard let type = chat.object("type"), type.tdType == "chatTypeSupergroup", !type.bool("is_channel") else {
            return false
        }
        let group = try await send(["@type": "getSupergroup", "supergroup_id": type.int64("supergroup_id")])
        return group.bool("is_forum")
    }

    /// Group chats with topics, the candidates for the storage. Throws when Telegram can't be reached:
    /// a failed request mustn't look like "there are no groups".
    static func loadForums() async throws -> [TGChat] {
        try await withTimeout(15) {
            var forums: [TGChat] = []
            for chat in try await loadChats() where chat.kind == "Group" {
                if try await isForum(chatId: chat.id) { forums.append(chat) }
            }
            return forums
        }
    }

    /// Runs `body`, failing with a timeout error if Telegram doesn't answer in `seconds`.
    private static func withTimeout<T>(_ seconds: Double, _ body: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TDError(code: 408, message: "Telegram didn't answer in time.")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw TDError(code: 408, message: "Telegram didn't answer in time.")
            }
            return first
        }
    }

    /// Every topic of a forum except General.
    static func forumTopics(chatId: Int64) async throws -> [TGTopic] {
        var topics: [TGTopic] = []
        var offsetDate = 0, offsetMessage: Int64 = 0, offsetTopic = 0
        while true {
            let page = try await send(["@type": "getForumTopics", "chat_id": chatId, "query": "", "icon_custom_emoji_id": 0,
                                       "exclude_open": false, "exclude_closed": false, "offset_date": offsetDate,
                                       "offset_message_id": offsetMessage, "offset_forum_topic_id": offsetTopic, "limit": 100])
            let found = page.objects("topics").compactMap { $0.object("info") }
            topics += found.filter { !$0.bool("is_general") }.map { TGTopic(id: $0.int64("forum_topic_id"), name: $0.string("name")) }
            let next = (page.int("next_offset_date"), page.int64("next_offset_message_id"), page.int("next_offset_forum_topic_id"))
            if found.isEmpty || next.2 == 0 || (next.0, next.1, next.2) == (offsetDate, offsetMessage, offsetTopic) { return topics }
            (offsetDate, offsetMessage, offsetTopic) = next
        }
    }

    /// Every message in the chat whose text holds `tag` (cards and service markers are hashtags).
    static func tagged(_ tag: String, chatId: Int64) async throws -> [TDObject] {
        var messages: [TDObject] = []
        var from: Int64 = 0
        while true {
            let found = try await send(["@type": "searchChatMessages", "chat_id": chatId, "query": tag,
                                        "from_message_id": from, "offset": 0, "limit": 100])
            let page = found.objects("messages")
            messages += page.filter { caption(of: $0).contains(tag) }
            let next = found.int64("next_from_message_id")
            if page.isEmpty || next == 0 || next == from { return messages }
            from = next
        }
    }

    /// Which of these messages still exist (the rest were deleted). Throws rather than guess.
    static func existing(chatId: Int64, ids: [Int64]) async throws -> Set<Int64> {
        Set(try await messages(chatId: chatId, ids: ids).map { $0.int64("id") })
    }

    /// These messages, without the deleted ones. By id: the search is seconds to minutes behind what was just sent.
    static func messages(chatId: Int64, ids: [Int64]) async throws -> [TDObject] {
        var out: [TDObject] = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            let found = try await send(["@type": "getMessages", "chat_id": chatId,
                                        "message_ids": Array(ids[start..<min(start + 100, ids.count)])])
            // A deleted message comes back as null in its place: objects() would drop the whole array.
            out += ((found["messages"] as? [Any]) ?? []).compactMap { $0 as? TDObject }
        }
        return out
    }

    /// The persistent id of a card's photo, biggest size up to 1280 px.
    /// `id` downloads the photo but changes from read to read (it carries a file reference);
    /// `uid` is the same for the same photo and tells a replaced one apart.
    static func photoRemote(of message: TDObject) -> (id: String, uid: String?)? {
        guard let sizes = message.object("content")?.object("photo")?.objects("sizes"), !sizes.isEmpty else { return nil }
        let fitting = sizes.filter { $0.int("width") <= 1280 }
        let best = (fitting.isEmpty ? sizes : fitting).max { $0.int("width") < $1.int("width") }
        guard let remote = best?.object("photo")?.object("remote"), !remote.string("id").isEmpty else { return nil }
        let uid = remote.string("unique_id")
        return (remote.string("id"), uid.isEmpty ? nil : uid)
    }

    /// Whether you put this reaction on the message.
    static func chosen(_ emoji: String, in message: TDObject) -> Bool {
        (message.object("interaction_info")?.object("reactions")?.objects("reactions") ?? []).contains {
            $0.bool("is_chosen") && $0.object("type")?.string("emoji").hasPrefix(emoji) == true
        }
    }

    /// Puts your reaction on a message, or takes it off.
    static func react(chatId: Int64, messageId: Int64, emoji: String, on: Bool) async throws {
        let type: TDObject = ["@type": "reactionTypeEmoji", "emoji": emoji]
        _ = try await send(on ? ["@type": "addMessageReaction", "chat_id": chatId, "message_id": messageId, "reaction_type": type,
                                 "is_big": false, "update_recent_reactions": false]
                              : ["@type": "removeMessageReaction", "chat_id": chatId, "message_id": messageId, "reaction_type": type])
    }

    /// Deletes messages for everyone, in batches of 100.
    static func deleteMessages(chatId: Int64, ids: [Int64]) async throws {
        for start in stride(from: 0, to: ids.count, by: 100) {
            _ = try await send(["@type": "deleteMessages", "chat_id": chatId, "message_ids": Array(ids[start..<min(start + 100, ids.count)]),
                                "revoke": true])
        }
    }

    /// Deletes a forum topic with all its messages.
    static func deleteTopic(chatId: Int64, topicId: Int64) async throws {
        _ = try await send(["@type": "deleteForumTopic", "chat_id": chatId, "forum_topic_id": topicId])
    }

    /// A file by its persistent id, downloaded whole; its local path.
    /// Pictures pass priority 1: TDLib gives the song that is playing (32) the connection first.
    static func downloadRemote(_ remoteId: String, type: String = "fileTypePhoto", priority: Int = 32) async throws -> String {
        let file = try await send(["@type": "getRemoteFile", "remote_file_id": remoteId, "file_type": ["@type": type]])
        if isComplete(file) { return file.object("local")?.string("path") ?? "" }
        return try await downloadWhole(fileId: file.int("id"), priority: priority)
    }

    // MARK: Files

    static func getFile(_ fileId: Int) async -> TDObject? {
        try? await send(["@type": "getFile", "file_id": fileId])
    }

    /// Starts (or moves) the download of a file so it continues from `offset`.
    static func startDownload(fileId: Int, offset: Int64) async {
        let request: TDObject = ["@type": "downloadFile", "file_id": fileId, "priority": 32,
                                 "offset": offset, "limit": 0, "synchronous": false]
        _ = try? await send(request)
    }

    /// How many bytes are ready to read from `offset` onwards.
    static func downloadedPrefix(fileId: Int, offset: Int64) async -> Int64 {
        let request: TDObject = ["@type": "getFileDownloadedPrefixSize", "file_id": fileId, "offset": offset]
        return (try? await send(request))?.int64("size") ?? 0
    }

    /// Removes Telegram's own copy of a file.
    static func deleteLocalFile(fileId: Int) async {
        _ = try? await send(["@type": "deleteFile", "file_id": fileId])
    }

    /// What playing leaves behind: whole songs, and (unknown) the parts of those skipped before they had come.
    private static let playedTypes = ["fileTypeAudio", "fileTypeDocument", "fileTypeUnknown"]

    /// Keeps Telegram's files of played songs under `limit` bytes, those not used for the longest first.
    static func trimCache(limit: Int64, keeping path: String?) async {
        await optimize(size: limit, ttl: 60 * 24 * 60 * 60, immunity: 3600, keeping: path)
    }

    /// Removes Telegram's files of played songs, all but the one the player reads (`path`).
    static func clearCache(keeping path: String?) async {
        // By age, not by size: with nothing left to stay under, the size would take the playing file too.
        let margin = path == nil ? 0 : 60
        await optimize(size: 1 << 50, ttl: margin, immunity: margin, keeping: path)
    }

    /// What Telegram's files of played songs take.
    static func cacheSize() async -> Int64 {
        guard let all = try? await send(["@type": "getStorageStatistics", "chat_limit": 0]) else { return 0 }
        return all.objects("by_chat").flatMap { $0.objects("by_file_type") }
            .filter { playedTypes.contains($0.object("file_type")?.tdType ?? "") }
            .reduce(0) { $0 + $1.int64("size") }
    }

    /// TDLib can't be told to spare one file, and its immunity goes by when a file was written, not used. It does go by
    /// the time of the last access, so the playing file gets one in the future.
    private static func optimize(size: Int64, ttl: Int, immunity: Int, keeping path: String?) async {
        if let path {
            let times = [timespec(tv_sec: Int(Date().timeIntervalSince1970) + 86_400, tv_nsec: 0),
                         timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))]   // written: unchanged, TDLib checks it
            utimensat(AT_FDCWD, path, times, 0)
        }
        _ = try? await send([
            "@type": "optimizeStorage",
            "size": size,
            "ttl": ttl,
            "count": 100_000,
            "immunity_delay": immunity,
            "file_types": playedTypes.map { ["@type": $0] },
            "chat_ids": [Int64](),
            "exclude_chat_ids": [Int64](),
            "return_deleted_file_statistics": false,
            "chat_limit": 0
        ])
    }

    static func cancelDownload(fileId: Int) async {
        _ = try? await send(["@type": "cancelDownloadFile", "file_id": fileId, "only_if_pending": false])
    }

    static func isComplete(_ file: TDObject) -> Bool {
        guard let local = file.object("local"), local.bool("is_downloading_completed") else { return false }
        return FileManager.default.fileExists(atPath: local.string("path"))
    }

    /// Downloads the whole file and returns its path. Gives up after a minute without progress.
    static func downloadWhole(fileId: Int, priority: Int = 32) async throws -> String {
        var file = try await send(["@type": "downloadFile", "file_id": fileId, "priority": priority,
                                   "offset": 0, "limit": 0, "synchronous": false])
        var lastSize: Int64 = -1
        var stalledSince = Date()
        while !isComplete(file) {
            try Task.checkCancellation()
            let seen = FileHub.shared.change(fileId)
            let local = file.object("local")
            let size = local?.int64("downloaded_size") ?? 0
            if size != lastSize {
                lastSize = size
                stalledSince = Date()
            } else if Date().timeIntervalSince(stalledSince) > 60 {
                throw TDError(code: 408, message: "The download stopped. Check the connection and try again.")
            }
            if local?.bool("is_downloading_active") == false, local?.bool("can_be_downloaded") == true {
                await startDownload(fileId: fileId, offset: 0)
            } else if local?.bool("can_be_downloaded") == false {
                throw TDError(code: 403, message: "Telegram doesn't allow downloading this file.")
            }
            await FileHub.shared.waitForChange(fileId, after: seen, timeout: 5)
            if let fresh = await getFile(fileId) { file = fresh }
        }
        return file.object("local")?.string("path") ?? ""
    }
}
