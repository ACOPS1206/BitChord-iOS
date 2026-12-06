import SwiftUI
import UIKit

// Which part of the cover swells on the bass beat. The growth stages and the mask drawing are
// adapted from LiquidTune (ACOPS1206/LiquidTune, App/ArtworkViews.swift); choosing the region is
// BitChord's own.
//
// The cover is shrunk to 20×20 and its pixels are sorted into twelve hues. Each hue is scored by
// how well it would show over the dark backdrop: vivid (saturated), neither dim nor washed out, and
// big enough to read but not so big that it is the backdrop already. The best hue's pixels are the
// region, and of that only its one long stretch (the connected part that is biggest and most
// drawn out, so a band beats a blob), which the player swells in its biggest layer alone. A cover with no colour in it (black and white) uses its lightest part instead.
//
// The beat paints no colour of its own: the player draws the cover's own pixels again, over the
// backdrop that already shows them, enlarged about the region's centre, so a colour that is already
// there grows rather than a new one appearing. For each of five growth stages the region becomes a
// soft grayscale mask — white on its pixels, fading out with distance — that the enlarged copy is
// drawn through, growing from one stage to the next as the beat's strength rises and shrinking again
// as it fades.

struct ArtworkBassRegion {
    /// Where the region is in the cover, as fractions of its width and height.
    let centroid: CGPoint
    /// How much of the swell to draw (0…1). A cover with no colour swells its lightest part, which
    /// enlarged is a grey cloud on one side rather than a colour growing, so it gets a fraction.
    let strength: CGFloat
    /// The region's mask at each growth stage, smallest first. Square, whatever the cover's shape.
    let masks: [UIImage]

    static let side = 20
    /// The share of the swell a cover with no colour gets.
    static let neutralStrength: CGFloat = 0.35
    /// How far past the region's own pixels (in 20×20 pixels) each stage reaches.
    static let radii: [Double] = [0, 0.425, 0.85, 1.275, 1.7]
    /// Hues of fewer pixels than this are noise at the cover's edge, not regions.
    static let minimumPixels = 4

    /// The region of `image`, or nil when it has no pixels to group.
    static func make(from image: UIImage) -> ArtworkBassRegion? {
        guard let pixels = rgba(of: image, side: side),
              let analysis = analyse(rgba: pixels, side: side) else { return nil }
        // One part only: the long stretch of the chosen colour, not every patch of it.
        let keys = dominantPart(keys: analysis.keys, matching: analysis.key, side: side)
        let distances = distances(keys: keys, matching: analysis.key, side: side)
        let masks = radii.compactMap { maskImage(bytes: maskBytes(distances: distances, radius: $0), side: side) }
        guard masks.count == radii.count else { return nil }
        return ArtworkBassRegion(centroid: centroid(keys: keys, matching: analysis.key, side: side), strength: analysis.key == lightKey ? neutralStrength : 1, masks: masks)
    }

    // MARK: Pixels

    /// What `analyse` found: each pixel's group (-1 for one that is not in the region), the region's
    /// group, and its pixel count and summed channels (0…255 each).
    struct Analysis: Equatable {
        var keys: [Int]
        var key: Int
        var count: Int
        var red: Int
        var green: Int
        var blue: Int
    }

    /// The group of the lightest part of a cover with no colour.
    static let lightKey = 100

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

    /// Hue (0…1), saturation and brightness (0…1) of an sRGB colour.
    static func hsb(red: Int, green: Int, blue: Int) -> (hue: Double, saturation: Double, brightness: Double) {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let high = max(r, g, b), low = min(r, g, b)
        let delta = high - low
        guard delta > 0, high > 0 else { return (0, 0, high) }
        var hue: Double
        if high == r {
            hue = (g - b) / delta
        } else if high == g {
            hue = 2 + (b - r) / delta
        } else {
            hue = 4 + (r - g) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, delta / high, high)
    }

    /// A pixel is colour, for choosing, when it is saturated enough to tell its hue and bright
    /// enough to be seen.
    static let minimumSaturation = 0.25
    static let minimumBrightness = 0.22
    /// Past this share of the cover a hue is the backdrop itself and glows to no effect.
    static let crowdedShare = 0.45
    /// Up to this share, more of a hue is better.
    static let readableShare = 0.2

    /// How well a hue of the given pixel `share`, mean `saturation` and mean `brightness` would
    /// glow. Zero for one with no saturation.
    static func score(share: Double, saturation: Double, brightness: Double) -> Double {
        let presence = min(share, readableShare) / readableShare
        // A cover of one hue still glows, just less than one with something to set it off.
        let roominess = max(0.15, 1 - max(0, share - crowdedShare) / (1 - crowdedShare))
        let visibility = 0.5 + 0.5 * min(brightness / 0.6, 1)
        return presence.squareRoot() * saturation * visibility * roominess
    }

    /// Sorts the pixels into twelve hues and picks the region (see the header). Nil when there is
    /// nothing to look at.
    static func analyse(rgba pixels: [UInt8], side: Int) -> Analysis? {
        guard pixels.count >= side * side * 4 else { return nil }
        struct Hue { var count = 0, red = 0, green = 0, blue = 0, saturation = 0.0, brightness = 0.0 }
        var hues = [Hue](repeating: Hue(), count: 12)
        var groups = [Int](repeating: -1, count: side * side)
        var colours: [(red: Int, green: Int, blue: Int, brightness: Double)?] = Array(repeating: nil, count: side * side)
        var opaque = 0
        for pixel in 0..<(side * side) {
            let offset = pixel * 4
            let alpha = Int(pixels[offset + 3])
            guard alpha >= 192 else { continue }
            opaque += 1
            let red = min(255, Int(pixels[offset]) * 255 / alpha)
            let green = min(255, Int(pixels[offset + 1]) * 255 / alpha)
            let blue = min(255, Int(pixels[offset + 2]) * 255 / alpha)
            let value = hsb(red: red, green: green, blue: blue)
            colours[pixel] = (red, green, blue, value.brightness)
            guard value.saturation >= minimumSaturation, value.brightness >= minimumBrightness else { continue }
            // Centred on zero, so the reds either side of the wrap are one hue.
            let sector = Int(value.hue * 12 + 0.5) % 12
            groups[pixel] = sector
            hues[sector].count += 1
            hues[sector].red += red
            hues[sector].green += green
            hues[sector].blue += blue
            hues[sector].saturation += value.saturation
            hues[sector].brightness += value.brightness
        }
        guard opaque > 0 else { return nil }

        var best: (sector: Int, score: Double)?
        for (sector, hue) in hues.enumerated() where hue.count >= minimumPixels {
            let count = Double(hue.count)
            let value = score(share: count / Double(opaque), saturation: hue.saturation / count,
                              brightness: hue.brightness / count)
            if value > (best?.score ?? 0) { best = (sector, value) }
        }
        if let best {
            let hue = hues[best.sector]
            let keys = groups.map { $0 == best.sector ? best.sector : -1 }
            return Analysis(keys: keys, key: best.sector, count: hue.count, red: hue.red, green: hue.green, blue: hue.blue)
        }

        // No colour to speak of: the lightest of the pixels that are not a hue's (a few stray
        // coloured ones do not count), anything within a fifth of the peak.
        let neutral = colours.indices.compactMap { groups[$0] == -1 ? colours[$0]?.brightness : nil }
        guard let peak = neutral.max(), peak > 0 else { return nil }
        var region = Analysis(keys: [Int](repeating: -1, count: side * side), key: lightKey, count: 0, red: 0, green: 0, blue: 0)
        for pixel in colours.indices {
            guard groups[pixel] == -1, let colour = colours[pixel], colour.brightness >= peak * 0.8 else { continue }
            region.keys[pixel] = lightKey
            region.count += 1
            region.red += colour.red
            region.green += colour.green
            region.blue += colour.blue
        }
        return region
    }

    /// Where the region sits in the cover, as fractions (0…1) of its width and height: the mean of
    /// its pixels' centres. The beat swells the cover's own colours about this point.
    static func centroid(keys: [Int], matching key: Int, side: Int) -> CGPoint {
        let matches = keys.indices.filter { keys[$0] == key }
        guard !matches.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        let x = matches.reduce(0.0) { $0 + Double($1 % side) + 0.5 }
        let y = matches.reduce(0.0) { $0 + Double($1 / side) + 0.5 }
        let count = Double(matches.count) * Double(side)
        return CGPoint(x: x / count, y: y / count)
    }

    /// `keys` with only one connected part of group `key` kept: the one that is both big and long,
    /// size times how stretched it is (the ratio of its spread along its long axis to across it,
    /// from 1 for a round patch to 4 for a streak), so a band across the cover beats a blob of the
    /// same size. The rest is set to -1.
    static func dominantPart(keys: [Int], matching key: Int, side: Int) -> [Int] {
        var seen = [Bool](repeating: false, count: keys.count)
        var best: (pixels: [Int], score: Double)?
        for start in keys.indices where keys[start] == key && !seen[start] {
            var part: [Int] = []
            var stack = [start]
            seen[start] = true
            while let index = stack.popLast() {
                part.append(index)
                let x = index % side, y = index / side
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, nx < side, ny >= 0, ny < side else { continue }
                    let next = ny * side + nx
                    if keys[next] == key, !seen[next] { seen[next] = true; stack.append(next) }
                }
            }
            let score = Double(part.count) * stretch(of: part, side: side)
            if score > (best?.score ?? 0) { best = (part, score) }
        }
        guard let best else { return keys }
        var kept = [Int](repeating: -1, count: keys.count)
        for index in best.pixels { kept[index] = key }
        return kept
    }

    /// How stretched a set of pixels is: 1 (round) to 4 (a streak).
    static func stretch(of pixels: [Int], side: Int) -> Double {
        let n = Double(pixels.count)
        guard n > 1 else { return 1 }
        let xs = pixels.map { Double($0 % side) }, ys = pixels.map { Double($0 / side) }
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        // A pixel is a unit square: 1/12 of spread of its own, so a single row is not infinitely thin.
        let vxx = zip(xs, xs).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - mx) } / n + 1.0 / 12
        let vyy = zip(ys, ys).reduce(0) { $0 + ($1.0 - my) * ($1.1 - my) } / n + 1.0 / 12
        let vxy = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / n
        let mean = (vxx + vyy) / 2
        let spread = ((vxx - vyy) * (vxx - vyy) / 4 + vxy * vxy).squareRoot()
        let ratio = ((mean + spread) / max(mean - spread, 1e-9)).squareRoot()
        return min(max(ratio, 1), 4)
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
    /// The enlarged copy's opacity at full swell, over the backdrop's own 0.34.
    static let peakOpacity = 0.42
    /// How much bigger the region's colours grow at full swell (1 + this).
    static let growth: CGFloat = 0.24
    /// How much of the swell reaches parts of the backdrop away from the region (0…1).
    static let spreadFloor = 0.5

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
