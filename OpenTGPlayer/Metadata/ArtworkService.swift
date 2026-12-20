import Foundation

/// Small helpers for catalog pictures and song titles (the online artwork lookup by name is gone: covers come
/// from the album card or from the audio itself).
enum ArtworkService {
    /// A smaller copy of the same iTunes picture, for rows.
    static func small(_ url: String) -> String {
        if url.contains("600x600bb") { return url.replacingOccurrences(of: "600x600bb", with: "200x200bb") }
        if url.contains("/1000x1000-") { return url.replacingOccurrences(of: "/1000x1000-", with: "/250x250-") }
        if url.hasSuffix("/1000x1000") { return String(url.dropLast(9)) + "200x200" }   // Yandex's covers
        return url
    }

    /// Drops "(Official Video)", "[Lyrics]", "feat. …" and file-name noise from a title.
    static func clean(_ title: String) -> String {
        var text = title
        for pattern in ["\\([^)]*\\)", "\\[[^\\]]*\\]", "(?i)\\s(feat|ft)\\.?\\s.*$", "(?i)\\.(mp3|m4a|flac|wav)$"] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
