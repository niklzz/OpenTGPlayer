import XCTest
@testable import OpenTGPlayer

/// Songs heard to their end stay on the phone within a limit; downloads are apart (decisions/2026-12-23-047).
@MainActor
final class AutoSaveTests: XCTestCase {
    private var path = "", source = ""
    private var db: SQLiteDB!
    private var library: LibraryStore!
    private var made: [URL] = []

    override func setUp() async throws {
        PlayerController.loadsMedia = false
        PlayerController.shared.stage([])
        path = Fixtures.database()
        db = SQLiteDB(path: path)
        db.run("UPDATE songs SET local_file = NULL")
        source = NSTemporaryDirectory() + "telegram-\(UUID().uuidString).m4a"
        try Data("music".utf8).write(to: URL(fileURLWithPath: source))
        TGApi.fakeAnswer = { [source] request in
            switch request.tdType {
            case "getMessage", "getFile", "downloadFile":
                let file: TDObject = ["@type": "file", "id": 77, "size": 5, "expected_size": 5,
                                      "local": ["path": source, "is_downloading_completed": true, "downloaded_size": 5] as TDObject]
                guard request.tdType == "getMessage" else { return file }
                return ["@type": "message", "id": request.int64("message_id"),
                        "content": ["@type": "messageAudio", "audio": ["@type": "audio", "audio": file] as TDObject] as TDObject]
            default: return ["@type": "ok"]
            }
        }
    }

    override func tearDown() async throws {
        TGApi.fakeAnswer = nil
        UserDefaults.standard.removeObject(forKey: AutoSaveLimit.key)
        PlayerController.shared.stage([])
        PlayerController.shared.recordHeardThrough = { LibraryStore.shared.markHeard($0) }
        PlayerController.loadsMedia = Fixtures.uiScenario == nil
        for url in made { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(atPath: source)
        library = nil
    }

    private func set(_ limit: AutoSaveLimit) { UserDefaults.standard.set(limit.rawValue, forKey: AutoSaveLimit.key) }
    private func file(_ message: Int64) -> URL { LibraryStore.musicFolder.appendingPathComponent("test-\(message).m4a") }
    private func onDisk(_ message: Int64) -> Bool { FileManager.default.fileExists(atPath: file(message).path) }

    /// A song already on the phone, `heard` telling when it was last heard; its size makes a limit easy to reach.
    private func put(_ message: Int64, auto: Bool, heard: Double, size: Int64 = 600_000_000) throws {
        try Data("music".utf8).write(to: file(message))
        made.append(file(message))
        db.run("UPDATE songs SET local_file = ?, auto_saved = ?, last_heard = ?, size = ? WHERE id = ?",
               ["test-\(message).m4a", auto, heard, size, Fixtures.id(message)])
    }

    private func open(free: Int64? = nil) {
        library = LibraryStore(path: path, readAllNow: true)
        library.freeSpace = { free }
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<150 where !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(done(), what)
    }

    private func isAuto(_ message: Int64) -> Bool? { library.song(Fixtures.id(message))?.autoSaved }
    private func onPhone(_ message: Int64) -> Bool { library.song(Fixtures.id(message))?.isDownloaded == true }

    func testHeardToTheEndIsNinetyPercentPlayedNotASeek() {
        var counter = ListenCounter()
        for step in 0...(166 * 4) { _ = counter.advance(to: Double(step) / 4, duration: 185) }   // 89.7 %
        XCTAssertTrue(counter.counted)
        XCTAssertFalse(counter.through)
        for step in (166 * 4)...(167 * 4) { _ = counter.advance(to: Double(step) / 4, duration: 185) }
        XCTAssertTrue(counter.through)

        counter.reset()
        _ = counter.advance(to: 0, duration: 185)
        _ = counter.advance(to: 184, duration: 185)
        _ = counter.advance(to: 184.9, duration: 185)
        XCTAssertFalse(counter.through)
    }

    func testPlayerNotesAFullListenOncePerRound() {
        open()
        var heard: [String] = []
        PlayerController.shared.recordHeardThrough = { heard.append($0) }
        PlayerController.shared.recordListen = { _, _ in }
        defer { PlayerController.shared.recordListen = { LibraryStore.shared.recordListen(songId: $0, collection: $1) } }
        PlayerController.shared.play([library.song(Fixtures.id(104))!])
        for step in 0...(185 * 4) { PlayerController.shared.heard(Double(step) / 4) }
        XCTAssertEqual(heard, [Fixtures.id(104)])
        PlayerController.shared.playSample(Fixtures.sampleTrack)
        for step in 0...(216 * 4) { PlayerController.shared.heard(Double(step) / 4) }
        XCTAssertEqual(heard.count, 1, "samples never count")
    }

    func testTheLongestNotHeardGoAndDownloadsStay() throws {
        try put(101, auto: true, heard: 300)
        try put(102, auto: true, heard: 100)
        try put(103, auto: true, heard: 200)
        try put(104, auto: false, heard: 1)   // a download, not heard for ages
        open()
        set(.gb1)
        XCTAssertEqual(library.autoSavedExcess(limit: .gb1).map(\.id), [102, 103].map(Fixtures.id))
        library.trimAutoSaved()
        XCTAssertEqual([101, 102, 103, 104].map(onPhone), [true, false, false, true])
        XCTAssertEqual([101, 102, 103, 104].map(onDisk), [true, false, false, true])
        library.trimAutoSaved()   // again: nothing more to do
        XCTAssertTrue(onPhone(101))
        open()
        XCTAssertEqual([101, 102, 103, 104].map(onPhone), [true, false, false, true], "after a restart")
    }

    func testUnlimitedStillLeavesTheIPhoneRoom() throws {
        try put(101, auto: true, heard: 1)
        try put(102, auto: true, heard: 2)
        open(free: 5_000_000_000)
        XCTAssertTrue(library.autoSavedExcess(limit: .unlimited).isEmpty)
        library.freeSpace = { 700_000_000 }
        XCTAssertEqual(library.autoSavedExcess(limit: .unlimited).map(\.id), [Fixtures.id(101)])
    }

    func testThePlayingSongStaysAndItsFileGoesAfterIt() throws {
        try put(101, auto: true, heard: 1)
        try put(102, auto: true, heard: 2)
        open()
        PlayerController.shared.stage([library.song(Fixtures.id(101))!])
        XCTAssertEqual(library.autoSavedExcess(limit: .off).map(\.id), [Fixtures.id(102)])
        library.clearPhone(auto: true, kept: true)   // asked for: off the library now, off the disk when it has played
        XCTAssertEqual([onPhone(101), onPhone(102)], [false, false])
        XCTAssertEqual([onDisk(101), onDisk(102)], [true, false])
        library.playerLeft(playing: Fixtures.id(101))
        XCTAssertTrue(onDisk(101))
        library.playerLeft(playing: nil)
        XCTAssertFalse(onDisk(101))
    }

    func testEachClearTakesItsOwn() throws {
        for (auto, kept) in [(true, false), (false, true)] {
            try put(101, auto: true, heard: 1)
            try put(104, auto: false, heard: 1)
            open()
            library.clearPhone(auto: auto, kept: kept)
            XCTAssertEqual([onPhone(101), onPhone(104)], [!auto, !kept])
            XCTAssertEqual([onDisk(101), onDisk(104)], [!auto, !kept])
        }
    }

    func testAutoSavedIsNotCountedAsDownloadedTillKept() async throws {
        try put(101, auto: true, heard: 1)
        try put(103, auto: false, heard: 1)
        open()
        let album = try XCTUnwrap(library.album("tm_a1"))
        XCTAssertEqual(library.albumCounts(album: album).onPhone, 1)
        XCTAssertEqual(library.songs(in: .downloaded).count, 2)   // both play offline
        XCTAssertEqual(PhoneUse(library.songs), { var use = PhoneUse(); use.auto = 1; use.autoBytes = 600_000_000
            use.kept = 1; use.keptBytes = 600_000_000; return use }())
        TGApi.fakeAnswer = { _ in XCTFail("nothing to fetch"); throw URLError(.notConnectedToInternet) }
        library.download(Fixtures.id(101))   // what "download the album" does with it
        XCTAssertEqual(isAuto(101), false)
        XCTAssertEqual(library.albumCounts(album: album).onPhone, 2)
        XCTAssertTrue(library.autoSavedExcess(limit: .off).isEmpty)
    }

    func testStreamedSongIsSavedOnceAndOffSavesNothing() async throws {
        let target = LibraryStore.musicFolder.appendingPathComponent("\(Fixtures.id(201)).m4a")
        made.append(target)
        open()
        set(.off)
        library.autoSave(Fixtures.id(201), fileId: 77)
        XCTAssertTrue(library.saving.isEmpty)
        set(.gb2)
        library.markHeard(Fixtures.id(201))
        library.autoSave(Fixtures.id(201), fileId: 77)
        library.autoSave(Fixtures.id(201), fileId: 77)
        await wait("saved") { library.saving.isEmpty && onPhone(201) }
        XCTAssertEqual(isAuto(201), true)
        XCTAssertEqual(try Data(contentsOf: target), Data("music".utf8))
        XCTAssertEqual(try URL(fileURLWithPath: target.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    /// A read of the library that began before the change ends after it: the change must not be lost.
    func testAChangeDuringAReadStands() async throws {
        try put(101, auto: true, heard: 1)
        open()
        library.unhide(.init(kind: "album", key: "none", title: ""))   // reads the library again, off the main thread
        library.download(Fixtures.id(101))                             // kept, while that read is on its way
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(isAuto(101), false)
        library.unhide(.init(kind: "album", key: "none", title: ""))
        library.removeDownload(Fixtures.id(101))
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(onPhone(101))
    }

    func testCleaningTelegramsFilesSparesTheOneThatPlays() async throws {
        final class Sent { var requests: [TDObject] = [] }
        let sent = Sent()
        TGApi.fakeAnswer = { sent.requests.append($0); return ["@type": "ok"] }
        let written = try FileManager.default.attributesOfItem(atPath: source)[.modificationDate] as? Date
        await TGApi.clearCache(keeping: source)
        var info = stat()
        XCTAssertEqual(stat(source, &info), 0)
        XCTAssertGreaterThan(Double(info.st_atimespec.tv_sec), Date().timeIntervalSince1970 + 3600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: source)[.modificationDate] as? Date, written)
        let request = try XCTUnwrap(sent.requests.first)
        XCTAssertGreaterThan(request.int64("size"), 1_000_000_000_000, "by size the playing file would go too")
        XCTAssertEqual(request.objects("file_types").map(\.tdType), ["fileTypeAudio", "fileTypeDocument", "fileTypeUnknown"])
        await TGApi.clearCache(keeping: nil)
        XCTAssertEqual(sent.requests.last?.int("ttl"), 0)
    }
}
