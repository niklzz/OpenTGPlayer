import SwiftUI

extension Color {
    /// The one app-wide accent.
    // Light and dark follow the iPhone; values from the v2 prototype (decisions/006), the rest are iOS system colours.
    static let accent = Color(dark: 0x39A3FF, light: 0x076BE3)   // the logo's blue
    static let accentInk = Color(dark: 0x03112B, light: 0xFFFFFF)  // text and icons on an accent fill
    static let bg = Color(UIColor.systemBackground)
    static let bg2 = Color(UIColor.secondarySystemBackground)
    static let fg = Color(UIColor.label)
    static let fg2 = Color(UIColor.secondaryLabel)
    static let fg3 = Color(UIColor.tertiaryLabel)
    static let fill = Color(UIColor.tertiarySystemFill)
    static let mini = Color(dark: 0x242426, light: 0xF5F5F7)
    static let card = bg2
    static let raised = Color(UIColor.systemGray5)
    static let secondaryText = fg2
    static let hairline = Color(UIColor.separator)

    init(dark: UInt32, light: UInt32) {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }
}

enum Format {
    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func songCount(_ count: Int) -> String { String(localized: "\(count) songs") }   // plural forms in Localizable.xcstrings

    /// "1 hr 12 min", "39 min".
    static func length(seconds: Int) -> String {
        let minutes = seconds / 60
        return minutes >= 60 ? String(localized: "\(minutes / 60) hr \(minutes % 60) min") : String(localized: "\(minutes) min")
    }

    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

/// Keeps the bottom of scrolling pages clear of the floating dock.
struct DockSpace: ViewModifier {
    @EnvironmentObject private var player: PlayerController
    @ObservedObject private var requests = RequestStore.shared

    func body(content: Content) -> some View {
        // Tab bar 49; the mini player 60 + gap; with nothing playing, the requests count floats there instead (28 + gap).
        let badge = requests.recent.contains { $0.status.isOpen || $0.status == .failed }
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: player.current != nil ? 124 : badge ? 92 : 56)
        }
    }
}

extension View {
    func dockSpace() -> some View { modifier(DockSpace()) }

    /// The dark list look used across the app.
    func darkList() -> some View {
        self.listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.bg)
    }
}
