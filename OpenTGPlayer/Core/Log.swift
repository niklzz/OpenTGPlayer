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

    /// Copies of the logs as they are now (ours after every line written so far, TDLib's), for a bug report.
    static func copy(to folder: URL) {
        queue.sync {
            for name in ["app.log", "app.1.log", "tdlib.log", "tdlib.log.old"] {
                try? FileManager.default.copyItem(at: Self.folder.appendingPathComponent(name), to: folder.appendingPathComponent(name))
            }
        }
    }

    /// Once at launch, on the main thread: what is running where, an ObjC exception's reason before it kills the app,
    /// a watch on the main thread and on what the app costs the phone.
    static func start() {
        let bundle = Bundle.main.infoDictionary ?? [:]
        let version = "\(bundle["CFBundleShortVersionString"] ?? "?") (\(bundle["CFBundleVersion"] ?? "?"))"
        let device = UIDevice.current
        info("app", "launch \(version), \(device.model) iOS \(device.systemVersion)")
        NSSetUncaughtExceptionHandler { exception in
            Log.error("crash", "\(exception.name.rawValue): \(exception.reason ?? "")\n\(exception.callStackSymbols.joined(separator: "\n"))")
        }
        watchMainThread()
        watchResources()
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

    // MARK: What the app costs the phone

    private static var mainThread: thread_act_t = 0
    private static var lastSample = (date: Date(), cpu: 0.0, main: 0.0)

    /// A `power:` line once a minute while the process runs: CPU used since the line before (100% = one core busy
    /// the whole time; the phone has six), how much of it the main thread (the UI), memory, the phone's heat level
    /// and battery. And a line at once when the heat level or charging changes. iOS gives apps no temperature in
    /// degrees, only the heat level: nominal, fair (warm), serious (hot, iOS slows the chip), critical.
    private static func watchResources() {
        mainThread = mach_thread_self()
        UIDevice.current.isBatteryMonitoringEnabled = true
        let used = cpuSeconds()
        lastSample = (Date(), used.total, used.main)
        info("power", "heat \(heat), \(battery)")
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
            hot ? warn("power", "heat \(heat)") : info("power", "heat \(heat)")
        }
        NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { _ in
            info("power", battery)
        }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in sampleResources() }
        RunLoop.main.add(timer, forMode: .common)   // .common: it also fires while a list is being scrolled
    }

    private static func sampleResources() {
        let now = Date(), used = cpuSeconds()
        let seconds = now.timeIntervalSince(lastSample.date)
        guard seconds > 0 else { return }
        let cpu = Int(((used.total - lastSample.cpu) / seconds * 100).rounded())
        let main = Int(((used.main - lastSample.main) / seconds * 100).rounded())
        lastSample = (now, used.total, used.main)
        info("power", "cpu \(cpu)% (main \(main)%) over \(Int(seconds)) s, \(memoryMB) MB, heat \(heat), \(battery)")
    }

    /// CPU time the whole process and its main thread have used since launch, in seconds.
    private static func cpuSeconds() -> (total: Double, main: Double) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func interval(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        func time(_ t: time_value_t) -> Double { Double(t.seconds) + Double(t.microseconds) / 1_000_000 }
        var thread = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let read = withUnsafeMutablePointer(to: &thread) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(mainThread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        let main = read == KERN_SUCCESS ? time(thread.user_time) + time(thread.system_time) : 0
        return (interval(usage.ru_utime) + interval(usage.ru_stime), main)
    }

    /// What iOS counts against the app (and kills it for), as Xcode's memory gauge shows it.
    private static var memoryMB: UInt64 {
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let read = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return read == KERN_SUCCESS ? vm.phys_footprint / 1_048_576 : 0
    }

    private static var heat: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    /// Main thread only (UIDevice).
    private static var battery: String {
        let device = UIDevice.current
        let level = device.batteryLevel < 0 ? "?" : "\(Int((device.batteryLevel * 100).rounded()))%"
        let state: String
        switch device.batteryState {
        case .charging: state = "charging"
        case .full: state = "full, on power"
        case .unplugged: state = "on battery"
        default: state = "unknown"
        }
        return "battery \(level) \(state)"
    }
}
