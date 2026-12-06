import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest
@testable import Downloads

/// Download on a track of the local source: the file is copied into the app and shows up in
/// Downloads, with nothing fetched and the original left alone.
@MainActor
final class LocalCopyDownloadTests: XCTestCase {
    private func original(_ directory: URL, bytes: Int = 3_000) throws -> (url: URL, data: Data) {
        let data = Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 5 &+ 1) })
        let url = directory.appending(path: "Artist/Album/01 - Intro.wav")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return (url, data)
    }

    func testATrackOfTheFolderIsCopiedIntoDownloads() async throws {
        let directory = try makeTemporaryDirectory()
        let (url, data) = try original(directory.appending(path: "Music"))
        let harness = DownloadHarness(root: directory.appending(path: "App"))
        harness.manager.localFile = { _ in url }

        let id = LocalTrack.id(forPath: "Artist/Album/01 - Intro.wav")
        let outcome = harness.manager.download([song(id, title: "Intro", album: "Album")])
        XCTAssertEqual(outcome.queued, 1)
        await harness.manager.waitUntilIdle()

        let saved = try XCTUnwrap(harness.library.savedFileURL(for: id))
        XCTAssertEqual(try Data(contentsOf: saved), data)
        XCTAssertNotEqual(saved, url, "a copy in the app, not the original")
        XCTAssertEqual(try Data(contentsOf: url), data, "the original is untouched")
        XCTAssertNil(harness.manager.active[id])
        XCTAssertTrue(harness.partFiles.isEmpty)
        XCTAssertTrue(harness.resolver.songs.isEmpty, "nothing was resolved: there is nothing to fetch")
        XCTAssertEqual(harness.stub.requests.count, 0)
        // Asked again, it is already there.
        XCTAssertEqual(harness.manager.download([song(id, title: "Intro", album: "Album")]).alreadyDownloaded, 1)
    }

    func testAFileThatIsGoneFailsWithAReasonInsteadOfAYouTubeError() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.manager.localFile = { _ in nil }
        let id = LocalTrack.id(forPath: "Gone/Song.wav")
        harness.manager.enqueue(song(id, title: "Song"))
        await harness.manager.waitUntilIdle()
        guard case .failed(let reason)? = harness.manager.active[id] else { return XCTFail("expected a failure") }
        XCTAssertEqual(reason, "The file is no longer in the music folder")
        XCTAssertNil(harness.library.savedFileURL(for: id))
    }
}
