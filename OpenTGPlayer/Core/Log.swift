import Foundation
import UIKit
import os

/// The app's own log: one line per event in Library/Logs/app.log (the one before kept as app.1.log),
/// next to TDLib's tdlib.log. scripts/pull-logs.sh takes them off the phone with the crash reports.
/// Never log codes, passwords, phone numbers or API keys.
enum Log {
    static let folder: URL = {
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private static let file = folder.appendingPathComponent("app.log")
    private static let previous = folder.appendingPathComponent("app.1.log")
    private static let limit: UInt64 = 5 * 1024 * 1024
    private static let queue = DispatchQueue(label: "log", qos: .utility)
    private static let system = Logger(subsystem: "com.opentgplayer.app", category: "app")
    private static var handle: FileHandle?
    private static var size: UInt64 = 0
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func info(_ area: String, _ text: String) { write("I", area, text) }
    static func warn(_ area: String, _ text: String) { write("W", area, text) }
    /// Written before returning: the line survives a crash that follows it.
    static func error(_ area: String, _ text: String) { write("E", area, text, wait: true) }

    private static func write(_ level: String, _ area: String, _ text: String, wait: Bool = false) {
        let date = Date()
        let thread = Thread.isMainThread ? "main" : "bg"   // what blocks the UI shows up as main
        let work = {
            let line = "\(stamp.string(from: date)) \(level) [\(thread)] \(area): \(text)\n"
            system.log("\(line, privacy: .public)")
            append(Data(line.utf8))
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// On the queue only.
    private static func append(_ data: Data) {
        if handle == nil {
            if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: file)
            size = (try? handle?.seekToEnd()) ?? 0
        }
        guard let handle else { return }
        try? handle.write(contentsOf: data)
        size += UInt64(data.count)
        if size > limit {   // rotate: keep the newest two files, ~10 MB at most
            try? handle.close()
            Self.handle = nil
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: file, to: previous)
        }
    }

    /// Once at launch: what is running where, an ObjC exception's reason before it kills the app,
    /// and a watch on the main thread.
    static func start() {
        let bundle = Bundle.main.infoDictionary ?? [:]
        let version = "\(bundle["CFBundleShortVersionString"] ?? "?") (\(bundle["CFBundleVersion"] ?? "?"))"
        let device = UIDevice.current
        info("app", "launch \(version), \(device.model) iOS \(device.systemVersion)")
        NSSetUncaughtExceptionHandler { exception in
            Log.error("crash", "\(exception.name.rawValue): \(exception.reason ?? "")\n\(exception.callStackSymbols.joined(separator: "\n"))")
        }
        watchMainThread()
    }

    // MARK: Main thread watch

    private static let watchLock = NSLock()
    private static var watching = true

    /// The app in the background (or about to be) isn't watched: a suspended process would read as a hang.
    static func setActive(_ active: Bool) {
        watchLock.withLock { watching = active }
    }

    /// Every half second: does the main thread answer within 250 ms? If not, how long it was blocked.
    private static func watchMainThread() {
        let thread = Thread {
            let answered = DispatchSemaphore(value: 0)
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                guard watchLock.withLock({ watching }) else { continue }
                let start = DispatchTime.now()
                DispatchQueue.main.async { answered.signal() }
                guard answered.wait(timeout: start + .milliseconds(250)) == .timedOut else { continue }
                answered.wait()
                let blocked = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
                if watchLock.withLock({ watching }) {
                    warn("hang", "main thread blocked \(blocked) ms")
                }
            }
        }
        thread.name = "main-thread-watch"
        thread.qualityOfService = .utility
        thread.start()
    }
}
