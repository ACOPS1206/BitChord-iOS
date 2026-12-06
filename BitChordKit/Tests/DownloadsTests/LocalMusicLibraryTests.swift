import BitChordCore
import XCTest
@testable import Downloads

final class LocalMusicLibraryTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "LocalMusicLibraryTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Naming

    func testNamesAreReadFromThePath() {
        let a = LocalNaming.guess(path: "Radiohead/OK Computer/03 - Subterranean Homesick Alien.flac")
        XCTAssertEqual(a.artist, "Radiohead")
        XCTAssertEqual(a.album, "OK Computer")
        XCTAssertEqual(a.trackNumber, 3)
        XCTAssertNil(a.discNumber)
        XCTAssertEqual(a.title, "Subterranean Homesick Alien")

        let b = LocalNaming.guess(path: "Artist/Album/2-05 Title.mp3")
        XCTAssertEqual(b.discNumber, 2)
        XCTAssertEqual(b.trackNumber, 5)
        XCTAssertEqual(b.title, "Title")

        let c = LocalNaming.guess(path: "Album Only/07. Seven.m4a")
        XCTAssertNil(c.artist)
        XCTAssertEqual(c.album, "Album Only")
        XCTAssertEqual(c.trackNumber, 7)

        let d = LocalNaming.guess(path: "Someone - A Song.mp3")
        XCTAssertEqual(d.artist, "Someone")
        XCTAssertEqual(d.title, "A Song")
        XCTAssertNil(d.album)

        // A title that merely starts with a number keeps it when nothing follows the number.
        XCTAssertEqual(LocalNaming.guess(path: "1979.mp3").title, "1979")
    }

    // MARK: Scanning an archive

    private func tarArchive() throws -> MusicArchive {
        let url = scratch.appending(path: "music.tar")
        try XCTUnwrap(Data(base64Encoded: TarArchiveTests.plain)).write(to: url)
        return try MusicArchive.open(url: url)
    }

    func testAnArchiveIsIndexedFromItsTableOfContents() throws {
        let archive = try tarArchive()
        let index = LocalFolderScanner.scan(archive: archive, name: "music", artDirectory: scratch.appending(path: "art"))
        XCTAssertEqual(index.kind, .archive)
        XCTAssertEqual(index.tracks.count, 4)
        let intro = try XCTUnwrap(index.tracks.first { $0.title == "Intro" })
        XCTAssertEqual(intro.artist, "Artist")
        XCTAssertEqual(intro.album, "Album")
        XCTAssertEqual(intro.trackNumber, 1)
        XCTAssertEqual(intro.size, 10)
        XCTAssertEqual(intro.id, LocalTrack.id(forPath: "Artist/Album/01 - Intro.mp3"))
        let loose = try XCTUnwrap(index.tracks.first { $0.title == "한글" })
        XCTAssertEqual(loose.artist, "Unknown Artist")
        XCTAssertEqual(loose.album, "Söng")
    }

    // MARK: The catalogue

    private func tracks() -> [LocalTrack] {
        func track(_ path: String, _ title: String, _ artist: String, _ album: String, _ number: Int?, disc: Int? = nil, modified: Int64 = 0, art: String? = nil) -> LocalTrack {
            LocalTrack(id: LocalTrack.id(forPath: path), path: path, title: title, artist: artist, albumArtist: artist, album: album,
                       trackNumber: number, discNumber: disc, durationMs: 200_000, size: 1_000, modified: modified, artKey: art)
        }
        return [
            track("Zed/Second/02 B.mp3", "B Side", "Zed", "Second", 2, modified: 20, art: "cover2"),
            track("Zed/Second/01 A.mp3", "A Side", "Zed", "Second", 1, modified: 30, art: "cover2"),
            track("Zed/Second/1-01 Disc.mp3", "Second Disc", "Zed", "Second", 1, disc: 2, modified: 10, art: "cover2"),
            track("Ann/First/01 Hello.mp3", "Hello", "Ann", "First", 1, modified: 5),
            track("Ann/First/02 Éclair.mp3", "Éclair", "Ann", "First", 2, modified: 5),
        ]
    }

    private func library(root: URL? = URL(fileURLWithPath: "/Music"), kind: LocalFolderIndex.Kind = .folder) -> LocalMusicLibrary {
        LocalMusicLibrary(index: LocalFolderIndex(kind: kind, name: "Music", tracks: tracks()), root: root,
                          artDirectory: URL(fileURLWithPath: "/art"), unpackDirectory: URL(fileURLWithPath: "/Unpacked"))
    }

    func testAnAlbumPageIsInDiscAndTrackOrder() throws {
        let library = library()
        XCTAssertEqual(library.albumCount, 2)
        XCTAssertEqual(library.artistCount, 2)
        let page = try XCTUnwrap(library.songPage(browseId: LocalMusicLibrary.BrowseID.album(LocalFolderScanner.albumKey("Zed", "Second"))))
        XCTAssertEqual(page.title, "Second")
        XCTAssertEqual(page.subtitle, "Album • Zed")
        XCTAssertEqual(page.songs.map(\.title), ["A Side", "B Side", "Second Disc"])
        XCTAssertEqual(page.thumbnailUrl, "file:///art/cover2.jpg")
    }

    func testARowNamesItsFileOrWhereItWillBeUnpacked() throws {
        let song = try XCTUnwrap(library().song(forID: LocalTrack.id(forPath: "Ann/First/01 Hello.mp3")))
        XCTAssertEqual(song.localUri, "file:///Music/Ann/First/01%20Hello.mp3")
        XCTAssertEqual(song.durationText, "3:20")
        let archived = try XCTUnwrap(library(root: nil, kind: .archive).song(forID: LocalTrack.id(forPath: "Ann/First/01 Hello.mp3")))
        XCTAssertEqual(archived.localUri, "file:///Unpacked/\(LocalNaming.hash(archived.videoId)).mp3")
    }

    func testArtistPageListsTheirAlbums() throws {
        let library = library()
        let page = try XCTUnwrap(library.artistPage(browseId: LocalMusicLibrary.BrowseID.artist(LocalMusicLibrary.artistKey("Ann"))))
        XCTAssertEqual(page.name, "Ann")
        XCTAssertEqual(page.songs.map(\.title), ["Hello", "Éclair"])
        XCTAssertEqual(page.sections.first?.items.map(\.title), ["First"])
        XCTAssertEqual(library.allSongs(browseId: LocalMusicLibrary.BrowseID.artist(LocalMusicLibrary.artistKey("Zed"))).count, 3)
        XCTAssertNil(library.artistPage(browseId: "localfolder:artist:nope"))
    }

    func testSearchIgnoresCaseAndAccents() {
        let library = library()
        XCTAssertEqual(library.search(query: "eclair", filter: .songs).count, 1)
        XCTAssertEqual(library.search(query: "ZED", filter: .artists).count, 1)
        XCTAssertEqual(library.search(query: "second", filter: .albums).count, 1)
        let mixed = library.search(query: "second", filter: .all)
        if case .topTrack = mixed.first { } else { XCTFail("the first hit is the top track") }
        XCTAssertTrue(library.search(query: "   ", filter: .all).isEmpty)
        XCTAssertEqual(library.suggestions(for: "he"), ["Hello"])
    }

    func testHomeAndLibraryShelves() {
        let library = library()
        XCTAssertEqual(library.home().map(\.title), ["Recently added", "Albums to explore", "Songs"])
        XCTAssertEqual(library.library().shelves.map(\.title), ["Albums", "Artists", "Songs"])
        XCTAssertEqual(library.shelfItems(browseId: LocalMusicLibrary.ShelfID.albums).map(\.title), ["First", "Second"])
        XCTAssertEqual(library.shelfItems(browseId: LocalMusicLibrary.ShelfID.recentAlbums).map(\.title), ["Second", "First"])
        XCTAssertEqual(library.shelfItems(browseId: LocalMusicLibrary.ShelfID.songs).count, 5)
        XCTAssertTrue(LocalMusicLibrary.BrowseID.isLocalFolder("VLlocalfolder:album:abc"))
        XCTAssertFalse(LocalMusicLibrary.BrowseID.isLocalFolder("local:downloads"))
    }

    // MARK: The unpack cache

    func testAnArchiveTrackIsUnpackedOnceAndKept() async throws {
        let archive = try tarArchive()
        let index = LocalFolderScanner.scan(archive: archive, name: "music", artDirectory: scratch.appending(path: "art"))
        let intro = try XCTUnwrap(index.tracks.first { $0.title == "Intro" })
        let cache = LocalArchiveCache(directory: scratch.appending(path: "cache"))
        let first = try await cache.file(for: intro, in: archive)
        XCTAssertEqual(try Data(contentsOf: first), Data(repeating: UInt8(ascii: "A"), count: 10))
        let again = try await cache.file(for: intro, in: archive)
        XCTAssertEqual(first, again)
        let usage = await cache.usage()
        XCTAssertEqual(usage, 10)
    }

    func testTheLeastRecentlyPlayedTrackLeavesWhenOverTheLimit() async throws {
        let archive = try tarArchive()
        let index = LocalFolderScanner.scan(archive: archive, name: "music", artDirectory: scratch.appending(path: "art"))
        let intro = try XCTUnwrap(index.tracks.first { $0.title == "Intro" })   // 10 bytes
        let song = try XCTUnwrap(index.tracks.first { $0.title == "Song" })     // 5200 bytes
        let cache = LocalArchiveCache(directory: scratch.appending(path: "cache"), limit: 5_205)
        let introFile = try await cache.file(for: intro, in: archive)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: introFile.path(percentEncoded: false))
        let songFile = try await cache.file(for: song, in: archive)
        // 5,210 bytes held against a limit of 5,205: the one played longer ago goes, the new one stays.
        XCTAssertTrue(FileManager.default.fileExists(atPath: songFile.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: introFile.path(percentEncoded: false)))
    }

    func testATrackBiggerThanTheLimitStillPlays() async throws {
        let archive = try tarArchive()
        let index = LocalFolderScanner.scan(archive: archive, name: "music", artDirectory: scratch.appending(path: "art"))
        let song = try XCTUnwrap(index.tracks.first { $0.title == "Song" })
        let cache = LocalArchiveCache(directory: scratch.appending(path: "cache"), limit: 100)
        let file = try await cache.file(for: song, in: archive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }
}
