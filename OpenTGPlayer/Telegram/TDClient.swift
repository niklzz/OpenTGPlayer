import Foundation
import TDLibFramework

struct TDError: LocalizedError {
    let code: Int
    let message: String
    var errorDescription: String? { message }
}

/// The TDLib JSON client. One client is live at a time; td_receive is read by a single thread
/// for the whole process, which routes answers back to their callers and hands updates to the
/// current client's handler.
final class TDClient {
    static let shared = TDClient()

    private let lock = NSLock()
    private var pending: [String: CheckedContinuation<TDObject, Error>] = [:]
    private var counter = 0
    private var clientId: Int32 = 0
    private var updateHandler: ((TDObject) -> Void)?
    private var receiving = false

    private init() {
        // TDLib's own log, warnings and errors, next to ours (Log.folder): 2 files of 10 MB at most.
        _ = td_execute(TDClient.encode(["@type": "setLogStream", "log_stream": [
            "@type": "logStreamFile", "path": Log.folder.appendingPathComponent("tdlib.log").path,
            "max_file_size": 10 * 1024 * 1024, "redirect_stderr": false]]))
        _ = td_execute(TDClient.encode(["@type": "setLogVerbosityLevel", "new_verbosity_level": 2]))
    }

    var hasClient: Bool {
        lock.lock(); defer { lock.unlock() }
        return clientId != 0
    }

    /// Starts a fresh client. Updates of any older client are dropped from now on.
    func newClient(onUpdate: @escaping (TDObject) -> Void) {
        let id = td_create_client_id()
        lock.lock()
        clientId = id
        updateHandler = onUpdate
        let startThread = !receiving
        receiving = true
        lock.unlock()
        if startThread {
            let thread = Thread { [unowned self] in self.receiveLoop() }
            thread.name = "tdlib-receive"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        // A client only wakes up on its first request.
        fire(["@type": "getOption", "name": "version"])
    }

    /// Sends a request without waiting for its answer.
    func fire(_ request: TDObject) {
        lock.lock()
        let id = clientId
        lock.unlock()
        guard id != 0 else { return }
        td_send(id, TDClient.encode(request))
    }

    /// Sends a request and waits for its answer. A TDLib `error` is thrown as `TDError`.
    /// Failures and slow answers are logged by the request's type only: its body may hold keys.
    func send(_ request: TDObject) async throws -> TDObject {
        let started = Date()
        let type = request.tdType
        do {
            let answer = try await sendUnlogged(request)
            let seconds = Date().timeIntervalSince(started)
            if seconds > 3 { Log.warn("td", "\(type) took \(String(format: "%.1f", seconds)) s") }
            return answer
        } catch let error as TDError {
            Log.warn("td", "\(type) failed \(error.code): \(error.message)")
            throw error
        }
    }

    private func sendUnlogged(_ request: TDObject) async throws -> TDObject {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TDObject, Error>) in
            lock.lock()
            let id = clientId
            if id == 0 {
                lock.unlock()
                continuation.resume(throwing: TDError(code: 500, message: "Telegram isn't connected yet."))
                return
            }
            counter += 1
            let tag = "q\(counter)"
            pending[tag] = continuation
            lock.unlock()
            var tagged = request
            tagged["@extra"] = tag
            td_send(id, TDClient.encode(tagged))
        }
    }

    private func receiveLoop() {
        while true {
            guard let raw = td_receive(60) else { continue }
            let text = String(cString: raw)
            guard let data = text.data(using: .utf8), let object = JSON.object(data) else { continue }

            if let tag = object["@extra"] as? String {
                lock.lock()
                let continuation = pending.removeValue(forKey: tag)
                lock.unlock()
                guard let continuation else { continue }
                if object.tdType == "error" {
                    continuation.resume(throwing: TDError(code: object.int("code"), message: object.string("message")))
                } else {
                    continuation.resume(returning: object)
                }
                continue
            }

            lock.lock()
            let current = clientId
            let handler = updateHandler
            lock.unlock()
            if let owner = object["@client_id"] as? NSNumber, owner.int32Value != current { continue }
            handler?(object)
        }
    }

    static func encode(_ object: TDObject) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

/// Latest known state of Telegram files, and a way to wait for the next change of one.
actor FileHub {
    static let shared = FileHub()

    private var latest: [Int: TDObject] = [:]
    private var waiters: [Int: [UUID: CheckedContinuation<Void, Never>]] = [:]

    func update(_ file: TDObject) {
        let id = file.int("id")
        guard id != 0 else { return }
        latest[id] = file
        if let waiting = waiters.removeValue(forKey: id) {
            for continuation in waiting.values { continuation.resume() }
        }
    }

    func file(_ id: Int) -> TDObject? { latest[id] }

    /// Returns when the file changes, or after `timeout` seconds.
    func waitForChange(_ id: Int, timeout: Double) async {
        let key = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters[id, default: [:]][key] = continuation
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self?.expire(id, key)
            }
        }
    }

    private func expire(_ id: Int, _ key: UUID) {
        if let continuation = waiters[id]?.removeValue(forKey: key) {
            continuation.resume()
        }
    }
}
