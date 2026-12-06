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

    func testAVividPatchBeatsADullBackgroundAndASmallerHue() {
        // Grey ground, a 60-pixel orange patch and a 20-pixel teal one.
        let image = pixels { x, y in
            if y < 3 && x < 20 { return (230, 120, 20, 255) }
            if y == 19 { return (20, 150, 150, 255) }
            return (60, 60, 60, 255)
        }
        let analysis = region(image)
        XCTAssertEqual(analysis.count, 60)
        XCTAssertEqual(analysis.keys.filter { $0 >= 0 }.count, 60)
        XCTAssertEqual(analysis.red, 60 * 230)
    }

    func testAHueThatIsMostOfTheCoverYieldsToOneThatCanGlow() {
        let image = pixels { _, y in y < 16 ? (200, 30, 30, 255) : (30, 30, 220, 255) }
        let analysis = region(image)
        XCTAssertEqual(analysis.count, 80, "the blue strip, not the red that is the backdrop already")
        XCTAssertEqual(analysis.blue, 80 * 220)
    }

    func testRedsEitherSideOfTheWrapAreOneHue() {
        let image = pixels { x, _ in x < 5 ? (255, 10, 0, 255) : x < 10 ? (255, 0, 10, 255) : (60, 60, 60, 255) }
        XCTAssertEqual(region(image).count, 200)
    }

    func testACoverWithNoColourGlowsWhereItIsLightest() {
        let image = pixels { x, _ in x < 10 ? (30, 30, 30, 255) : (200, 200, 200, 255) }
        let analysis = region(image)
        XCTAssertEqual(analysis.key, ArtworkBassRegion.lightKey)
        XCTAssertEqual(analysis.count, 200)
        XCTAssertEqual(analysis.keys[0], -1)
        XCTAssertEqual(analysis.keys[19], ArtworkBassRegion.lightKey)
    }

    func testAHueOfFewerThanFourPixelsIsNoise() {
        // Grey with three vivid red pixels: they are not a region, and not the lightest grey either.
        let image = pixels { x, y in y == 0 && x < 3 ? (255, 0, 0, 255) : (80, 80, 80, 255) }
        let analysis = region(image)
        XCTAssertEqual(analysis.key, ArtworkBassRegion.lightKey)
        XCTAssertEqual(analysis.count, side * side - 3)
        XCTAssertEqual(analysis.keys[0], -1)
    }

    func testSeeThroughPixelsAreIgnoredAndNothingToGroupIsNil() {
        let clear = pixels { _, _ in (0, 0, 0, 0) }
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: clear, side: side))
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: [0, 0, 0, 255], side: side), "too few bytes for the square")
        let half = pixels { x, _ in x < 10 ? (0, 0, 0, 0) : (200, 40, 40, 255) }
        let analysis = region(half)
        XCTAssertEqual(analysis.keys[0], -1)
        XCTAssertEqual(analysis.count, 200)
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

    func testScoreLikesVividReadableRoomyAndBright() {
        let base = ArtworkBassRegion.score(share: 0.2, saturation: 0.9, brightness: 0.9)
        XCTAssertGreaterThan(base, ArtworkBassRegion.score(share: 0.02, saturation: 0.9, brightness: 0.9), "too little to read")
        XCTAssertGreaterThan(base, ArtworkBassRegion.score(share: 0.9, saturation: 0.9, brightness: 0.9), "already the backdrop")
        XCTAssertGreaterThan(base, ArtworkBassRegion.score(share: 0.2, saturation: 0.3, brightness: 0.9), "washed out")
        XCTAssertGreaterThan(base, ArtworkBassRegion.score(share: 0.2, saturation: 0.9, brightness: 0.25), "dim")
        XCTAssertEqual(ArtworkBassRegion.score(share: 0.2, saturation: 0, brightness: 0.9), 0)
        let whole = ArtworkBassRegion.score(share: 1, saturation: 0.9, brightness: 0.9)
        XCTAssertGreaterThan(whole, 0, "a cover of one hue still glows")
        XCTAssertLessThan(whole, base)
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
        XCTAssertEqual(analysis.key, 0, "red, the first of two equal hues")
        let distances = ArtworkBassRegion.distances(keys: analysis.keys, matching: analysis.key, side: side)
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
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
            UIColor(red: 0, green: 0, blue: 200 / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 20, y: 0, width: 20, height: 40))
        }
        let region = try XCTUnwrap(ArtworkBassRegion.make(from: cover))
        XCTAssertEqual(region.masks.count, ArtworkBassRegion.radii.count)
        for mask in region.masks {
            XCTAssertEqual(mask.cgImage?.width, side)
            XCTAssertEqual(mask.cgImage?.height, side)
        }
        XCTAssertEqual(region.centroid.x, 0.25, accuracy: 0.03, "the red half, on the left")
        XCTAssertEqual(region.centroid.y, 0.5, accuracy: 0.03)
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
        XCTAssertEqual(ArtworkBassPulse.peak(strength: 82 / 255), 0.30 + 0.70 * 82 / 255, accuracy: 1e-6)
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
}
