import Foundation
import UIKit

enum AuthStep: Equatable {
    case needsKeys
    case connecting
    case phone
    case code(String)
    case password(String)
    case email
    case emailCode(String)
    case unsupported(String)
    case storageBlocked
    case ready
}

/// Telegram sign-in and connection state for the UI.
@MainActor
final class TelegramService: ObservableObject {
    static let shared = TelegramService()

    @Published private(set) var step: AuthStep = .needsKeys
    @Published private(set) var connection = ""
    @Published private(set) var accountName = ""
    @Published private(set) var accountPhone = ""
    /// The Telegram profile picture, kept in a file of our own so it shows from the first frame.
    @Published private(set) var accountPhoto: UIImage? = UIImage(contentsOfFile: TelegramService.photoFile.path)
    @Published private(set) var busy = false
    @Published var lastError: String?

    private var apiId = 0
    private var apiHash = ""
    private var running = false
    private var restartAfterClose = false
    private var cacheTrimmed = false
    private var openingDatabase = false
    private var confirmingMigration = false
    private var deferredAuthorizationState: TDObject?

    private static let photoFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("account-photo.jpg")

    /// Most space Telegram's files of played songs may take. Little: what was heard to its end is saved apart (LibraryStore).
    static let cacheLimit: Int64 = 300_000_000

    /// The app's own API ID and hash, set at build time (Config/Secrets.xcconfig → Info.plist).
    private static let builtIn: (id: Int, hash: String)? = {
        let id = Int(Bundle.main.object(forInfoDictionaryKey: "TelegramApiId") as? String ?? "") ?? 0
        let hash = Bundle.main.object(forInfoDictionaryKey: "TelegramApiHash") as? String ?? ""
        return id != 0 && hash.count == 32 ? (id, hash) : nil
    }()

    private init() {
        if let builtIn = Self.builtIn {
            apiId = builtIn.id
            apiHash = builtIn.hash
        } else {  // a build without keys (development): the user enters them once
            apiId = Int(Keychain.get("tg.apiId") ?? "") ?? 0
            apiHash = Keychain.get("tg.apiHash") ?? ""
        }
    }

    var hasKeys: Bool { apiId != 0 && !apiHash.isEmpty }
    var keysBuiltIn: Bool { Self.builtIn != nil }
    var isReady: Bool {
        #if DEBUG
        if TGApi.fakeAnswer != nil { return true }
        #endif
        return step == .ready
    }

    /// Called at launch: starts TDLib when the API keys were saved before.
    func startIfPossible() {
        guard hasKeys, !running else { return }
        startClient()
    }

    func saveKeys(apiId: Int, apiHash: String) {
        self.apiId = apiId
        self.apiHash = apiHash
        Keychain.set(String(apiId), for: "tg.apiId")
        Keychain.set(apiHash, for: "tg.apiHash")
        lastError = nil
        if running {
            restartAfterClose = true
            TDClient.shared.fire(["@type": "close"])
        } else {
            startClient()
        }
    }

    private func startClient() {
        running = true
        step = .connecting
        lastError = nil
        TDClient.shared.newClient { update in
            switch update.tdType {
            case "updateFile":
                if let file = update.object("file") { FileHub.shared.update(file) }
            case "updateNewMessage":
                // New music in the storage (a song, a document, an album card): the library follows on its own.
                guard let message = update.object("message"), let content = message.object("content") else { break }
                let chat = message.int64("chat_id")
                let isCard = TGApi.caption(of: message).contains(ForumFormat.cardTag)
                guard isCard || ["messageAudio", "messageDocument"].contains(content.tdType) else { break }
                let audio = message.object("sending_state") == nil ? TGApi.parseAudio(message, chatId: chat) : nil
                Task { @MainActor in
                    let library = LibraryStore.shared
                    guard library.storageChatId == chat else { return }
                    if isCard { library.cardArrived(message) } else if let audio { library.songArrived(audio) } else { library.scheduleSync(because: "new music") }
                }
            case "updateForumTopicInfo":
                guard let info = update.object("info") else { break }
                let chat = info.int64("chat_id"), copy = info as NSDictionary
                Task { @MainActor in if LibraryStore.shared.storageChatId == chat { LibraryStore.shared.topicInfoArrived(copy) } }
            case "updateMessageSendSucceeded":
                let old = update.int64("old_message_id"), new = update.object("message")?.int64("id") ?? 0
                Task { @MainActor in RequestStore.shared.sendSucceeded(old: old, new: new) }
            case "updateAuthorizationState", "updateConnectionState":
                Task { @MainActor in TelegramService.shared.handle(update) }
            default:
                break
            }
        }
    }

    private func handle(_ update: TDObject) {
        if update.tdType == "updateConnectionState" {
            Log.info("tg", "connection \(update.object("state")?.tdType ?? "")")
            switch update.object("state")?.tdType ?? "" {
            case "connectionStateReady": connection = ""
            case "connectionStateWaitingForNetwork": connection = "Waiting for network…"
            case "connectionStateConnectingToProxy": connection = "Connecting to proxy…"
            case "connectionStateUpdating": connection = "Updating…"
            default: connection = "Connecting…"
            }
            return
        }
        guard let state = update.object("authorization_state") else { return }
        handleAuthorizationState(state)
    }

    private func handleAuthorizationState(_ state: TDObject) {
        Log.info("tg", "auth \(state.tdType)")   // the type only: the state may carry the phone number
        if state.tdType != "authorizationStateClosed" {
            guard step != .storageBlocked else { return }
            if openingDatabase {
                if state.tdType != "authorizationStateWaitTdlibParameters" { deferredAuthorizationState = state }
                return
            }
        }
        switch state.tdType {
        case "authorizationStateWaitTdlibParameters":
            sendParameters()
        case "authorizationStateWaitPhoneNumber":
            step = .phone
        case "authorizationStateWaitCode":
            step = .code(describeCode(state.object("code_info")))
        case "authorizationStateWaitPassword":
            step = .password(state.string("password_hint"))
        case "authorizationStateWaitEmailAddress":
            step = .email
        case "authorizationStateWaitEmailCode":
            step = .emailCode(state.object("code_info")?.string("email_address_pattern") ?? "")
        case "authorizationStateWaitRegistration":
            step = .unsupported("This number has no Telegram account. Check the number, or make the account in the Telegram app first.")
        case "authorizationStateWaitPremiumPurchase":
            step = .unsupported("Telegram asks for a payment to send a code to this number. Sign in to the Telegram app first, then try again here.")
        case "authorizationStateReady":
            step = .ready
            lastError = nil
            Task { await loadAccount() }
            // Once per launch: played songs stay cached by Telegram, so keep that cache bounded.
            if !cacheTrimmed {
                cacheTrimmed = true
                LibraryStore.shared.trimAutoSaved()
                Task { await TGApi.trimCache(limit: Self.cacheLimit, keeping: PlayerController.shared.streamingPath) }
            }
        case "authorizationStateClosed":
            running = false
            openingDatabase = false
            deferredAuthorizationState = nil
            accountName = ""
            accountPhone = ""
            accountPhoto = nil
            try? FileManager.default.removeItem(at: Self.photoFile)
            if restartAfterClose, hasKeys {
                restartAfterClose = false
                startClient()
            } else if step != .storageBlocked {
                step = .needsKeys
            }
        default:
            step = .connecting
        }
    }

    private func describeCode(_ info: TDObject?) -> String {
        let phone = info?.string("phone_number") ?? ""
        let to = phone.isEmpty ? "" : " to +\(phone)"
        switch info?.object("type")?.tdType ?? "" {
        case "authenticationCodeTypeTelegramMessage": return "The code was sent to your Telegram app\(to)."
        case "authenticationCodeTypeSms", "authenticationCodeTypeSmsWord", "authenticationCodeTypeSmsPhrase":
            return "The code was sent by SMS\(to)."
        case "authenticationCodeTypeCall": return "You'll get a phone call with the code."
        case "authenticationCodeTypeFragment": return "The code was sent to fragment.com."
        default: return "Enter the code Telegram sent you."
        }
    }

    private func sendParameters() {
        openingDatabase = true
        Task {
            do {
                let database = try TelegramDatabase.prepare()
                guard try await openDatabase(database) else { return }
                openingDatabase = false
                let pending = deferredAuthorizationState
                deferredAuthorizationState = nil
                if let pending { handleAuthorizationState(pending) }
            } catch {
                restartAfterClose = false
                openingDatabase = false
                confirmingMigration = false
                deferredAuthorizationState = nil
                step = .storageBlocked
                lastError = "Telegram could not start securely: \(error.localizedDescription)"
                Log.error("tg", "database couldn't open: \(error)")
                TDClient.shared.fire(["@type": "close"])
            }
        }
    }

    private func openDatabase(_ database: TelegramDatabase) async throws -> Bool {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        var request: TDObject = [
            "@type": "setTdlibParameters",
            "use_test_dc": false,
            "database_directory": database.folder.path,
            "files_directory": database.folder.appendingPathComponent("files", isDirectory: true).path,
            "database_encryption_key": database.encryptionKey,
            "use_file_database": true,
            "use_chat_info_database": true,
            "use_message_database": true,
            "use_secret_chats": false,
            "api_id": apiId,
            "api_hash": apiHash,
            "system_language_code": Locale.preferredLanguages.first ?? "en",
            "device_model": Self.deviceModel(),
            "system_version": "iOS " + UIDevice.current.systemVersion,
            "application_version": version
        ]
        do {
            _ = try await TGApi.send(request)
        } catch let error as TDError where database.legacyMigrationPending && !confirmingMigration &&
                    error.code == 401 && error.message == "Wrong database encryption key" {
            request["database_encryption_key"] = ""
            _ = try await TGApi.send(request)
            var closeRequest = "close"
            do {
                _ = try await TGApi.send(["@type": "setDatabaseEncryptionKey", "new_encryption_key": database.encryptionKey])
            } catch let error as TDError where error.code == 401 && error.message == "Unauthorized" {
                // TDLib only rekeys an authorized session. Discard its unfinished sign-in and
                // restart with the new key before accepting a phone number or code.
                closeRequest = "destroy"
            }
            // Confirm the new key by opening the files again before making the session available.
            confirmingMigration = true
            restartAfterClose = true
            _ = try await TGApi.send(["@type": closeRequest])
            return false
        }
        try database.finishMigration()
        confirmingMigration = false
        return true
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
        }
        return machine.isEmpty ? UIDevice.current.model : machine
    }

    private func loadAccount() async {
        if let me = await TGApi.me() {
            accountName = me.name
            accountPhone = me.phone
            if let photo = me.photo, let path = try? await TGApi.downloadWhole(fileId: photo, priority: 1),
               let data = FileManager.default.contents(atPath: path), let image = UIImage(data: data) {
                try? data.write(to: Self.photoFile, options: .atomic)
                accountPhoto = image
            } else if me.photo == nil {
                accountPhoto = nil
                try? FileManager.default.removeItem(at: Self.photoFile)
            }
        }
    }

    // MARK: Sign-in steps

    @discardableResult
    private func run(_ request: TDObject) async -> Bool {
        busy = true
        lastError = nil
        defer { busy = false }
        do {
            _ = try await TGApi.send(request)
            return true
        } catch {
            lastError = Self.friendly(error)
            return false
        }
    }

    func submitPhone(_ phone: String) async {
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        await run(["@type": "setAuthenticationPhoneNumber", "phone_number": digits])
    }

    func submitCode(_ code: String) async {
        await run(["@type": "checkAuthenticationCode", "code": code.filter { $0.isNumber }])
    }

    func resendCode() async {
        await run(["@type": "resendAuthenticationCode", "reason": ["@type": "resendCodeReasonUserRequest"]])
    }

    func submitPassword(_ password: String) async {
        await run(["@type": "checkAuthenticationPassword", "password": password])
    }

    func submitEmail(_ email: String) async {
        await run(["@type": "setAuthenticationEmailAddress", "email_address": email.trimmingCharacters(in: .whitespaces)])
    }

    func submitEmailCode(_ code: String) async {
        await run(["@type": "checkAuthenticationEmailCode",
                   "code": ["@type": "emailAddressAuthenticationCode", "code": code.trimmingCharacters(in: .whitespaces)]])
    }

    /// Signs out and goes back to the phone-number step.
    func logOut() {
        restartAfterClose = true
        TDClient.shared.fire(["@type": "logOut"])
    }

    /// Forgets the API keys and closes Telegram.
    func changeKeys() {
        apiId = 0
        apiHash = ""
        Keychain.set(nil, for: "tg.apiId")
        Keychain.set(nil, for: "tg.apiHash")
        lastError = nil
        restartAfterClose = false
        if running {
            step = .connecting
            TDClient.shared.fire(["@type": "close"])
        } else {
            step = .needsKeys
        }
    }

    nonisolated static func friendly(_ error: Error) -> String {
        let message = (error as? TDError)?.message ?? error.localizedDescription
        switch message {
        case "PHONE_NUMBER_INVALID": return "That phone number isn't valid. Include the country code, like +964…"
        case "PHONE_CODE_INVALID": return "That code is wrong. Check it and try again."
        case "PHONE_CODE_EXPIRED": return "That code expired. Ask for a new one."
        case "PASSWORD_HASH_INVALID": return "Wrong password."
        case "API_ID_INVALID", "API_ID_PUBLISHED_FLOOD": return "Telegram doesn't accept this API ID and hash. Check them at my.telegram.org."
        case "PHONE_NUMBER_BANNED": return "Telegram has banned this phone number."
        case "EMAIL_CODE_INVALID": return "That email code is wrong."
        default:
            if message.hasPrefix("Too Many Requests") || message.hasPrefix("FLOOD_WAIT") {
                return "Telegram asks you to wait before trying again. (\(message))"
            }
            return message
        }
    }
}
