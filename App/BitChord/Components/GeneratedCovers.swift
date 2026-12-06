import UIKit

/// Covers drawn by the app for lists that have no picture of their own, written once to the caches
/// folder and handed out as `file://` strings, which every artwork view and the palette reader
/// already take.
enum GeneratedCovers {
    /// The favourites cover: a violet-to-blue gradient with a red heart on it. For the lists of
    /// hearted songs (YouTube Music's Liked Music, the Jellyfin server's favourites), whose own
    /// picture is a mosaic or one track's cover.
    static let favorites: String? = make("favorites-v1") { context, size in
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let colours = [UIColor(red: 0.36, green: 0.18, blue: 0.92, alpha: 1).cgColor,
                       UIColor(red: 0.62, green: 0.77, blue: 1.00, alpha: 1).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colours, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        }
        let configuration = UIImage.SymbolConfiguration(pointSize: size.width * 0.46, weight: .bold)
        guard let heart = UIImage(systemName: "heart.fill", withConfiguration: configuration)?
            .withTintColor(UIColor(red: 1, green: 0.22, blue: 0.30, alpha: 1), renderingMode: .alwaysOriginal) else { return }
        let box = CGRect(x: (size.width - heart.size.width) / 2, y: (size.height - heart.size.height) / 2,
                         width: heart.size.width, height: heart.size.height)
        context.setShadow(offset: CGSize(width: 0, height: size.width * 0.02), blur: size.width * 0.07,
                          color: UIColor.black.withAlphaComponent(0.35).cgColor)
        heart.draw(in: box)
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
