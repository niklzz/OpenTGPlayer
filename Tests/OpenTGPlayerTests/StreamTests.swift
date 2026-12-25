import AVFoundation
import XCTest
@testable import OpenTGPlayer

/// Playing a Telegram file while it downloads.
@MainActor
final class StreamTests: XCTestCase {
    private var path = ""
    private var size: Int64 = 0

    override func setUp() async throws {
        path = NSTemporaryDirectory() + "stream-\(UUID().uuidString).wav"
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000)!
        silence.frameLength = 441_000
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        do { try AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: settings).write(from: silence) }   // closed on leaving
        size = Int64(try Data(contentsOf: URL(fileURLWithPath: path)).count)
    }

    override func tearDown() async throws {
        TGApi.fakeAnswer = nil
        try? FileManager.default.removeItem(atPath: path)
    }

    private func file(_ id: Int, path: String, done: Bool) -> TDObject {
        ["@type": "file", "id": id, "size": size, "local": [
            "path": path, "is_downloading_completed": done, "is_downloading_active": !done,
            "download_offset": 0, "downloaded_prefix_size": size, "downloaded_size": size] as TDObject]
    }

    /// "Fuel", 22 December: the song had come whole, the player still looked for it in the temporary folder and waited.
    func testSongPlaysWhenTheKnownPathIsOutOfDate() async throws {
        let id = 990_001
        FileHub.shared.update(file(id, path: "/nonexistent/temp/1", done: false))
        TGApi.fakeAnswer = { [self] request in
            switch request.tdType {
            case "getFileDownloadedPrefixSize": return ["@type": "fileDownloadedPrefixSize", "size": size - request.int64("offset")]
            case "getFile": return file(id, path: path, done: true)
            default: throw TDError(code: 400, message: "unexpected \(request.tdType)")
            }
        }
        try await assertOpens(id)
    }

    /// One part comes late while a hundred updates a second tell about the others: that isn't silence, and the song
    /// waits for it (the loader used to give up after 30 updates, a fraction of a second).
    func testSongWaitsForALatePartWhileOthersArrive() async throws {
        let id = 990_004, started = Date()
        let late = { Date().timeIntervalSince(started) < 0.6 }
        FileHub.shared.update(file(id, path: path, done: false))
        TGApi.fakeAnswer = { [self] request in
            switch request.tdType {
            case "getFileDownloadedPrefixSize":
                return ["@type": "fileDownloadedPrefixSize", "size": late() ? 0 : size - request.int64("offset")]
            default: return file(id, path: path, done: !late())
            }
        }
        let updates = Task.detached { [self] in
            while late() {
                await FileHub.shared.update(file(id, path: path, done: false))
                try? await Task.sleep(nanoseconds: 8_000_000)
            }
            await FileHub.shared.update(file(id, path: path, done: true))   // TDLib tells of the late part too
        }
        try await assertOpens(id)
        await updates.value
    }

    /// "The Day That Never Comes", 24 December: Telegram sent the rest of the song but not its start until the requests
    /// were sent anew. Updates go on meanwhile, so only the clock tells.
    func testAsksAnewWhenTheNeededPartDoesNotCome() async throws {
        let id = 990_005, lock = NSLock()
        var asked: [String] = []
        let anew = { lock.withLock { asked.contains("cancelDownloadFile") && asked.last == "downloadFile" } }
        FileHub.shared.update(file(id, path: path, done: false))
        TGApi.fakeAnswer = { [self] request in
            switch request.tdType {
            case "getFileDownloadedPrefixSize":
                return ["@type": "fileDownloadedPrefixSize", "size": anew() ? size - request.int64("offset") : 0]
            case "cancelDownloadFile", "downloadFile":
                lock.withLock { asked.append(request.tdType) }
                return file(id, path: path, done: false)
            default: return file(id, path: path, done: false)
            }
        }
        let updates = Task.detached { [self] in
            while !Task.isCancelled {
                await FileHub.shared.update(file(id, path: path, done: false))
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        defer { updates.cancel() }
        try await assertOpens(id, within: 8)
        XCTAssertEqual(lock.withLock { asked.filter { $0 == "cancelDownloadFile" }.count }, 1)
    }

    func testStreamStatusSaysWhatTheSongWaitsFor() {
        let status = StreamStatus(), start = Date()
        status.update(ready: 0, size: 200, loading: true, now: start)
        XCTAssertFalse(status.waiting)   // a quick start doesn't flash
        status.update(ready: 25, size: 200, loading: true, now: start + 0.5)
        XCTAssertTrue(status.waiting)
        XCTAssertEqual(status.share, 0.12)
        status.update(ready: 25, size: 200, loading: true, now: start + 8)
        XCTAssertFalse(status.silent)
        status.update(ready: 25, size: 200, loading: true, now: start + 8.5)
        XCTAssertTrue(status.silent)
        status.update(ready: 50, size: 200, loading: true, now: start + 9)
        XCTAssertFalse(status.silent)
        status.update(ready: 50, size: 200, loading: false, now: start + 9.5)
        XCTAssertNil(status.text)
        XCTAssertEqual(status.share, 0.25)
    }

    func testASongAllHereThatDoesNotPlayIsStuckNotSilent() {
        let status = StreamStatus(), start = Date()
        status.update(ready: 150, size: 200, loading: true, now: start)
        status.update(ready: 150, size: 200, loading: true, now: start + 5)
        XCTAssertEqual(status.stuck, 0)   // Telegram's bytes are what it waits for
        status.update(ready: 200, size: 200, loading: true, now: start + 6)
        XCTAssertEqual(status.stuck, 0)
        status.update(ready: 200, size: 200, loading: true, now: start + 15)
        XCTAssertEqual(status.stuck, 9, accuracy: 0.01)
        XCTAssertFalse(status.silent)
        status.update(ready: 200, size: 200, loading: false, now: start + 16)
        XCTAssertEqual(status.stuck, 0)
    }

    private func assertOpens(_ id: Int, within seconds: Int = 3) async throws {
        let loader = TelegramStreamLoader(fileId: id, size: size, contentType: "com.microsoft.waveform-audio")
        let asset = AVURLAsset(url: URL(string: "\(TelegramStreamLoader.scheme)://song/\(id).wav")!)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        for _ in 0..<(seconds * 20) where item.status == .unknown { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(item.status, .readyToPlay)
        withExtendedLifetime((loader, player)) {}
    }

    func testTheLastStateOfAFileStays() async {
        let id = 990_002
        // As TDLib's receiving thread does it: one after another.
        for n in 1...200 { FileHub.shared.update(file(id, path: "/\(n)", done: n == 200)) }
        XCTAssertEqual(FileHub.shared.file(id)?.object("local")?.string("path"), "/200")
        FileHub.shared.seed(file(id, path: "/old", done: false))   // from a message read earlier
        XCTAssertEqual(FileHub.shared.file(id)?.object("local")?.string("path"), "/200")
    }

    func testAChangeBeforeTheWaitIsNotMissed() async {
        let id = 990_003
        let seen = FileHub.shared.change(id)
        FileHub.shared.update(file(id, path: "/1", done: false))
        let started = Date()
        let changed = await FileHub.shared.waitForChange(id, after: seen, timeout: 5)
        XCTAssertTrue(changed)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        let again = await FileHub.shared.waitForChange(id, after: FileHub.shared.change(id), timeout: 0.1)
        XCTAssertFalse(again)
    }
}
