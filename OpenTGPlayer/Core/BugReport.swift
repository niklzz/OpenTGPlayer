import UIKit

/// Shake the phone where something is wrong: the screen, the app's state and a copy of the logs are kept in
/// Library/Logs/bugs/<NNN-date-time>/ at once (before the note's alert covers the screen), then a short note is asked
/// for. Cancel drops it (an accidental shake). scripts/pull-logs.sh takes the folder off the phone.
@MainActor
enum BugReport {
    static let folder = Log.folder.appendingPathComponent("bugs", isDirectory: true)
    private static let keep = 30   // ponytail: oldest dropped past 30 (~10–20 MB each with the logs)

    static func shaken() {
        guard let top = topController(), !(top is UIAlertController) else { return }
        let (number, report) = capture()
        let alert = UIAlertController(title: String(localized: "Bug #\(number)"),
                                      message: String(localized: "Screenshot and logs are saved. What went wrong?"),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = String(localized: "Short description")
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in discard(number, report) })
        alert.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak alert] _ in
            note(alert?.textFields?.first?.text ?? "", number: number, in: report)
            ToastCenter.shared.show(.done, String(localized: "Bug #\(number) saved"), String(localized: "Screenshot, logs and note are on the phone"))
        })
        alert.preferredAction = alert.actions.last
        top.present(alert, animated: true)
    }

    /// The screen, the state and the logs as they are now. Returns the bug's number and folder.
    @discardableResult
    static func capture() -> (Int, URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let existing = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let number = (existing.compactMap { Int($0.prefix(3)) }.max() ?? 0) + 1
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let report = folder.appendingPathComponent(String(format: "%03d-", number) + stamp.string(from: Date()), isDirectory: true)
        try? FileManager.default.createDirectory(at: report, withIntermediateDirectories: true)

        if let window = keyWindow(), let data = UIGraphicsImageRenderer(bounds: window.bounds).image(actions: { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }).jpegData(compressionQuality: 0.8) {
            try? data.write(to: report.appendingPathComponent("screen.jpg"))
        }
        try? state().write(to: report.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)
        Log.error("bug", "#\(number) marked → Logs/bugs/\(report.lastPathComponent)")   // written before the copy below
        Log.copy(to: report)
        for old in existing.dropLast(max(0, keep - 1)) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
        }
        return (number, report)
    }

    static func note(_ text: String, number: Int, in report: URL) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try? text.write(to: report.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
        Log.info("bug", "#\(number) note: \(text.isEmpty ? "-" : text)")
    }

    static func discard(_ number: Int, _ report: URL) {
        try? FileManager.default.removeItem(at: report)
        Log.info("bug", "#\(number) cancelled")
    }

    /// What the screenshot doesn't show. No phone numbers or keys.
    private static func state() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let player = PlayerController.shared, library = LibraryStore.shared, telegram = TelegramService.shared
        let song = player.current.map { "\($0.id) \"\($0.title)\" · \($0.displayArtist)\($0.isSample ? " (sample)" : "")" } ?? "-"
        return """
        app \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")), iOS \(UIDevice.current.systemVersion)
        time \(Date())
        telegram \(telegram.step), connection "\(telegram.connection)"
        library \(library.songs.count) songs, \(library.albums.count) albums, syncing \(library.isSyncing) "\(library.syncStatus)"
        downloading \(library.downloading.count)
        player \(song)
        queue \(player.index + 1)/\(player.queue.count), playing \(player.isPlaying), loading \(player.isLoading), \
        at \(Int(player.clock.time))/\(Int(player.duration)) s, shuffle \(player.shuffle), repeat \(player.repeatMode)
        player error \(player.errorText ?? "-")

        """
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    /// The controller on top (a sheet, the full-screen player), so the alert shows over whatever is open.
    private static func topController() -> UIViewController? {
        var top = keyWindow()?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

extension UIWindow {
    /// The shake reaches the window when no text field takes it (a field's shake is the system's Undo).
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { BugReport.shaken() }   // UIKit calls it on the main thread
        super.motionEnded(motion, with: event)
    }
}
