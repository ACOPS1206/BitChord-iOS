import XCTest
import BitChordCore
@testable import Downloads

/// Streamed songs becoming downloads on their own: when they are worth keeping, what is deleted
/// when the space runs out, and what is never touched.
@MainActor
final class AutoKeepTests: XCTestCase {
    /// A world the keeper acts on: what is on disk, what is queued, the clock and the rules.
    private final class World {
        var rules = AutoKeepRules(isOn: true, capBytes: 1_000, playsToKeep: 3, keepsLikedAtOnce: true)
        var saved: [String: Int64] = [:]
        var inFlight: Set<String> = []
        var enqueued: [String] = []
        var removed: [String] = []
        var online = true
        var playing: Set<String> = []
        var local: Set<String> = []
        var clock = Date(timeIntervalSince1970: 1_000)

        /// A download that lands: the file appears with `size` bytes.
        func finish(_ id: String, size: Int64) {
            inFlight.remove(id)
            saved[id] = size
        }

        func keeper(store: JSONFileStore? = nil) -> AutoKeeper {
            AutoKeeper(store: store, hooks: AutoKeeper.Hooks(
                rules: { self.rules },
                isEligible: { !self.local.contains($0.videoId) },
                isSaved: { self.saved[$0] != nil },
                isInFlight: { self.inFlight.contains($0) },
                canDownloadNow: { self.online },
                enqueue: { self.enqueued.append($0.videoId); self.inFlight.insert($0.videoId) },
                sizeOf: { self.saved[$0] },
                remove: { ids in self.removed += ids; ids.forEach { self.saved[$0] = nil } },
                protected: { self.playing },
                now: { self.clock }
            ))
        }
    }

    func testASongIsKeptOnceItHasBeenHeardEnoughTimes() {
        let world = World()
        let keeper = world.keeper()
        keeper.listened(song("a"))
        keeper.listened(song("a"))
        XCTAssertTrue(world.enqueued.isEmpty, "two plays are not enough")
        keeper.listened(song("a"))
        XCTAssertEqual(world.enqueued, ["a"])
        XCTAssertEqual(keeper.kept.map(\.videoId), ["a"])
    }

    func testALikedSongIsKeptAtOnceUnlessThatIsTurnedOff() {
        let world = World()
        let keeper = world.keeper()
        keeper.liked(song("a"))
        XCTAssertEqual(world.enqueued, ["a"])

        world.rules.keepsLikedAtOnce = false
        keeper.liked(song("b"))
        XCTAssertEqual(world.enqueued, ["a"])
    }

    func testNothingHappensWhileSwitchedOff() {
        let world = World()
        world.rules.isOn = false
        let keeper = world.keeper()
        for _ in 0..<5 { keeper.listened(song("a")) }
        keeper.liked(song("a"))
        XCTAssertTrue(world.enqueued.isEmpty)
        XCTAssertTrue(keeper.kept.isEmpty)
    }

    func testASongAlreadyOnTheDeviceOrAFileIsNeverCountedOrDeleted() {
        let world = World()
        world.saved["mine"] = 400
        world.local = ["file"]
        let keeper = world.keeper()
        for _ in 0..<5 { keeper.listened(song("mine")); keeper.listened(song("file")) }
        keeper.liked(song("mine"))
        XCTAssertTrue(world.enqueued.isEmpty)
        world.rules.capBytes = 1
        XCTAssertEqual(keeper.settle(), [], "the user's own download is not the keeper's to delete")
    }

    func testNothingIsStartedWithoutAConnectionAndTheCountSurvivesUntilThereIsOne() {
        let world = World()
        world.online = false
        let keeper = world.keeper()
        for _ in 0..<3 { keeper.listened(song("a")) }
        XCTAssertTrue(world.enqueued.isEmpty)
        world.online = true
        keeper.listened(song("a"))
        XCTAssertEqual(world.enqueued, ["a"], "the fourth play finds the connection back")
    }

    func testWhenOverTheLimitTheSongHeardLongestAgoGoesFirstAndWhatIsPlayingStays() {
        let world = World()
        let keeper = world.keeper()
        for (index, id) in ["old", "middle", "new"].enumerated() {
            world.clock = Date(timeIntervalSince1970: 1_000 + Double(index) * 100)
            keeper.liked(song(id))
            world.finish(id, size: 400)
        }
        // 1,200 bytes against a limit of 1,000: one must go.
        XCTAssertEqual(keeper.settle(), ["old"])
        XCTAssertEqual(world.removed, ["old"])
        XCTAssertEqual(Set(keeper.kept.map(\.videoId)), ["middle", "new"])

        // Hearing "middle" again makes "new" the one heard longest ago, but "new" is playing, so
        // it is passed over and "middle" goes instead.
        world.clock = Date(timeIntervalSince1970: 2_000)
        keeper.listened(song("middle"))
        world.rules.capBytes = 500
        world.playing = ["new"]
        XCTAssertEqual(keeper.settle(), ["middle"], "what is playing is passed over")
    }

    func testASongWhoseDownloadNeverLandedIsForgottenButOneStillRunningIsNot() {
        let world = World()
        let keeper = world.keeper()
        keeper.liked(song("fails"))
        keeper.liked(song("runs"))
        world.inFlight.remove("fails")
        keeper.settle()
        XCTAssertEqual(keeper.kept.map(\.videoId), ["runs"])
    }

    func testReleasingKeepsTheFileButStopsManagingIt() {
        let world = World()
        let keeper = world.keeper()
        keeper.liked(song("a"))
        world.finish("a", size: 900)
        keeper.release("a")
        world.rules.capBytes = 1
        XCTAssertEqual(keeper.settle(), [])
        XCTAssertNotNil(world.saved["a"])
    }

    func testDiscardingDeletesTheFileAndEverythingCanBeDiscarded() {
        let world = World()
        let keeper = world.keeper()
        keeper.liked(song("a"))
        keeper.liked(song("b"))
        world.finish("a", size: 10)
        world.finish("b", size: 10)
        keeper.discard("a")
        XCTAssertEqual(world.removed, ["a"])
        keeper.discardAll()
        XCTAssertEqual(Set(world.removed), ["a", "b"])
        XCTAssertTrue(keeper.kept.isEmpty)
    }

    func testTheLedgerSurvivesARelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "autokeep-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let world = World()
        let first = world.keeper(store: JSONFileStore(directory: directory))
        first.listened(song("counted"))
        first.liked(song("kept"))

        let second = world.keeper(store: JSONFileStore(directory: directory))
        XCTAssertEqual(second.kept.map(\.videoId), ["kept"])
        second.listened(song("counted"))
        second.listened(song("counted"))
        XCTAssertEqual(world.enqueued.last, "counted", "the first play was remembered, so the third is the one")
    }

    func testPolicyEvictionsSkipUnsizedSongsAndStopAsSoonAsTheRestFit() {
        let kept = ["a", "b", "c"].enumerated().map {
            AutoKeepLedger.Kept(videoId: $1, title: $1, artist: "", keptAt: Date(timeIntervalSince1970: Double($0)), lastPlayedAt: Date(timeIntervalSince1970: Double($0)))
        }
        XCTAssertEqual(AutoKeepPolicy.evictions(kept: kept, sizes: ["a": 300, "b": 300, "c": 300], capBytes: 900), [])
        XCTAssertEqual(AutoKeepPolicy.evictions(kept: kept, sizes: ["a": 300, "b": 300, "c": 300], capBytes: 700), ["a"])
        XCTAssertEqual(AutoKeepPolicy.evictions(kept: kept, sizes: ["a": 0, "b": 600, "c": 600], capBytes: 700), ["b"], "a has no file, so it frees nothing")
    }
}
