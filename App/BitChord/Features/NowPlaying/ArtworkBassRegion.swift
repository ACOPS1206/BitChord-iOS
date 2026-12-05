import SwiftUI
import UIKit

// Adapted from LiquidTune's ArtworkPalette.sample / regionMasks (ACOPS1206/LiquidTune,
// App/ArtworkViews.swift).
//
// Which part of the cover lights up on the bass beat: the cover is shrunk to 20×20 and its pixels
// are grouped by colour; the second-darkest group that has at least four pixels is the region
// (the darkest is often just the border or a shadow). For each of five growth stages the region
// becomes a soft grayscale mask — white on the group's pixels, fading out with distance — and the
// player draws the colour of the group through the mask, growing from one stage to the next as the
// beat's strength rises and shrinking again as it fades.

struct ArtworkBassRegion {
    /// The average colour of the pixels in the region.
    let color: Color
    /// The region's mask at each growth stage, smallest first. Square, whatever the cover's shape.
    let masks: [UIImage]

    static let side = 20
    /// How far past the region's own pixels (in 20×20 pixels) each stage reaches.
    static let radii: [Double] = [0, 0.425, 0.85, 1.275, 1.7]
    /// Groups smaller than this are noise at the cover's edge, not regions.
    static let minimumPixels = 4

    /// The region of `image`, or nil when it has no pixels to group.
    static func make(from image: UIImage) -> ArtworkBassRegion? {
        guard let pixels = rgba(of: image, side: side),
              let analysis = analyse(rgba: pixels, side: side) else { return nil }
        let distances = distances(keys: analysis.keys, matching: analysis.key, side: side)
        let masks = radii.compactMap { maskImage(bytes: maskBytes(distances: distances, radius: $0), side: side) }
        guard masks.count == radii.count else { return nil }
        let divisor = Double(analysis.count) * 255
        return ArtworkBassRegion(
            color: Color(.sRGB, red: Double(analysis.red) / divisor, green: Double(analysis.green) / divisor,
                         blue: Double(analysis.blue) / divisor),
            masks: masks
        )
    }

    // MARK: Pixels

    /// What `analyse` found: each pixel's colour group (-1 for a see-through one), the chosen group,
    /// and its pixel count and summed channels.
    struct Analysis: Equatable {
        var keys: [Int]
        var key: Int
        var count: Int
        var red: Int
        var green: Int
        var blue: Int
    }

    /// Premultiplied RGBA of `image` drawn into a `side`×`side` square.
    private static func rgba(of image: UIImage, side: Int) -> [UInt8]? {
        guard let source = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Groups the pixels by colour (three bits of each channel) and picks the region: of the groups
    /// with at least ``minimumPixels``, ranked darkest first, the second; else the only one; else
    /// the largest group of all.
    static func analyse(rgba pixels: [UInt8], side: Int) -> Analysis? {
        struct Bucket { var count = 0, red = 0, green = 0, blue = 0
            var brightness: Double {
                (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / Double(count)
            }
        }
        guard pixels.count >= side * side * 4 else { return nil }
        var buckets: [Int: Bucket] = [:]
        var keys = [Int](repeating: -1, count: side * side)
        for pixel in 0..<(side * side) {
            let offset = pixel * 4
            let alpha = Int(pixels[offset + 3])
            guard alpha >= 192 else { continue }
            let red = min(255, Int(pixels[offset]) * 255 / alpha)
            let green = min(255, Int(pixels[offset + 1]) * 255 / alpha)
            let blue = min(255, Int(pixels[offset + 2]) * 255 / alpha)
            let key = (red >> 5) << 6 | (green >> 5) << 3 | (blue >> 5)
            keys[pixel] = key
            buckets[key, default: Bucket()].count += 1
            buckets[key]!.red += red
            buckets[key]!.green += green
            buckets[key]!.blue += blue
        }
        let ranked = buckets.filter { $0.value.count >= minimumPixels }.sorted {
            $0.value.brightness == $1.value.brightness ? $0.key < $1.key : $0.value.brightness < $1.value.brightness
        }
        guard let chosen = ranked.dropFirst().first ?? ranked.first
                ?? buckets.max(by: { $0.value.count < $1.value.count }) else { return nil }
        return Analysis(keys: keys, key: chosen.key, count: chosen.value.count,
                        red: chosen.value.red, green: chosen.value.green, blue: chosen.value.blue)
    }

    /// Each pixel's distance, in pixels, to the nearest pixel of group `key`.
    static func distances(keys: [Int], matching key: Int, side: Int) -> [Double] {
        let matches = keys.indices.filter { keys[$0] == key }
        guard !matches.isEmpty else { return [Double](repeating: .infinity, count: keys.count) }
        return keys.indices.map { index in
            let x = index % side
            let y = index / side
            var nearest = Int.max
            for match in matches {
                let dx = x - match % side
                let dy = y - match / side
                nearest = min(nearest, dx * dx + dy * dy)
            }
            return Double(nearest).squareRoot()
        }
    }

    /// The mask at one growth stage: 255 on the region, falling to 0 over a pixel beyond `radius`.
    static func maskBytes(distances: [Double], radius: Double) -> [UInt8] {
        distances.map { UInt8(min(1, max(0, radius + 0.85 - $0)) * 255) }
    }

    private static func maskImage(bytes: [UInt8], side: Int) -> UIImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// When a bass beat is worth drawing, and how it swells and fades.
enum ArtworkBassPulse {
    /// A beat older than this has already gone by; drawing it late would look like lag.
    static let freshMilliseconds: UInt64 = 150
    /// How often the player asks whether a beat has come.
    static let pollInterval = Duration.milliseconds(28)
    static let riseSeconds = 0.18
    static let fallSeconds = 1.12
    /// The colour's opacity at full swell.
    static let peakOpacity = 0.52

    /// Whether `event` is a beat not yet drawn (`drawn` is the one that was) and still fresh.
    static func isNew(_ event: UInt64, after drawn: UInt64, nowMs: UInt64) -> Bool {
        event != 0 && event != drawn && nowMs - min(nowMs, event >> 8) <= freshMilliseconds
    }

    /// The beat's strength, 0…1.
    static func strength(of event: UInt64) -> CGFloat {
        CGFloat(event & 0xff) / 255
    }

    /// How far the swell rises: a gentle beat still shows, a hard one fills the region.
    static func peak(strength: CGFloat) -> CGFloat {
        strength > 0 ? 0.30 + 0.70 * strength : 0
    }

    /// The two mask stages to blend at `intensity` (0…1) and how much of the second.
    static func stages(intensity: CGFloat, count: Int) -> (lower: Int, upper: Int, blend: CGFloat) {
        guard count > 1 else { return (0, 0, 0) }
        let position = min(1, max(0, intensity)) * CGFloat(count - 1)
        let lower = min(Int(position), count - 1)
        return (lower, min(lower + 1, count - 1), position - CGFloat(lower))
    }
}
