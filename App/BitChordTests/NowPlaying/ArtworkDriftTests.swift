import SwiftUI
import XCTest
@testable import BitChord

/// The player's moving backdrop: when it stands down, and the four layers' motion.
final class ArtworkDriftTests: XCTestCase {
    func testItIsOnOnlyWhenNothingAsksTheAppToMoveOrBlurLess() {
        func on(
            enabled: Bool = true, reduceAnimation: Bool = false, reduceDynamicBlur: Bool = false,
            legacyMesh: Bool = false, lowPowerMode: Bool = false, offInLowPower: Bool = false
        ) -> Bool {
            ArtworkDriftPolicy.isOn(enabled: enabled, reduceAnimation: reduceAnimation, reduceDynamicBlur: reduceDynamicBlur,
                                    legacyMesh: legacyMesh, lowPowerMode: lowPowerMode, offInLowPower: offInLowPower)
        }
        XCTAssertTrue(on())
        XCTAssertFalse(on(enabled: false), "the setting")
        XCTAssertFalse(on(reduceAnimation: true))
        XCTAssertFalse(on(reduceDynamicBlur: true))
        XCTAssertFalse(on(legacyMesh: true), "the legacy blobs are a backdrop of their own")
        XCTAssertTrue(on(lowPowerMode: true), "Low Power Mode alone does not stop it")
        XCTAssertFalse(on(lowPowerMode: true, offInLowPower: true), "unless the listener asked for that")
        XCTAssertTrue(on(offInLowPower: true), "the choice does nothing while Low Power Mode is off")
    }

    func testFourLayersTwoFixedToTheMiddleAndTwoCirclingIt() {
        let size = CGSize(width: 100, height: 200)
        let middle = CGPoint(x: 50, y: 100)
        let start = ArtworkDriftLayers.at(size: size, time: 0)
        XCTAssertEqual(start.count, 4)
        XCTAssertEqual(start[0].center, middle)
        XCTAssertEqual(start[1].center, middle)
        XCTAssertNotEqual(start[2].center, middle)
        XCTAssertEqual(start[0].edge, 200 * 1.46, accuracy: 0.001, "sized by the longer side")

        let later = ArtworkDriftLayers.at(size: size, time: 10)
        XCTAssertEqual(later[0].center, middle)
        XCTAssertNotEqual(later[2].center, start[2].center, "the outer layer has orbited")
        XCTAssertNotEqual(later[3].center, start[3].center, "the inner layer has orbited")
        XCTAssertGreaterThan(later[0].angle, start[0].angle, "the big layer turns one way")
        XCTAssertLessThan(later[1].angle, start[1].angle, "the second turns the other")
    }

    func testTheOrbitsStayCloseToTheMiddle() {
        let size = CGSize(width: 120, height: 240)
        for time in stride(from: 0.0, through: 120, by: 7) {
            for layer in ArtworkDriftLayers.at(size: size, time: time).dropFirst(2) {
                XCTAssertLessThanOrEqual(abs(layer.center.x - 60), 240 * 0.29 + 0.001)
                XCTAssertLessThanOrEqual(abs(layer.center.y - 120), 240 * 0.29 + 0.001)
            }
        }
    }
}
