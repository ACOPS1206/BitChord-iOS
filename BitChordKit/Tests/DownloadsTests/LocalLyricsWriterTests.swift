import XCTest
@testable import Downloads

final class LocalLyricsWriterTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "LocalLyricsWriterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testTheLyricsFileSitsBesideTheSong() {
        XCTAssertEqual(LocalLyricsWriter.lrcPath(for: "Artist/Album/01 - Song.flac"), "Artist/Album/01 - Song.lrc")
        XCTAssertEqual(LocalLyricsWriter.lrcPath(for: "Song.v2.mp3"), "Song.v2.lrc")
    }

    func testAFolderGetsALrcBesideEachSongAndKeepsOnesThatExist() throws {
        let album = scratch.appending(path: "Artist/Album")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: album.appending(path: "02 - Two.lrc"))

        let written = try LocalLyricsWriter.write([
            (path: "Artist/Album/01 - One.mp3", lrc: "[00:01.00]one"),
            (path: "Artist/Album/02 - Two.mp3", lrc: "[00:01.00]two"),
        ], intoFolder: scratch)
        XCTAssertEqual(written, 1)
        XCTAssertEqual(try String(contentsOf: album.appending(path: "01 - One.lrc"), encoding: .utf8), "[00:01.00]one")
        XCTAssertEqual(try String(contentsOf: album.appending(path: "02 - Two.lrc"), encoding: .utf8), "mine", "an existing .lrc is never replaced")
    }

    func testAFolderThatCannotBeWrittenToSaysSo() {
        let missing = scratch.appending(path: "nowhere")
        XCTAssertThrowsError(try LocalLyricsWriter.write([(path: "a/b.mp3", lrc: "x")], intoFolder: missing)) {
            XCTAssertEqual($0 as? LocalLyricsWriter.Failure, .notWritable)
        }
    }

    func testOnlyAFolderOrAPlainTarTakesLyricsFiles() {
        XCTAssertTrue(LocalLyricsWriter.supports(kind: .folder, archiveName: nil))
        XCTAssertTrue(LocalLyricsWriter.supports(kind: .archive, archiveName: "Music.TAR"))
        XCTAssertFalse(LocalLyricsWriter.supports(kind: .archive, archiveName: "Music.zip"))
        XCTAssertFalse(LocalLyricsWriter.supports(kind: .archive, archiveName: "Music.tar.gz"))
        XCTAssertFalse(LocalLyricsWriter.supports(kind: .archive, archiveName: "Music.tgz"))
    }

    func testATarGetsLrcEntriesNextToItsSongs() throws {
        let url = scratch.appending(path: "music.tar")
        try XCTUnwrap(Data(base64Encoded: TarArchiveTests.plain)).write(to: url)
        let written = try LocalLyricsWriter.write([
            (path: "Artist/Album/01 - Intro.mp3", lrc: "[00:01.00]intro"),
            (path: "Artist/Album/02 - Song.flac", lrc: "[00:02.00]song"),
        ], intoTar: url)
        XCTAssertEqual(written, 2)
        let tar = try TarArchive(url: url)
        XCTAssertNotNil(tar.entry(named: "Artist/Album/01 - Intro.lrc"))
        XCTAssertNotNil(tar.entry(named: "Artist/Album/02 - Song.lrc"))
        XCTAssertEqual(try LocalLyricsWriter.write([(path: "Artist/Album/01 - Intro.mp3", lrc: "again")], intoTar: url), 0)
    }

    func testAGzippedTarIsRefused() throws {
        let url = scratch.appending(path: "music.tar.gz")
        try XCTUnwrap(Data(base64Encoded: TarArchiveTests.gzipped)).write(to: url)
        XCTAssertThrowsError(try LocalLyricsWriter.write([(path: "a.mp3", lrc: "x")], intoTar: url)) {
            XCTAssertEqual($0 as? LocalLyricsWriter.Failure, .unsupportedArchive)
        }
    }
}
