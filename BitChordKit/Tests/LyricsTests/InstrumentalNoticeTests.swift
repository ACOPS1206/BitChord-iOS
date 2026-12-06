import XCTest
@testable import Lyrics

/// "纯音乐，请欣赏" is what the Chinese services answer for a track with no words; it is not lyrics.
final class InstrumentalNoticeTests: XCTestCase {
    private let track = LyricsTrack(videoId: "chirp", title: "Chirp", artist: "C418", durationMs: 186_000)

    func testTheNoticesTheServicesSendAreRecognised() {
        for text in ["纯音乐，请欣赏", "纯音乐, 请欣赏", " 纯音乐 请欣赏 ", "此歌曲为没有填词的纯音乐，请您欣赏", "純音樂，請欣賞",
                     "暂无歌词", "[纯音乐]", "Instrumental"] {
            XCTAssertTrue(InstrumentalNotice.matches(text), text)
        }
    }

    func testRealLinesAreNot() {
        for text in ["", "   ", "Hello darkness, my old friend", "我爱你", "这是一首纯音乐的歌词之外的一段很长很长很长的话"] {
            XCTAssertFalse(InstrumentalNotice.matches(text), text)
        }
    }

    func testAnAnswerOfOnlyNoticesIsNone() {
        XCTAssertTrue(InstrumentalNotice.isOnlyNotice(lineSynced("纯音乐，请欣赏")))
        XCTAssertTrue(InstrumentalNotice.isOnlyNotice(lineSynced("", "纯音乐，请欣赏", "")))
        XCTAssertFalse(InstrumentalNotice.isOnlyNotice(lineSynced("纯音乐，请欣赏", "a real line")))
        XCTAssertFalse(InstrumentalNotice.isOnlyNotice([]))
    }

    func testASourceThatAnswersWithTheNoticeIsAMissAndTheNextIsAsked() async {
        var all = [LyricsSource: any LyricsProvider]()
        for source in LyricsSource.allCases { all[source] = FakeLyricsProvider(lines: nil) }
        all[.lrcLib] = FakeLyricsProvider(lines: lineSynced("纯音乐，请欣赏"))
        let repository = LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier())
        let none = await repository.lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertNil(none)

        all[.betterLyrics] = FakeLyricsProvider(lines: lineSynced("a real line"))
        let next = LyricsRepository(session: StubURLProtocol.session { _ in nil }.0, overrides: all, identifier: NoIdentifier())
        let found = await next.lyrics(for: track, preferences: LyricsPreferences())
        XCTAssertEqual(found?.lines.map(\.text), ["a real line"])
    }

    private struct NoIdentifier: LyricsRecordingIdentifier {
        func identify(_ request: LyricsProviderRequest) async throws -> String? { nil }
    }
}
