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

    func testTheSecondDarkestGroupIsTheRegion() {
        // Left red (brighter), right blue (darker): blue is darkest, so red is the second.
        let image = pixels { x, _ in x < 10 ? (200, 0, 0, 255) : (0, 0, 200, 255) }
        let analysis = try! XCTUnwrap(ArtworkBassRegion.analyse(rgba: image, side: side))
        XCTAssertEqual(analysis.key, (200 >> 5) << 6)
        XCTAssertEqual(analysis.count, 200)
        XCTAssertEqual(analysis.red, 200 * 200)
        XCTAssertEqual(analysis.green, 0)
    }

    func testAGroupOfFewerThanFourPixelsIsNoise() {
        // Black, with three white pixels: only black counts, so the region is black itself.
        let image = pixels { x, y in y == 0 && x < 3 ? (255, 255, 255, 255) : (0, 0, 0, 255) }
        let analysis = try! XCTUnwrap(ArtworkBassRegion.analyse(rgba: image, side: side))
        XCTAssertEqual(analysis.key, 0)
        XCTAssertEqual(analysis.count, side * side - 3)
    }

    func testWithOneGroupBigEnoughItIsTheRegion() {
        let image = pixels { _, _ in (10, 200, 30, 255) }
        XCTAssertEqual(ArtworkBassRegion.analyse(rgba: image, side: side)?.count, side * side)
    }

    func testSeeThroughPixelsAreIgnoredAndNothingToGroupIsNil() {
        let clear = pixels { _, _ in (0, 0, 0, 0) }
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: clear, side: side))
        XCTAssertNil(ArtworkBassRegion.analyse(rgba: [0, 0, 0, 255], side: side), "too few bytes for the square")
        let half = pixels { x, _ in x < 10 ? (0, 0, 0, 0) : (90, 90, 90, 255) }
        let analysis = try! XCTUnwrap(ArtworkBassRegion.analyse(rgba: half, side: side))
        XCTAssertEqual(analysis.keys[0], -1)
        XCTAssertEqual(analysis.count, 200)
    }

    func testMasksGrowFromTheRegionOutward() {
        let image = pixels { x, _ in x < 10 ? (200, 0, 0, 255) : (0, 0, 200, 255) }
        let analysis = try! XCTUnwrap(ArtworkBassRegion.analyse(rgba: image, side: side))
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
        var red: CGFloat = 0
        UIColor(region.color).getRed(&red, green: nil, blue: nil, alpha: nil)
        XCTAssertEqual(red, 200 / 255, accuracy: 0.05, "the red half is the region")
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
