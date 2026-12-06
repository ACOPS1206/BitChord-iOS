import XCTest
@testable import Lyrics

/// Lyrics kept on purpose for offline: a shelf the cache's pruning never touches, listed with
/// the track's name, refreshed in place, and shown even after their source is unticked.
final class PinnedLyricsTests: XCTestCase {
    private let track = LyricsTrack(videoId: "pinned-1", title: "Peaches", artist: "Justin Bieber", durationMs: 198_000)
    private var directory: URL!
    private var store: LyricsDiskStore!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appending(path: "pinned-lyrics-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = LyricsDiskStore(directory: directory.appending(path: "Lyrics"), pinnedDirectory: directory.appending(path: "Saved"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func repository(_ lines: [LyricLine]?, source: LyricsSource = .betterLyrics) -> LyricsRepository {
        var all = [LyricsSource: any LyricsProvider]()
        for each in LyricsSource.allCases { all[each] = FakeLyricsProvider(lines: nil) }
        all[source] = FakeLyricsProvider(lines: lines)
        return LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier(), store: store)
    }

    func testPinningKeepsTheLyricsAndListsThemWithTheTracksName() async throws {
        let online = repository(wordSynced("kept on purpose"))
        let outcome = await online.pinLyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(outcome, .saved(.betterLyrics))
        XCTAssertTrue(online.isLyricsPinned(track.videoId))

        let listed = try XCTUnwrap(online.pinnedLyrics().first)
        XCTAssertEqual(listed.videoId, track.videoId)
        XCTAssertEqual(listed.title, "Peaches")
        XCTAssertEqual(listed.artist, "Justin Bieber")
        XCTAssertTrue(listed.isWordSynced)
        XCTAssertGreaterThan(listed.bytes, 0)
    }

    func testAPinnedTrackStillHasItsLyricsWhenNothingAnswers() async {
        _ = await repository(wordSynced("kept on purpose")).pinLyrics(for: track, preferences: LyricsPreferences())
        let offline = await repository(nil).lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(offline?.lines.map(\.text), ["kept on purpose"])
    }

    func testPinnedLyricsShowEvenWhenTheirSourceHasBeenUntickedButNotWhenLyricsAreOff() async {
        _ = await repository(wordSynced("kept on purpose")).pinLyrics(for: track, preferences: LyricsPreferences())

        var withoutIt = LyricsPreferences()
        withoutIt.enabledSources.remove(.betterLyrics)
        let stillThere = await repository(nil).lyrics(for: track, preferences: withoutIt)
        XCTAssertEqual(stillThere?.source, .betterLyrics, "asked for by name, so shown")

        var off = LyricsPreferences()
        off.syncedLyricsEnabled = false
        let none = await repository(nil).lyrics(for: track, preferences: off)
        XCTAssertNil(none, "lyrics switched off stay off")
    }

    func testACachedTrackIsNotSavedAndUntickingItsSourceHidesIt() async {
        _ = await repository(wordSynced("just cached")).lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertFalse(store.isPinned(track.videoId))
        XCTAssertTrue(store.pinned().isEmpty)

        var withoutIt = LyricsPreferences()
        withoutIt.enabledSources.remove(.betterLyrics)
        let hidden = await repository(nil).lyrics(for: track, preferences: withoutIt)
        XCTAssertNil(hidden)
    }

    func testALaterLookupRefreshesThePinnedLinesInPlaceKeepingTheNameAndDate() async throws {
        let first = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(store.pin(LyricsResult(source: .lrcLib, lines: lineSynced("old")), videoId: track.videoId, title: "Peaches", artist: "Justin Bieber", now: first))

        let refreshed = await repository(lineSynced("new"), source: .lrcLib).lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(refreshed?.lines.map(\.text), ["new"])
        XCTAssertEqual(store.load(track.videoId)?.lines.map(\.text), ["new"])
        let listed = try XCTUnwrap(store.pinned().first)
        XCTAssertEqual(listed.title, "Peaches")
        XCTAssertEqual(listed.savedAt, first)
        XCTAssertEqual(store.pinned().count, 1)
    }

    func testPruningTheCacheNeverTakesASavedTrack() throws {
        XCTAssertTrue(store.pin(LyricsResult(source: .lrcLib, lines: lineSynced("saved")), videoId: "saved", title: "T", artist: "A"))
        for index in 0..<(LyricsDiskStore.limit + 5) {
            store.save(LyricsResult(source: .lrcLib, lines: lineSynced("cached \(index)")), for: "cached-\(index)")
        }
        store.prune()
        let cached = try FileManager.default.contentsOfDirectory(at: directory.appending(path: "Lyrics"), includingPropertiesForKeys: nil)
        XCTAssertLessThanOrEqual(cached.count, LyricsDiskStore.limit, "the cache is pruned (a background prune may have got there first)")
        XCTAssertEqual(store.load("saved")?.lines.map(\.text), ["saved"])
    }

    func testUnpinningForgetsTheLyricsAndAnEmptyAnswerIsNotSaved() async {
        let repo = repository(lineSynced("here"), source: .lrcLib)
        _ = await repo.pinLyrics(for: track, preferences: LyricsPreferences())
        repo.unpinLyrics(track.videoId)
        XCTAssertFalse(repo.isLyricsPinned(track.videoId))
        XCTAssertNil(store.load(track.videoId))

        let nothing = await repository(nil).pinLyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(nothing, .notFound)
        XCTAssertFalse(store.isPinned(track.videoId))
        XCTAssertFalse(store.pin(LyricsResult(source: .lrcLib, lines: []), videoId: "empty", title: "", artist: ""))
    }

    func testPinningNeedsADiskStoreAndLyricsSwitchedOn() async {
        let storeless = LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: [.lrcLib: FakeLyricsProvider(lines: lineSynced("x"))], identifier: NoIdentifier())
        let withoutStore = await storeless.pinLyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(withoutStore, .unavailable)

        var off = LyricsPreferences()
        off.syncedLyricsEnabled = false
        let switchedOff = await repository(lineSynced("x")).pinLyrics(for: track, preferences: off)
        XCTAssertEqual(switchedOff, .unavailable)
    }

    func testTheNewestSavedComesFirstAndUnpinAllEmptiesTheShelf() {
        store.pin(LyricsResult(source: .lrcLib, lines: lineSynced("a")), videoId: "a", title: "A", artist: "x", now: Date(timeIntervalSince1970: 1))
        store.pin(LyricsResult(source: .lrcLib, lines: lineSynced("b")), videoId: "b", title: "B", artist: "x", now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(store.pinned().map(\.videoId), ["b", "a"])
        store.unpinAll()
        XCTAssertTrue(store.pinned().isEmpty)
        XCTAssertNil(store.load("a"))
    }

    func testOfflineModeAsksNoSourceAndServesOnlyWhatIsSaved() async {
        _ = await repository(wordSynced("kept on purpose")).pinLyrics(for: track, preferences: LyricsPreferences())

        let network = FakeLyricsProvider(lines: lineSynced("from the network"))
        var all = [LyricsSource: any LyricsProvider]()
        for each in LyricsSource.allCases { all[each] = FakeLyricsProvider(lines: nil) }
        all[.lrcLib] = network
        let offline = LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier(),
                                       store: store, isOffline: { true })

        let kept = await offline.lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(kept?.lines.map(\.text), ["kept on purpose"])
        let other = LyricsTrack(videoId: "never-saved", title: "Other", artist: "Artist", durationMs: 200_000)
        let none = await offline.lyrics(for: other, preferences: LyricsPreferences())
        XCTAssertNil(none)
        XCTAssertEqual(network.calls, 0, "nothing was asked")
    }

    private struct NoIdentifier: LyricsRecordingIdentifier {
        func identify(_ request: LyricsProviderRequest) async throws -> String? { nil }
    }
}
