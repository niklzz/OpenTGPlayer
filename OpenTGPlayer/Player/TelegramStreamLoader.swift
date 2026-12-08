import AVFoundation
import Foundation

/// Plays a Telegram file while it downloads: AVPlayer asks for byte ranges, and each one is
/// answered from TDLib's partly downloaded file as the bytes arrive.
final class TelegramStreamLoader: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "tgstream"

    let queue = DispatchQueue(label: "telemusic.stream")
    private let session: StreamSession
    private let contentType: String
    private let size: Int64
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(fileId: Int, size: Int64, contentType: String) {
        self.session = StreamSession(fileId: fileId, size: size)
        self.contentType = contentType
        self.size = size
    }

    /// The content type AVFoundation needs for a file extension, or nil when it can't stream it.
    static func streamType(forExtension ext: String) -> String? {
        switch ext {
        case "mp3": return "public.mp3"
        case "m4a", "mp4", "alac": return "com.apple.m4a-audio"
        case "aac": return "public.aac-audio"
        case "wav": return "com.microsoft.waveform-audio"
        case "aif", "aiff": return "public.aiff-audio"
        default: return nil
        }
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = size
            info.isByteRangeAccessSupported = true
        }
        guard let dataRequest = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let key = ObjectIdentifier(loadingRequest)
        let session = self.session
        let task = Task { [weak self] in
            await session.serve(loadingRequest, dataRequest)
            self?.finished(key)
        }
        lock.withLock { tasks[key] = task }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let key = ObjectIdentifier(loadingRequest)
        let task = lock.withLock { tasks.removeValue(forKey: key) }
        task?.cancel()
    }

    private func finished(_ key: ObjectIdentifier) {
        lock.withLock { _ = tasks.removeValue(forKey: key) }
    }

    func cancelAll() {
        let all = lock.withLock { () -> [Task<Void, Never>] in
            let values = Array(tasks.values)
            tasks.removeAll()
            return values
        }
        all.forEach { $0.cancel() }
    }
}

/// Byte-range reads for one file. Only the newest request still waiting may move where TDLib
/// downloads from, so two requests can't keep pulling the download back and forth. When it ends,
/// the next newest one takes over.
actor StreamSession {
    private let fileId: Int
    private let size: Int64
    private var waiting = Set<Int>()
    private var counter = 0
    private static let chunk: Int64 = 256 * 1024

    init(fileId: Int, size: Int64) {
        self.fileId = fileId
        self.size = size
    }

    func serve(_ request: AVAssetResourceLoadingRequest, _ dataRequest: AVAssetResourceLoadingDataRequest) async {
        counter += 1
        let me = counter
        waiting.insert(me)
        defer { waiting.remove(me) }

        var position = dataRequest.currentOffset
        let end: Int64 = dataRequest.requestsAllDataToEndOfResource
            ? size
            : min(size, dataRequest.requestedOffset + Int64(dataRequest.requestedLength))
        var waits = 0

        while position < end {
            if Task.isCancelled || request.isCancelled { return }
            let available = await TGApi.downloadedPrefix(fileId: fileId, offset: position)
            if available > 0, let path = await localPath() {
                let count = min(available, end - position, Self.chunk)
                if let data = read(path: path, offset: position, count: Int(count)), !data.isEmpty {
                    dataRequest.respond(with: data)
                    position += Int64(data.count)
                    waits = 0
                    continue
                }
            }
            if waiting.max() == me {
                let covered = await downloadCovers(position)
                if !covered { await TGApi.startDownload(fileId: fileId, offset: position) }
            }
            await FileHub.shared.waitForChange(fileId, timeout: 4)
            waits += 1
            if waits > 30 {
                request.finishLoading(with: TDError(code: 408, message: "The song stopped loading."))
                return
            }
        }
        if !request.isCancelled { request.finishLoading() }
    }

    private func localPath() async -> String? {
        var file = await FileHub.shared.file(fileId)
        if file?.object("local")?.string("path").isEmpty ?? true {
            file = await TGApi.getFile(fileId)
        }
        let path = file?.object("local")?.string("path") ?? ""
        return path.isEmpty ? nil : path
    }

    /// Whether TDLib is already downloading towards `position`.
    private func downloadCovers(_ position: Int64) async -> Bool {
        guard let local = await FileHub.shared.file(fileId)?.object("local") else { return false }
        if local.bool("is_downloading_completed") { return true }
        guard local.bool("is_downloading_active") else { return false }
        let start = local.int64("download_offset")
        let ready = local.int64("downloaded_prefix_size")
        return position >= start && position <= start + ready + 2 * 1024 * 1024
    }

    private func read(path: String, offset: Int64, count: Int) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: count)
        } catch {
            Log.warn("stream", "read \(count) at \(offset) failed: \(error)")
            return nil
        }
    }
}
