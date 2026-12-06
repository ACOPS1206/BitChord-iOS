import XCTest
@testable import Lyrics

/// The repository's offline switch: with it on, nobody is asked and only what an earlier lookup
/// left on disk is served.
final class OfflineLyricsTests: XCTestCase {
    private let track = LyricsTrack(videoId: "offline-1", title: "Peaches", artist: "Justin Bieber", durationMs: 198_000)
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appending(path: "offline-lyrics-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private struct NoIdentifier: LyricsRecordingIdentifier {
        func identify(_ request: LyricsProviderRequest) async throws -> String? { nil }
    }

    private func repository(_ provider: FakeLyricsProvider, isOffline: Bool) -> LyricsRepository {
        var all = [LyricsSource: any LyricsProvider]()
        for each in LyricsSource.allCases { all[each] = FakeLyricsProvider(lines: nil) }
        all[.lrcLib] = provider
        return LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier(),
                                store: LyricsDiskStore(directory: directory), isOffline: { isOffline })
    }

    func testOfflineModeAsksNoSourceAndServesOnlyWhatAnEarlierLookupLeft() async {
        let earlier = await repository(FakeLyricsProvider(lines: lineSynced("found earlier")), isOffline: false)
            .lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(earlier?.lines.map(\.text), ["found earlier"])

        let network = FakeLyricsProvider(lines: lineSynced("from the network"))
        let offline = repository(network, isOffline: true)
        let kept = await offline.lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(kept?.lines.map(\.text), ["found earlier"])

        let other = LyricsTrack(videoId: "never-looked-up", title: "Other", artist: "Artist", durationMs: 200_000)
        let none = await offline.lyrics(for: other, preferences: LyricsPreferences())
        XCTAssertNil(none)
        XCTAssertEqual(network.calls, 0, "nothing was asked")
    }

    func testOfflineModeStillHonoursLyricsBeingSwitchedOff() async {
        _ = await repository(FakeLyricsProvider(lines: lineSynced("found earlier")), isOffline: false)
            .lyrics(for: track, preferences: LyricsPreferences())
        var off = LyricsPreferences()
        off.syncedLyricsEnabled = false
        let none = await repository(FakeLyricsProvider(lines: nil), isOffline: true).lyrics(for: track, preferences: off)
        XCTAssertNil(none)
    }
}
