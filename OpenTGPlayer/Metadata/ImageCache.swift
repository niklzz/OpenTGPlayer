import CryptoKit
import UIKit

/// Loads artwork once and keeps it in memory and on disk, so a cold start draws covers in the first frame.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let images = NSCache<NSString, UIImage>()
    private let tints = NSCache<NSString, UIColor>()
    private let lock = NSLock()
    private var running: [String: Task<UIImage?, Never>] = [:]

    private init() {
        images.totalCostLimit = 80 * 1024 * 1024
        tints.countLimit = 300
    }

    /// "tgthumb:<remote id>": a cover thumbnail of an audio message, downloaded through TDLib.
    static let telegramThumb = "tgthumb:"

    /// Downloaded covers (Telegram thumbnails, web pictures), so they don't wait for TDLib or the network.
    private static let folder: URL = {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    private static func diskCopy(_ url: String) -> URL {
        let name = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name)
    }

    /// Memory only: safe while drawing. The disk copy is read by `load`, off the main thread.
    func cached(_ url: String) -> UIImage? {
        images.object(forKey: url as NSString)
    }

    private func store(_ image: UIImage, for url: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        images.setObject(image, forKey: url as NSString, cost: cost)
    }

    func load(_ url: String) async -> UIImage? {
        if let image = cached(url) { return image }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = running[url] { return existing }
            let created = Task.detached(priority: .userInitiated) { () -> UIImage? in
                // The file itself, or the copy kept from an earlier download.
                let file = URL(string: url).flatMap { $0.isFileURL ? $0 : nil } ?? Self.diskCopy(url)
                if let data = FileManager.default.contents(atPath: file.path), let image = UIImage(data: data) {
                    return image.preparingForDisplay() ?? image
                }
                let data: Data?
                if url.hasPrefix(Self.telegramThumb) {
                    let path = try? await TGApi.downloadRemote(String(url.dropFirst(Self.telegramThumb.count)), type: "fileTypeThumbnail", priority: 1)
                    data = path.flatMap { FileManager.default.contents(atPath: $0) }
                } else if let address = URL(string: url), address.scheme == "https" {
                    data = try? await URLSession.shared.data(from: address).0
                } else {
                    data = nil
                }
                guard let data, let image = UIImage(data: data) else { return nil }
                try? data.write(to: Self.diskCopy(url), options: .atomic)
                return image.preparingForDisplay() ?? image
            }
            running[url] = created
            return created
        }

        let image = await task.value
        lock.withLock { running[url] = nil }
        if let image { store(image, for: url) }
        return image
    }

    func cachedTint(_ url: String) -> UIColor? { tints.object(forKey: url as NSString) }

    /// The colour a page takes from its artwork: the artwork's main colour, deep enough for white text.
    func tint(_ url: String) async -> UIColor? {
        if let tint = cachedTint(url) { return tint }
        guard let image = await load(url) else { return nil }
        let tint = await Task.detached(priority: .utility) { Self.mainColor(of: image) }.value
        tints.setObject(tint, forKey: url as NSString)
        return tint
    }

    private static func mainColor(of image: UIImage) -> UIColor {
        let fallback = UIColor(red: 0.18, green: 0.18, blue: 0.2, alpha: 1)
        guard let cgImage = image.cgImage else { return fallback }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return fallback }

        // Colourful pixels count more than grey ones, so a small bright subject still shows.
        var red = 0.0, green = 0.0, blue = 0.0, weights = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[index]) / 255, g = Double(pixels[index + 1]) / 255, b = Double(pixels[index + 2]) / 255
            let maxValue = max(r, g, b), minValue = min(r, g, b)
            let saturation = maxValue == 0 ? 0 : (maxValue - minValue) / maxValue
            let weight = 0.15 + saturation * saturation * 3 * (0.3 + maxValue)
            red += r * weight
            green += g * weight
            blue += b * weight
            weights += weight
        }
        guard weights > 0 else { return fallback }
        let average = UIColor(red: red / weights, green: green / weights, blue: blue / weights, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return UIColor(hue: hue, saturation: min(saturation * 1.15, 0.8),
                       brightness: min(max(brightness, 0.28), 0.5), alpha: 1)
    }
}
