import XCTest
import BitChordCore
@testable import Downloads

final class ZipStagingTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "ZipStagingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func file(_ name: String, bytes: Int = 4) throws -> URL {
        let url = scratch.appending(path: name)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    private func song(_ id: String, _ title: String, _ artist: String) -> Song {
        Song(videoId: id, title: title, artist: artist)
    }

    private func names(in root: URL) throws -> [String] {
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        var found: [String] = []
        while let url = walker?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            found.append(String(url.path.dropFirst(root.path.count + 1)))
        }
        return found.sorted()
    }

    func testFilesAreNamedArtistDashTitle() throws {
        let root = scratch.appending(path: "out")
        let result = try ZipStaging.stage([
            .init(song: song("a", "Peaches", "Justin Bieber"), file: try file("1.m4a"))
        ], in: root)
        XCTAssertEqual(result.staged, 1)
        XCTAssertEqual(try names(in: root), ["Justin Bieber - Peaches.m4a"])
    }

    func testTwoSongsWithTheSameNameDoNotOverwriteEachOther() throws {
        let root = scratch.appending(path: "out")
        let result = try ZipStaging.stage([
            .init(song: song("a", "Intro", "Band"), file: try file("1.m4a")),
            .init(song: song("b", "intro", "BAND"), file: try file("2.m4a")),
        ], in: root)
        XCTAssertEqual(result.staged, 2)
        XCTAssertEqual(try names(in: root).count, 2)
        XCTAssertTrue(try names(in: root).contains { $0.hasSuffix("(2).m4a") })
    }

    func testAFolderKeepsAReleaseTogether() throws {
        let root = scratch.appending(path: "out")
        try ZipStaging.stage([
            .init(song: song("a", "One", "Band"), file: try file("1.flac"), folder: "Album: Live/Take"),
            .init(song: song("b", "Two", "Band"), file: try file("2.flac"), folder: "Album: Live/Take"),
        ], in: root)
        XCTAssertEqual(try names(in: root), ["Album Live Take/Band - One.flac", "Album Live Take/Band - Two.flac"])
    }

    func testLyricsGoBesideTheirSongAsAnLrcWithTheSameName() throws {
        let root = scratch.appending(path: "out")
        let result = try ZipStaging.stage([
            .init(song: song("a", "Peaches", "Justin Bieber"), file: try file("1.m4a"), lyrics: "[00:01.00]hello"),
            .init(song: song("b", "Peaches", "Justin Bieber"), file: try file("2.m4a"), lyrics: "[00:02.00]again"),
            .init(song: song("c", "No Words", "Band"), file: try file("3.mp3")),
            .init(song: song("d", "Blank", "Band"), file: try file("4.mp3"), lyrics: ""),
        ], in: root)
        XCTAssertEqual(result.staged, 4)
        XCTAssertEqual(result.lyricFiles, 2)
        XCTAssertEqual(try names(in: root), [
            "Band - Blank.mp3", "Band - No Words.mp3",
            "Justin Bieber - Peaches (2).lrc", "Justin Bieber - Peaches (2).m4a",
            "Justin Bieber - Peaches.lrc", "Justin Bieber - Peaches.m4a",
        ])
        XCTAssertEqual(try String(contentsOf: root.appending(path: "Justin Bieber - Peaches (2).lrc"), encoding: .utf8), "[00:02.00]again")
    }

    func testDeletingASongTakesItsLyricsSidecarToo() throws {
        let store = DownloadStore(root: scratch.appending(path: "store"))
        let song = store.tracksDirectory.appending(path: "Band - Title.mp3")
        try FileManager.default.createDirectory(at: store.tracksDirectory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4).write(to: song)
        let sidecar = DownloadStore.lyricsSidecar(for: song)
        try "[00:01.00]hi".write(to: sidecar, atomically: true, encoding: .utf8)
        XCTAssertEqual(sidecar.lastPathComponent, "Band - Title.lrc")
        store.delete(relativePath: "\(DownloadStore.tracksFolder)/Band - Title.mp3")
        XCTAssertFalse(FileManager.default.fileExists(atPath: song.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
    }

    func testAMissingFileIsSkippedNotFatal() throws {
        let root = scratch.appending(path: "out")
        let result = try ZipStaging.stage([
            .init(song: song("a", "Gone", "Band"), file: scratch.appending(path: "nope.m4a")),
            .init(song: song("b", "Here", "Band"), file: try file("2.m4a", bytes: 10)),
        ], in: root)
        XCTAssertEqual(result.staged, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.bytes, 10)
    }
}
