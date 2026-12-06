import XCTest
@testable import Downloads

/// A real ZIP made by Python's zipfile: a stored MP3, a deflated FLAC (5200 bytes of "hello world, "),
/// a folder entry, a macOS resource-fork leftover and a UTF-8 name.
final class ZipArchiveTests: XCTestCase {
    private static let sample = "UEsDBBQAAAAAAAAAIQDP0I5HCgAAAAoAAAAbAAAAQXJ0aXN0L0FsYnVtLzAxIC0gSW50cm8ubXAzQUFBQUFBQUFBQVBLAwQUAAAACAAAACEAdQz+FSwAAABQFAAAGwAAAEFydGlzdC9BbGJ1bS8wMiAtIFNvbmcuZmxhY+3HMQ0AIAwAMCsTgCxIdixZsgf7KMBB+zVPVcftqb0iRURERERERERERP55UEsDBBQAAAAAAAAAIQAAAAAAAAAAAAAAAAANAAAAQXJ0aXN0L0FsYnVtL1BLAwQUAAAAAAAAACEAOZz7BgQAAAAEAAAAIAAAAF9fTUFDT1NYL0FydGlzdC8uXzAxIC0gSW50cm8ubXAzanVua1BLAwQUAAAIAAAAACEAgTv4NQQAAAAEAAAAEAAAAFPDtm5nL+2VnOq4gC5tNGF1dGY4UEsBAhQDFAAAAAAAAAAhAM/QjkcKAAAACgAAABsAAAAAAAAAAAAAAIABAAAAAEFydGlzdC9BbGJ1bS8wMSAtIEludHJvLm1wM1BLAQIUAxQAAAAIAAAAIQB1DP4VLAAAAFAUAAAbAAAAAAAAAAAAAACAAUMAAABBcnRpc3QvQWxidW0vMDIgLSBTb25nLmZsYWNQSwECFAMUAAAAAAAAACEAAAAAAAAAAAAAAAAADQAAAAAAAAAAAAAAgAGoAAAAQXJ0aXN0L0FsYnVtL1BLAQIUAxQAAAAAAAAAIQA5nPsGBAAAAAQAAAAgAAAAAAAAAAAAAACAAdMAAABfX01BQ09TWC9BcnRpc3QvLl8wMSAtIEludHJvLm1wM1BLAQIUAxQAAAgAAAAAIQCBO/g1BAAAAAQAAAAQAAAAAAAAAAAAAACAARUBAABTw7ZuZy/tlZzquIAubTRhUEsFBgAAAAAFAAUAWQEAAEcBAAAAAA=="
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "ZipArchiveTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func archive() throws -> ZipArchive {
        let url = scratch.appending(path: "sample.zip")
        try XCTUnwrap(Data(base64Encoded: Self.sample)).write(to: url)
        return try ZipArchive(url: url)
    }

    func testListsTheEntriesWithoutReadingTheirBytes() throws {
        let zip = try archive()
        XCTAssertEqual(zip.entries.map(\.name), [
            "Artist/Album/01 - Intro.mp3", "Artist/Album/02 - Song.flac", "Artist/Album/",
            "__MACOSX/Artist/._01 - Intro.mp3", "Söng/한글.m4a",
        ])
        XCTAssertEqual(zip.entry(named: "Artist/Album/01 - Intro.mp3")?.method, 0)
        XCTAssertEqual(zip.entry(named: "Artist/Album/02 - Song.flac")?.method, 8)
        XCTAssertEqual(zip.entry(named: "Artist/Album/02 - Song.flac")?.size, 5200)
        XCTAssertLessThan(zip.entry(named: "Artist/Album/02 - Song.flac")?.compressedSize ?? .max, 100)
        XCTAssertEqual(zip.entry(named: "Artist/Album/")?.isDirectory, true)
        XCTAssertEqual(zip.entry(named: "Artist/Album/01 - Intro.mp3")?.fileName, "01 - Intro.mp3")
    }

    func testAStoredEntryIsCopiedOut() throws {
        let zip = try archive()
        let out = scratch.appending(path: "out/intro.mp3")
        try zip.extract(try XCTUnwrap(zip.entry(named: "Artist/Album/01 - Intro.mp3")), to: out)
        XCTAssertEqual(try Data(contentsOf: out), Data(repeating: 65, count: 10))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.appendingPathExtension("part").path), "no part file is left")
    }

    func testADeflatedEntryIsInflated() throws {
        let zip = try archive()
        let out = scratch.appending(path: "song.flac")
        try zip.extract(try XCTUnwrap(zip.entry(named: "Artist/Album/02 - Song.flac")), to: out)
        XCTAssertEqual(try Data(contentsOf: out), Data(String(repeating: "hello world, ", count: 400).utf8))
    }

    func testUnicodeNamesSurvive() throws {
        let zip = try archive()
        let entry = try XCTUnwrap(zip.entry(named: "Söng/한글.m4a"))
        let out = scratch.appending(path: "k.m4a")
        try zip.extract(entry, to: out)
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "utf8")
    }

    func testNamesThatClimbOutOfAFolderAreNotSafe() {
        XCTAssertTrue(ZipArchive.isSafe("Artist/Album/01.mp3"))
        XCTAssertFalse(ZipArchive.isSafe("../evil.mp3"))
        XCTAssertFalse(ZipArchive.isSafe("a/../../evil.mp3"))
        XCTAssertFalse(ZipArchive.isSafe("/etc/passwd"))
        XCTAssertFalse(ZipArchive.isSafe(""))
    }

    func testAFileThatIsNotAZipOrIsCutShortFailsCleanly() throws {
        let junk = scratch.appending(path: "junk.zip")
        try Data(repeating: 7, count: 100).write(to: junk)
        XCTAssertThrowsError(try ZipArchive(url: junk)) { XCTAssertEqual($0 as? ZipArchive.Failure, .notAZip) }
        let tiny = scratch.appending(path: "tiny.zip")
        try Data([1, 2, 3]).write(to: tiny)
        XCTAssertThrowsError(try ZipArchive(url: tiny))
        let cut = scratch.appending(path: "cut.zip")
        try XCTUnwrap(Data(base64Encoded: Self.sample)).prefix(400).write(to: cut)
        XCTAssertThrowsError(try ZipArchive(url: cut))
    }
}
