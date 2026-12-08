import Foundation

/// Online lyrics lookups: on until the user turns them off in Settings.
enum MetadataPrivacy {
    static let lyricsKey = "allowOnlineLyrics"

    static var lyricsAllowed: Bool { UserDefaults.standard.object(forKey: lyricsKey) as? Bool ?? true }
}
