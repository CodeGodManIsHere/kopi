import SwiftUI
import LyricsCore

/// A song's album cover and the color taken from it.
struct Artwork {
    var image: NSImage
    var accent: Color?

    /// Builds ordered candidate HTTPS URLs, upgrading small Google/YouTube thumbnails for crisp wallpapers.
    static func candidateURLs(_ address: String) -> [URL] {
        guard let original = URL(string: address), original.scheme == "https",
              let host = original.host?.lowercased(), !host.isEmpty else { return [] }
        if host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com") {
            let upgraded = address
                .replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w1200-h1200", options: .regularExpression)
                .replacingOccurrences(of: #"=s\d+(?=[-a-zA-Z0-9]*$)"#, with: "=s1200", options: .regularExpression)
            if upgraded != address, let high = URL(string: upgraded) {
                return [high, original]
            }
        }
        return [original]
    }

    static func load(_ address: String) async -> Artwork? {
        for url in candidateURLs(address) {
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? true,
                  let made = make(data) else { continue }
            return made
        }
        return nil
    }

    static func loadFile(_ path: String) -> Artwork? {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "webp", "tiff", "heic"].contains(ext),
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return make(data)
    }

    /// A cover from picture data, with its color judged.
    static func make(_ data: Data) -> Artwork? {
        guard let image = NSImage(data: data),
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        // A tiny copy is enough to judge color.
        let side = 24
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return Artwork(image: image) }
        var pixels: [(Double, Double, Double)] = []
        for at in stride(from: 0, to: bytes.count, by: 4) {
            let red: Double = Double(bytes[at]) / 255
            let green: Double = Double(bytes[at + 1]) / 255
            let blue: Double = Double(bytes[at + 2]) / 255
            pixels.append((red, green, blue))
        }
        let accent = Palette.accent(of: pixels).map {
            Color(hue: $0.hue, saturation: $0.saturation, brightness: $0.brightness)
        }
        return Artwork(image: image, accent: accent)
    }
}
