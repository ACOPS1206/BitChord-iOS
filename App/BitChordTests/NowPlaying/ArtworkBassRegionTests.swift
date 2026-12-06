import SwiftUI
import XCTest
@testable import BitChord

/// The part of the cover that lights on a bass beat: which colour group is chosen, how its masks
/// grow, and when a beat is worth drawing.
final class ArtworkBassRegionTests: XCTestCase {
    private let side = ArtworkBassRegion.side

    /// RGBA, opaque, with `colour(x, y)` per pixel.
    private func pixels(_ colour: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> [UInt8] {
        var bytes: [UInt8] = []
        for y in 0..<side {
            for x in 0..<side {
                let (r, g, b, a) = colour(x, y)
                bytes += [r, g, b, a]
            }
        }
        return bytes
    }

    private func region(_ pixels: [UInt8]) -> ArtworkBassRegion.Analysis {
        try! XCTUnwrap(ArtworkBassRegion.analyse(rgba: pixels, side: side))
    }

    func testTheTwoWidestColoursAreChosen() {
        // Grey ground, a 60-pixel orange patch, a 20-pixel teal one and a 5-pixel magenta fleck.
        let image = pixels { x, y in
            if y < 3 && x < 20 { return (230, 120, 20, 255) }
            if y == 19 { return (20, 150, 150, 255) }
            if y == 18 && x < 5 { return (200, 20, 200, 255) }
            return (60, 60, 60, 255)
        }
        let analysis = region(image)
        XCTAssertEqual(analysis.groups, [13, 18], "vivid orange, then vivid teal; the fleck is third")
        XCTAssertEqual(analysis.count, 60, "the widest one's count")
        XCTAssertEqual(analysis.keys.filter { $0 >= 0 }.count, 80, "both colours, nothing else")
        XCTAssertEqual(analysis.red, 60 * 230)
        XCTAssertEqual(analysis.weight, 1)
    }

    func testTwoColoursAreChosenWhateverTheirShares() {
        let image = pixels { _, y in y < 16 ? (200, 30, 30, 255) : (30, 30, 220, 255) }
        XCTAssertEqual(region(image).count, 320, "the red that fills most of the cover")
        let lopsided = pixels { x, y in y < 19 ? (200, 30, 30, 255) : x < 4 ? (30, 30, 220, 255) : (200, 30, 30, 255) }
        XCTAssertEqual(region(lopsided).groups.count, 2, "4 blue pixels are a second colour all the same")
    }

    func testMutedAndVividOfOneHueAreTwoColours() {
        // A dusty beige page with a strong orange band: the same hue, two colours.
        let cover = pixels { _, y in y < 15 ? (180, 152, 140, 255) : y < 18 ? (240, 170, 0, 255) : (60, 60, 60, 255) }
        let analysis = region(cover)
        XCTAssertEqual(analysis.groups, [1, 13])
        XCTAssertEqual(analysis.count, 300)
    }

    func testBlackCompetesWithTheColoursByArea() {
        // 180 black, 120 red, 60 blue and a grey that is neither: the black and the red.
        let cover = pixels { _, y in
            y < 9 ? (10, 10, 10, 255) : y < 15 ? (200, 30, 30, 255) : y < 18 ? (30, 30, 220, 255) : (60, 60, 60, 255)
        }
        let analysis = region(cover)
        XCTAssertEqual(analysis.groups, [ArtworkBassRegion.darkKey, 12], "black is the widest, then the vivid red")
        XCTAssertEqual(analysis.count, 180)
        XCTAssertEqual(analysis.weight, 1)
        // A little black is not a colour: 4 pixels of it against two real colours.
        let speck = pixels { x, y in y == 0 && x < 4 ? (10, 10, 10, 255) : y < 10 ? (200, 30, 30, 255) : (30, 30, 220, 255) }
        XCTAssertEqual(region(speck).groups.count, 2)
        XCTAssertFalse(region(speck).groups.contains(ArtworkBassRegion.darkKey))
    }

    func testABlackPartOfAtLeastATenthSwellsEvenWhenTwoColoursAreWider() {
        // A sunset over a skyline: 160 orange, 120 yellow, 60 black (15%), the rest grey. The black is
        // narrower than both colours and still takes the second place.
        let sunset = pixels { _, y in
            y < 8 ? (230, 120, 20, 255) : y < 14 ? (240, 210, 40, 255) : y < 17 ? (10, 10, 10, 255) : (60, 60, 60, 255)
        }
        let analysis = region(sunset)
        XCTAssertEqual(analysis.groups.count, 2)
        XCTAssertTrue(analysis.groups.contains(ArtworkBassRegion.darkKey))
        XCTAssertEqual(analysis.groups[0], 13, "the widest colour is still first")
        // A thin dark edge (a twentieth) is not a part to swell: the two widest colours stay.
        let edge = pixels { _, y in
            y < 10 ? (230, 120, 20, 255) : y < 19 ? (240, 210, 40, 255) : (10, 10, 10, 255)
        }
        XCTAssertEqual(region(edge).groups.count, 2)
        XCTAssertFalse(region(edge).groups.contains(ArtworkBassRegion.darkKey))
    }

    func testTheBlackPartSwellsOnItsOwnWhenTheCoverHasAColourToo() throws {
        // Orange over a black strip: the region is the orange, and the black is a part of its own.
        let wide = side * ArtworkBassRegion.fineFactor
        var fine = [UInt8]()
        for y in 0..<wide { for _ in 0..<wide { fine += y < wide * 3 / 5 ? [230, 120, 20, 255] : [6, 6, 8, 255] } }
        let region = try XCTUnwrap(ArtworkBassRegion.make(from: image(fine: fine, side: wide)))
        let dark = try XCTUnwrap(region.dark)
        XCTAssertGreaterThan(dark.centroid.y, 0.7, "the black is the bottom of the cover")
        XCTAssertLessThan(region.centroid.y, 0.4, "the colour region is the top")
        XCTAssertEqual(dark.masks.count, ArtworkBassRegion.radii.count)
        XCTAssertEqual(dark.share, 0.4, accuracy: 0.1, "the bottom two fifths")
        // A cover of nothing but a dark part has it as the one region.
        let ink = try XCTUnwrap(ArtworkBassRegion.make(from: image(fine: (0..<(wide * wide)).flatMap { i -> [UInt8] in
            i / wide >= wide * 7 / 10 ? [15, 15, 15, 255] : [225, 225, 225, 255]
        }, side: wide)))
        XCTAssertNil(ink.dark)
    }

    private func image(fine: [UInt8], side: Int) -> UIImage {
        let provider = CGDataProvider(data: Data(fine) as CFData)!
        let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return UIImage(cgImage: cg)
    }

    func testAFaintStreakOfColourOnABlackCoverIsTheSecondColour() {
        // Black, white eyes and three pixels of red: black and the red, not black alone.
        let cover = pixels { x, y in
            if y == 19 && x < 3 { return (200, 30, 30, 255) }
            if y == 5 && x < 4 { return (240, 240, 240, 255) }
            return (8, 10, 18, 255)
        }
        let analysis = region(cover)
        XCTAssertEqual(analysis.groups, [ArtworkBassRegion.darkKey, 12])
        XCTAssertEqual(analysis.keys.filter { $0 == 12 }.count, 3)
        XCTAssertEqual(analysis.weight, 1)
    }

    func testAThinStreakIsNotLostInTheBlackAroundIt() {
        // A black cover, 80 pixels square: two red streaks 1 pixel wide and 8 tall, which an average of
        // each 4 by 4 cell would turn into near-black (a quarter of the cell is red at most).
        let wide = side * ArtworkBassRegion.fineFactor
        var fine = [UInt8]()
        for y in 0..<wide {
            for x in 0..<wide {
                let streak = (x == 10 || x == 11 || x == 50 || x == 51) && y >= 30 && y < 46
                fine += streak ? [210, 30, 20, 255] : [4, 6, 12, 255]
            }
        }
        let analysis = try! XCTUnwrap(ArtworkBassRegion.analyse(rgba: ArtworkBassRegion.coarsen(fine: fine, side: side), side: side))
        XCTAssertEqual(analysis.groups, [ArtworkBassRegion.darkKey, 12], "black, and the red that the average would have lost")
        XCTAssertGreaterThan(analysis.keys.filter { $0 == 12 }.count, 3)
    }

    func testCellsKeepTheirOwnColourNotAnAverage() {
        let wide = side * ArtworkBassRegion.fineFactor
        // Half red, half blue, 80 pixels square: each side keeps its colour; the seam is not a purple.
        var fine = [UInt8]()
        for _ in 0..<wide { for x in 0..<wide { fine += x < wide / 2 ? [200, 20, 20, 255] : [20, 20, 200, 255] } }
        let coarse = ArtworkBassRegion.coarsen(fine: fine, side: side)
        XCTAssertEqual(Array(coarse[0..<4]), [200, 20, 20, 255])
        XCTAssertEqual(Array(coarse[(side - 1) * 4..<(side * 4)]), [20, 20, 200, 255])
        // See-through stays clear; too little data is all clear.
        XCTAssertEqual(ArtworkBassRegion.coarsen(fine: [UInt8](repeating: 0, count: wide * wide * 4), side: side).filter { $0 != 0 }.count, 0)
        XCTAssertEqual(ArtworkBassRegion.coarsen(fine: [1, 2, 3, 4], side: side).filter { $0 != 0 }.count, 0)
    }

    func testOneColourAloneFallsBackToItsDarkParts() {
        // Flat: nothing to swell.
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: pixels { _, _ in (200, 30, 30, 255) }, side: side))
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: pixels { _, _ in (90, 90, 90, 255) }, side: side))
        // A red page with a dark red strip (too light to be black): one colour, so the strip.
        let strip = pixels { _, y in y < 4 ? (70, 30, 30, 255) : (200, 30, 30, 255) }
        let analysis = region(strip)
        XCTAssertEqual(analysis.groups, [ArtworkBassRegion.darkKey])
        XCTAssertEqual(analysis.weight, ArtworkBassRegion.extremesWeight)
        XCTAssertEqual(analysis.count, 80)
    }

    func testAWhiteCoverSwellsItsDarkPartAndNotTheWhite() {
        // Black ink on a pale page: one candidate, so the dark part alone, faintly.
        let ink = pixels { x, y in y >= 14 ? (15, 15, 15, 255) : (225, 225, 225, 255) }
        let analysis = region(ink)
        XCTAssertEqual(analysis.groups, [ArtworkBassRegion.darkKey])
        XCTAssertEqual(analysis.count, 120)
        XCTAssertEqual(analysis.weight, ArtworkBassRegion.extremesWeight)
        XCTAssertEqual(analysis.keys[19 * side], ArtworkBassRegion.darkKey)
        XCTAssertEqual(analysis.keys[0], -1, "the white is left alone")
        // Greys with no black in them: the darker third.
        let greys = pixels { x, _ in x < 8 ? (120, 120, 120, 255) : (230, 230, 230, 255) }
        XCTAssertEqual(region(greys).groups, [ArtworkBassRegion.darkKey])
        XCTAssertEqual(region(greys).count, 160)
        // Five dark pixels are not a part.
        let speck = pixels { x, y in y == 0 && x < 5 ? (10, 10, 10, 255) : (200, 200, 200, 255) }
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: speck, side: side))
    }

    func testRedsEitherSideOfTheWrapAreOneHue() {
        let image = pixels { x, _ in x < 5 ? (255, 10, 0, 255) : x < 10 ? (255, 0, 10, 255) : x < 15 ? (30, 30, 220, 255) : (60, 60, 60, 255) }
        XCTAssertEqual(region(image).count, 200)
    }

    func testSeeThroughPixelsAreIgnoredAndNothingToGroupIsNil() {
        let clear = pixels { _, _ in (0, 0, 0, 0) }
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: clear, side: side))
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: [0, 0, 0, 255], side: side), "too few bytes for the square")
        let half = pixels { x, y in x < 4 ? (0, 0, 0, 0) : y < 10 ? (200, 40, 40, 255) : (40, 40, 200, 255) }
        let analysis = region(half)
        XCTAssertEqual(analysis.keys[0], -1)
        XCTAssertEqual(analysis.count, 160)
    }

    func testAllBlackIsNothingToLight() {
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: pixels { _, _ in (0, 0, 0, 255) }, side: side))
    }

    func testHueSaturationAndBrightness() {
        let red = ArtworkBassRegion.hsb(red: 255, green: 0, blue: 0)
        XCTAssertEqual(red.hue, 0, accuracy: 1e-9)
        XCTAssertEqual(red.saturation, 1, accuracy: 1e-9)
        XCTAssertEqual(ArtworkBassRegion.hsb(red: 0, green: 255, blue: 0).hue, 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(ArtworkBassRegion.hsb(red: 0, green: 0, blue: 255).hue, 2.0 / 3, accuracy: 1e-9)
        let grey = ArtworkBassRegion.hsb(red: 128, green: 128, blue: 128)
        XCTAssertEqual(grey.saturation, 0)
        XCTAssertEqual(grey.brightness, 128.0 / 255, accuracy: 1e-9)
    }

    func testTheCentroidIsWhereTheRegionSitsAsFractionsOfTheCover() {
        let left = [Int](repeating: -1, count: side * side).enumerated().map { $0.offset % side < 10 ? 3 : -1 }
        let point = ArtworkBassRegion.centroid(keys: left, matching: 3, side: side)
        XCTAssertEqual(point.x, 0.25, accuracy: 1e-9)
        XCTAssertEqual(point.y, 0.5, accuracy: 1e-9)
        let none = ArtworkBassRegion.centroid(keys: left, matching: 7, side: side)
        XCTAssertEqual(none, CGPoint(x: 0.5, y: 0.5), "nothing to swell about: the middle")
    }

    func testOnlyTheLongestStretchOfTheColourIsKept() {
        var keys = [Int](repeating: -1, count: side * side)
        for y in 0..<5 { for x in 0..<5 { keys[y * side + x] = 3 } }          // a 25-pixel square
        for x in 4..<16 { keys[12 * side + x] = 3 }                           // a 12-pixel streak
        let kept = ArtworkBassRegion.dominantPart(keys: keys, matching: 3, side: side)
        XCTAssertEqual(kept.filter { $0 == 3 }.count, 12, "the streak, not the bigger square")
        XCTAssertEqual(kept[12 * side + 10], 3)
        XCTAssertEqual(kept[0], -1)
        XCTAssertEqual(ArtworkBassRegion.stretch(of: [0, 1, 2, 3, 4, 5, 6, 7], side: side), 4)
        XCTAssertEqual(ArtworkBassRegion.stretch(of: [0, 1, side, side + 1], side: side), 1, accuracy: 0.01)
    }

    func testMasksGrowFromTheRegionOutward() {
        let image = pixels { x, _ in x < 10 ? (200, 0, 0, 255) : (0, 0, 200, 255) }
        let analysis = region(image)
        XCTAssertEqual(analysis.groups.count, 2)
        // The left half alone, as one region.
        let left = (0..<(side * side)).map { $0 % side < 10 ? 0 : -1 }
        let distances = ArtworkBassRegion.distances(keys: left, matching: 0, side: side)
        XCTAssertEqual(distances[0], 0, "on the region")
        XCTAssertEqual(distances[10], 1, "one pixel from its edge")
        XCTAssertEqual(distances[19], 10)

        let smallest = ArtworkBassRegion.maskBytes(distances: distances, radius: ArtworkBassRegion.radii.first!)
        let largest = ArtworkBassRegion.maskBytes(distances: distances, radius: ArtworkBassRegion.radii.last!)
        XCTAssertEqual(smallest[0], 216, "mostly lit on the region itself")
        XCTAssertEqual(smallest[10], 0, "dark one pixel out")
        XCTAssertEqual(largest[10], 255, "the full swell reaches past the edge")
        XCTAssertEqual(largest[19], 0, "but not across the whole cover")
        for (small, large) in zip(smallest, largest) { XCTAssertLessThanOrEqual(small, large) }
    }

    func testMakeBuildsFiveSquareMasksAndTheRegionsColour() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        let cover = renderer.image { context in
            UIColor(red: 200 / 255, green: 0, blue: 0, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 40))
            UIColor(red: 0, green: 0, blue: 200 / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 32, y: 0, width: 8, height: 40))
        }
        let region = try XCTUnwrap(ArtworkBassRegion.make(from: cover))
        XCTAssertEqual(region.masks.count, ArtworkBassRegion.radii.count)
        for mask in region.masks {
            XCTAssertEqual(mask.cgImage?.width, side)
            XCTAssertEqual(mask.cgImage?.height, side)
        }
        XCTAssertEqual(region.centroid.x, 0.45, accuracy: 0.04, "between the wide red strip and the narrow blue one, nearer the red")
        XCTAssertEqual(region.centroid.y, 0.5, accuracy: 0.03)
    }

    func testADarkCoverSwellsMoreThanABrightOne() {
        XCTAssertEqual(ArtworkBassRegion.gain(for: pixels { _, _ in (240, 200, 150, 255) }, side: side), 1)
        XCTAssertEqual(ArtworkBassRegion.gain(for: pixels { _, _ in (102, 80, 60, 255) }, side: side), 1, accuracy: 0.03, "0.4: bright enough")
        XCTAssertEqual(ArtworkBassRegion.gain(for: pixels { _, _ in (45, 40, 30, 255) }, side: side), 0.35 / (45.0 / 255) * 1, accuracy: 0.01, "0.18: 2 times")
        XCTAssertEqual(ArtworkBassRegion.gain(for: pixels { _, _ in (10, 8, 6, 255) }, side: side), ArtworkBassRegion.maximumGain, "near-black: held at the cap")
        XCTAssertEqual(ArtworkBassRegion.gain(for: pixels { _, _ in (0, 0, 0, 0) }, side: side), 1, "see-through: nothing to measure")
    }

    func testADarkCoversCopyIsLitAndABrightOneIsNot() {
        XCTAssertEqual(ArtworkBassPulse.brightness(gain: 1), -0.12, accuracy: 1e-9)
        XCTAssertEqual(ArtworkBassPulse.brightness(gain: ArtworkBassRegion.maximumGain), 0.08, accuracy: 1e-9)
        XCTAssertGreaterThan(ArtworkBassPulse.brightness(gain: 1.6), ArtworkBassPulse.brightness(gain: 1.2))
    }

    func testOnlyAFreshNewBeatIsDrawn() {
        let event = UInt64(1_000) << 8 | 200
        XCTAssertTrue(ArtworkBassPulse.isNew(event, after: 0, nowMs: 1_100))
        XCTAssertTrue(ArtworkBassPulse.isNew(event, after: 0, nowMs: 1_150), "up to 150 ms old")
        XCTAssertFalse(ArtworkBassPulse.isNew(event, after: 0, nowMs: 1_151), "gone by")
        XCTAssertFalse(ArtworkBassPulse.isNew(event, after: event, nowMs: 1_100), "already drawn")
        XCTAssertFalse(ArtworkBassPulse.isNew(0, after: 0, nowMs: 1_100), "no beat yet")
        XCTAssertTrue(ArtworkBassPulse.isNew(event, after: 0, nowMs: 900), "a clock a little behind is not a stale beat")
    }

    func testStrengthSetsHowFarTheSwellRises() {
        XCTAssertEqual(ArtworkBassPulse.strength(of: UInt64(5) << 8 | 255), 1)
        XCTAssertEqual(ArtworkBassPulse.strength(of: UInt64(5) << 8 | 0), 0)
        XCTAssertEqual(ArtworkBassPulse.peak(strength: 0), 0)
        XCTAssertEqual(ArtworkBassPulse.peak(strength: 82 / 255), 0.03, accuracy: 0.01, "a beat at the floor is next to nothing")
        XCTAssertEqual(ArtworkBassPulse.peak(strength: 0.65), 0.5, accuracy: 1e-6)
        XCTAssertEqual(ArtworkBassPulse.peak(strength: 1), 1, accuracy: 1e-6)
    }

    func testStagesBlendTheTwoMasksAroundTheIntensity() {
        XCTAssertEqual(ArtworkBassPulse.stages(intensity: 0, count: 5).lower, 0)
        let half = ArtworkBassPulse.stages(intensity: 0.5, count: 5)
        XCTAssertEqual(half.lower, 2)
        XCTAssertEqual(half.upper, 3)
        XCTAssertEqual(half.blend, 0, accuracy: 1e-9)
        let between = ArtworkBassPulse.stages(intensity: 0.375, count: 5)
        XCTAssertEqual(between.lower, 1)
        XCTAssertEqual(between.upper, 2)
        XCTAssertEqual(between.blend, 0.5, accuracy: 1e-9)
        let full = ArtworkBassPulse.stages(intensity: 1, count: 5)
        XCTAssertEqual(full.lower, 4)
        XCTAssertEqual(full.upper, 4, "never past the last mask")
        XCTAssertEqual(ArtworkBassPulse.stages(intensity: 2, count: 5).upper, 4)
    }

    func testAMostlyBlackCoverDoesNotGrowItsBlack() throws {
        let wide = ArtworkBassRegion.side * ArtworkBassRegion.fineFactor
        // Orange across the top third, black below (70 percent): the orange swells, the black does not.
        let withColour = try XCTUnwrap(ArtworkBassRegion.make(from: image(fine: (0..<(wide * wide)).flatMap { i -> [UInt8] in
            i / wide < wide * 3 / 10 ? [230, 120, 20, 255] : [6, 6, 8, 255]
        }, side: wide)))
        XCTAssertNil(withColour.dark, "the black is most of the cover")
        XCTAssertLessThan(withColour.centroid.y, 0.4, "the region is the orange at the top")
        // Nothing but black and a grey that is no colour: nothing to pulse.
        XCTAssertNil(ArtworkBassRegion.make(from: image(fine: (0..<(wide * wide)).flatMap { i -> [UInt8] in
            i / wide < wide * 3 / 10 ? [90, 90, 90, 255] : [6, 6, 8, 255]
        }, side: wide)), "a mostly black cover with no colour does not pulse at all")
    }

    func testTheBlackSwellFadesOutAsTheBlackTakesOverTheCover() {
        XCTAssertEqual(ArtworkBassPulse.darkOpacity(share: 0), ArtworkBassPulse.darkOpacity, accuracy: 1e-9)
        XCTAssertLessThan(ArtworkBassPulse.darkOpacity(share: 0.3), ArtworkBassPulse.darkOpacity(share: 0.1))
        XCTAssertLessThan(ArtworkBassPulse.darkOpacity(share: 0.7), 0.1, "a mostly black cover must not dip with every beat")
        XCTAssertEqual(ArtworkBassPulse.darkOpacity(share: 1), 0, accuracy: 1e-9)
        XCTAssertEqual(ArtworkBassPulse.darkOpacity(share: -1), ArtworkBassPulse.darkOpacity, accuracy: 1e-9)
    }
}
