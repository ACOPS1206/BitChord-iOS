import os
import XCTest
@testable import AudioDSP

/// The bass beat detector: kicks are heard, silence, steady tones and a switched-off detector are
/// not, a beat rests before the next, and the samples go through untouched.
final class BassOnsetDetectorTests: XCTestCase {

    private let sampleRate = 44_100.0

    /// A clock that advances 1 ms per read, so the number of beats is the number of reads.
    private final class CountingClock: @unchecked Sendable {
        private let reads = OSAllocatedUnfairLock(initialState: UInt64(0))
        var count: UInt64 { reads.withLock { $0 } }
        var clock: BassOnsetDetector.Clock {
            { [self] in reads.withLock { $0 += 1; return $0 } }
        }
    }

    private func detector(_ counting: CountingClock, enabled: Bool = true) -> BassOnsetDetector {
        let detector = BassOnsetDetector(clock: counting.clock)
        detector.configure(sampleRate: sampleRate, channelCount: 2)
        detector.isEnabled = enabled
        return detector
    }

    /// Runs `samples` (interleaved stereo) through `detector` in 512-frame blocks.
    @discardableResult
    private func run(_ samples: [Float], through detector: BassOnsetDetector) -> [Float] {
        let block = AudioBlock(channelCount: 2, capacityFrames: 512)
        var output: [Float] = []
        var frame = 0
        let total = samples.count / 2
        while frame < total {
            let frames = min(512, total - frame)
            DSPTestSignals.fillBlock(block, with: Array(samples[(frame * 2)..<((frame + frames) * 2)]))
            detector.process(block)
            output += DSPTestSignals.contents(of: block)
            frame += frames
        }
        return output
    }

    private func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * sampleRate) * 2)
    }

    /// A 60 Hz thump that dies away, like a kick drum.
    private func kick(amplitude: Float = 0.7, seconds: Double = 0.12) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var samples = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let time = Double(frame) / sampleRate
            let value = amplitude * Float(exp(-time * 18) * sin(2 * Double.pi * 60 * time))
            samples[frame * 2] = value
            samples[frame * 2 + 1] = value
        }
        return samples
    }

    func testKickAfterSilenceIsHeardWithItsStrengthAndTime() {
        let counting = CountingClock()
        let detector = detector(counting)
        XCTAssertNil(detector.latest)
        run(silence(seconds: 0.3) + kick() + silence(seconds: 0.2), through: detector)
        let beat = try? XCTUnwrap(detector.latest)
        XCTAssertNotNil(beat)
        XCTAssertEqual(counting.count, 1, "one kick is one beat")
        XCTAssertEqual(beat?.timeMs, 1, "stamped with the clock's reading")
        XCTAssertGreaterThanOrEqual(beat?.strength ?? 0, 82)
    }

    func testHarderKickReadsStronger() {
        let soft = detector(CountingClock())
        run(silence(seconds: 0.2) + kick(amplitude: 0.05) + silence(seconds: 0.2), through: soft)
        let hard = detector(CountingClock())
        run(silence(seconds: 0.2) + kick(amplitude: 0.9) + silence(seconds: 0.2), through: hard)
        XCTAssertNotNil(hard.latest)
        XCTAssertGreaterThan(hard.latest?.strength ?? 0, soft.latest?.strength ?? 0)
    }

    func testBeatsAreSeparatedByTheirRest() {
        let tooSoon = CountingClock()
        run(silence(seconds: 0.2) + kick(seconds: 0.06) + silence(seconds: 0.01) + kick(seconds: 0.06) + silence(seconds: 0.2),
            through: detector(tooSoon))
        XCTAssertEqual(tooSoon.count, 1, "a second thump 70 ms after the first is the same beat")

        let apart = CountingClock()
        run(silence(seconds: 0.2) + kick(seconds: 0.1) + silence(seconds: 0.4) + kick(seconds: 0.1) + silence(seconds: 0.2),
            through: detector(apart))
        XCTAssertEqual(apart.count, 2, "thumps 0.4 s apart are two beats")
    }

    func testSilenceAndSteadyToneAreNotBeats() {
        let quiet = CountingClock()
        run(silence(seconds: 1), through: detector(quiet))
        XCTAssertEqual(quiet.count, 0)

        // A steady bass tone starts once and then holds: only its attack is a beat.
        let steady = CountingClock()
        let tone = DSPTestSignals.stereoSine(hz: 60, amplitude: 0.5, frames: Int(sampleRate), sampleRate: sampleRate)
        run(tone, through: detector(steady))
        XCTAssertLessThanOrEqual(steady.count, 1)
    }

    func testHighFrequenciesAreNotBeats() {
        let counting = CountingClock()
        let treble = DSPTestSignals.stereoSine(hz: 4_000, amplitude: 0.8, frames: Int(sampleRate), sampleRate: sampleRate)
        run(silence(seconds: 0.2) + treble, through: detector(counting))
        XCTAssertEqual(counting.count, 0)
    }

    func testOffByDefaultAndWhenDisabled() {
        let fresh = BassOnsetDetector()
        fresh.configure(sampleRate: sampleRate, channelCount: 2)
        XCTAssertFalse(fresh.isEnabled)
        run(silence(seconds: 0.2) + kick(), through: fresh)
        XCTAssertNil(fresh.latest)

        let counting = CountingClock()
        let toggled = detector(counting)
        run(silence(seconds: 0.2) + kick() + silence(seconds: 0.2), through: toggled)
        XCTAssertNotNil(toggled.latest)
        toggled.isEnabled = false
        XCTAssertNil(toggled.latest, "turning it off forgets the last beat")
    }

    func testSamplesPassThroughUnchanged() {
        let input = silence(seconds: 0.1) + kick() + DSPTestSignals.stereoSine(hz: 1_000, amplitude: 0.3, frames: 4_410, sampleRate: sampleRate)
        let output = run(input, through: detector(CountingClock()))
        XCTAssertEqual(output, input)
    }

    func testEventPacking() {
        let event = BassOnsetDetector.Event(timeMs: 123_456_789, strength: 200)
        XCTAssertEqual(BassOnsetDetector.Event(packed: event.packed), event)
        XCTAssertNil(BassOnsetDetector.Event(packed: 0))
    }

    func testChainCarriesTheDetectorAndItsStatePassesThroughReset() {
        let chain = DSPChain()
        chain.configure(sampleRate: sampleRate, channelCount: 2)
        chain.bass.isEnabled = true
        var samples = silence(seconds: 0.2) + kick() + silence(seconds: 0.2)
        samples.withUnsafeMutableBufferPointer { buffer in
            chain.process(interleaved: buffer.baseAddress!, frameCount: buffer.count / 2, channelCount: 2)
        }
        XCTAssertNotNil(chain.bass.latest)
        chain.reset()
        XCTAssertNil(chain.bass.latest)
    }

    func testStrengthIsClamped() {
        XCTAssertEqual(BassOnsetDetector.strength(ofPower: 0), 82)
        XCTAssertEqual(BassOnsetDetector.strength(ofPower: 1), 255)
    }
}
