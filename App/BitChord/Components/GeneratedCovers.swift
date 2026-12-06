import UIKit

/// Covers drawn by the app for lists that have no picture of their own, written once to the caches
/// folder and handed out as `file://` strings, which every artwork view and the palette reader
/// already take.
enum GeneratedCovers {
    /// The favourites cover's two colours (`0xAARRGGBB`), crimson to coral: the same two-stop
    /// diagonal as the On device cards, which the Library draws its card from (`FolderTile`).
    static let favoritesColours: (UInt32, UInt32) = (0xFFB0_173D, 0xFFFF_5E62)

    /// The favourites cover, drawn as an On device card is: the two-colour diagonal, a lighter
    /// bloom in the top right corner, and a white glyph a quarter of the tile wide. For the lists of
    /// hearted songs (YouTube Music's Liked Music, the Jellyfin server's favourites), whose own
    /// picture is a mosaic or one track's cover.
    static let favorites: String? = make("favorites-v2") { context, size in
        func colour(_ argb: UInt32, alpha: CGFloat = 1) -> UIColor {
            UIColor(red: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255,
                    blue: CGFloat(argb & 0xFF) / 255, alpha: alpha)
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let (from, to) = favoritesColours
        if let diagonal = CGGradient(colorsSpace: space, colors: [colour(from).cgColor, colour(to).cgColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(diagonal, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
        // Top right, 140 of the card's 150 points across, at nine tenths down to nothing.
        let corner = CGPoint(x: size.width, y: 0)
        if let bloom = CGGradient(colorsSpace: space, colors: [colour(to, alpha: 0.9).cgColor, colour(to, alpha: 0).cgColor] as CFArray,
                                  locations: [0, 1]) {
            context.drawRadialGradient(bloom, startCenter: corner, startRadius: 0, endCenter: corner,
                                       endRadius: size.width * 0.93, options: [])
        }
        let configuration = UIImage.SymbolConfiguration(pointSize: size.width * 0.24, weight: .semibold)
        guard let heart = UIImage(systemName: "heart.fill", withConfiguration: configuration)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
        heart.draw(in: CGRect(x: (size.width - heart.size.width) / 2, y: (size.height - heart.size.height) / 2,
                              width: heart.size.width, height: heart.size.height))
    }

    /// Whether `browseId` is one of the pages of hearted songs.
    static func isFavorites(_ browseId: String) -> Bool {
        browseId == "VLLM" || browseId == "LM" || browseId == "VLjellyfin:playlist:favorites"
    }

    private static func make(_ name: String, draw: (CGContext, CGSize) -> Void) -> String? {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "GeneratedCovers", directoryHint: .isDirectory)
        let file = folder.appending(path: "\(name).png", directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return file.absoluteString }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 1024, height: 1024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { draw($0.cgContext, size) }
        guard let data = image.pngData(), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
        return file.absoluteString
    }
}
