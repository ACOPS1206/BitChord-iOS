import BitChordCore
import BitChordTestSupport
import XCTest
@testable import NetworkLibrary

// Jellyfin is iOS-only (Android has no Jellyfin source), so these tests pin the behaviour of the
// client against the API as Jellyfin documents it, over stubbed HTTP.

private func authJSON(token: String = "tok", user: String = "user-1") -> String {
    #"{"User":{"Id":"\#(user)","Name":"me"},"AccessToken":"\#(token)","ServerId":"srv"}"#
}

private func itemJSON(_ id: String, name: String = "Song", extra: String = "") -> String {
    #"{"Id":"\#(id)","Name":"\#(name)","Type":"Audio"\#(extra)}"#
}

private func itemsJSON(_ items: [String], total: Int) -> String {
    #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total),"StartIndex":0}"#
}

private func queryValue(_ request: URLRequest, _ name: String) -> String? {
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
        .queryItems?.first { $0.name == name }?.value
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    @discardableResult func next() -> Int { lock.withLock { value += 1; return value } }
    var count: Int { lock.withLock { value } }
}

final class JellyfinConfigTests: XCTestCase {
    func testAnAddressIsNormalisedLikeTheOtherServers() {
        XCTAssertEqual(JellyfinConfig.normalizeUrl("  jf.example.com/  "), "https://jf.example.com")
        XCTAssertEqual(JellyfinConfig.normalizeUrl("http://192.168.1.5:8096//"), "http://192.168.1.5:8096")
        XCTAssertEqual(JellyfinConfig.normalizeUrl("https://example.com/jellyfin/"), "https://example.com/jellyfin",
                       "a sub-path behind a reverse proxy is kept")
        XCTAssertEqual(JellyfinConfig.normalizeUrl("   "), "")
    }

    func testATrackIdRoundTripsTheItemIdAndNothingElseIsOne() {
        let id = JellyfinConfig.idFor(itemId: "abc123")
        XCTAssertEqual(id, "jellyfin:abc123")
        XCTAssertTrue(JellyfinConfig.isJellyfinId(id))
        XCTAssertEqual(JellyfinConfig.itemIdOf(id), "abc123")
        XCTAssertNil(JellyfinConfig.itemIdOf("jellyfin:"))
        XCTAssertNil(JellyfinConfig.itemIdOf("jellyfin:album:abc123"), "a page's browse id is not a track")
        XCTAssertFalse(JellyfinConfig.isJellyfinId("jellyfin:playlist:p1"))
        XCTAssertNil(JellyfinConfig.itemIdOf("webdav:https://x/y.mp3"))
        XCTAssertNil(JellyfinConfig.itemIdOf("dQw4w9WgXcQ"))
        XCTAssertFalse(WebDavConfig.isWebDavId(id))
        XCTAssertFalse(SmbConfig.isSmbId(id))
    }

    func testStreamAndImageUrlsCarryNoCredential() {
        XCTAssertEqual(JellyfinConfig.streamUrl(root: "https://jf.example.com", itemId: "a1"),
                       "https://jf.example.com/Audio/a1/stream?static=true")
        let image = JellyfinConfig.imageUrl(root: "https://jf.example.com", itemId: "a1", tag: "t9")
        XCTAssertTrue(image.hasPrefix("https://jf.example.com/Items/a1/Images/Primary?"))
        XCTAssertTrue(image.hasSuffix("&tag=t9"))
        XCTAssertFalse(JellyfinConfig.imageUrl(root: "https://jf.example.com", itemId: "a1", tag: nil).contains("tag="))
        XCTAssertFalse(image.lowercased().contains("api_key"))
    }

    func testASignInNeedsAnAddressAndAUserNameButNotAPassword() {
        XCTAssertTrue(JellyfinCredentials(url: "jf.example.com", username: "me").isConfigured)
        XCTAssertFalse(JellyfinCredentials(url: "jf.example.com", username: "").isConfigured)
        XCTAssertFalse(JellyfinCredentials(url: "", username: "me").isConfigured)
        XCTAssertFalse(JellyfinCredentials(url: "not a url", username: "me").isConfigured)
    }
}

final class JellyfinClientTests: XCTestCase {
    private var stub: URLProtocolStub!
    private var sessions: JellyfinSessions!
    private let credentials = JellyfinCredentials(url: "https://jf.example.com", username: "me", password: "hunter2")

    override func setUp() {
        super.setUp()
        stub = URLProtocolStub()
        sessions = JellyfinSessions()
    }

    override func tearDown() {
        stub = nil
        sessions = nil
        super.tearDown()
    }

    private func makeClient() -> JellyfinClient {
        JellyfinClient(session: stub.makeSession(), sessions: sessions, deviceId: "test-device")
    }

    private func registerSignIn(token: String = "tok") {
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in .json(authJSON(token: token)) }
    }

    // MARK: Signing in

    func testSigningInSendsTheLoginAndTheClientIdentityButNoToken() async throws {
        registerSignIn()
        let session = try await makeClient().signIn(credentials)
        XCTAssertEqual(session, JellyfinClient.Session(accessToken: "tok", userId: "user-1"))

        let request = try XCTUnwrap(stub.requests(toPath: "/Users/AuthenticateByName").first)
        let body = try XCTUnwrap(request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(body, ["Username": "me", "Pw": "hunter2"])
        let header = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(header.hasPrefix("MediaBrowser "))
        XCTAssertTrue(header.contains(#"Client="BitChord""#))
        XCTAssertTrue(header.contains(#"DeviceId="test-device""#))
        XCTAssertFalse(header.contains("Token="), "there is no token before the sign-in")
    }

    func testAWrongPasswordIsNamedAsOne() async {
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in .status(401) }
        do {
            _ = try await makeClient().signIn(credentials)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? JellyfinError, JellyfinError("Wrong user name or password"))
        }
    }

    func testTheConnectionTestTellsAWrongAddressFromAWrongPassword() async {
        stub.register(host: "jf.example.com", path: "/System/Info/Public", method: "GET") { _ in .status(404) }
        do {
            try await makeClient().testConnection(credentials)
            XCTFail("expected failure")
        } catch {
            XCTAssertTrue((error as? JellyfinError)?.message.contains("Not a Jellyfin server") == true)
        }
        XCTAssertTrue(stub.requests(toPath: "/Users/AuthenticateByName").isEmpty, "no login is sent to an address that is not Jellyfin")

        stub.reset()
        stub.register(host: "jf.example.com", path: "/System/Info/Public", method: "GET") { _ in .json(#"{"ServerName":"nas","Version":"10.9.0"}"#) }
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in .status(401) }
        do {
            try await makeClient().testConnection(credentials)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual((error as? JellyfinError)?.message, "Wrong user name or password")
        }
    }

    func testTheConnectionTestSignsInAfreshEvenWhenASessionIsKept() async throws {
        let signIns = Counter()
        stub.register(host: "jf.example.com", path: "/System/Info/Public", method: "GET") { _ in .json("{}") }
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in
            signIns.next()
            return .json(authJSON())
        }
        let client = makeClient()
        try await client.testConnection(credentials)
        try await client.testConnection(credentials)
        XCTAssertEqual(signIns.count, 2)
    }

    // MARK: Listing

    func testTracksArriveWithTheirTagsAndTheTokenTravelsInTheHeaderOnly() async throws {
        registerSignIn(token: "secret-token")
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { _ in
            .json(itemsJSON([
                itemJSON("t1", name: "Night Drive", extra: #","Album":"Dusk","AlbumId":"al1","AlbumArtist":"Neon","Artists":["Neon","Guest"],"RunTimeTicks":2253000000,"ImageTags":{"Primary":"own"},"AlbumPrimaryImageTag":"alb""#),
                itemJSON("t2"),
            ], total: 2))
        }
        let tracks = try await makeClient().listTracks(credentials)
        XCTAssertEqual(tracks.map(\.id), ["t1", "t2"])
        let first = tracks[0]
        XCTAssertEqual(first.name, "Night Drive")
        XCTAssertEqual(first.album, "Dusk")
        XCTAssertEqual(first.albumId, "al1")
        XCTAssertEqual(first.albumArtist, "Neon")
        XCTAssertEqual(first.artists, ["Neon", "Guest"])
        XCTAssertEqual(first.durationMillis, 225_300)
        XCTAssertEqual(first.imageTag, "own")
        XCTAssertEqual(first.albumImageTag, "alb")
        XCTAssertEqual(tracks[1].artists, [])
        XCTAssertEqual(tracks[1].durationMillis, 0)

        let request = try XCTUnwrap(stub.requests(toPath: "/Items").first)
        XCTAssertEqual(queryValue(request, "IncludeItemTypes"), "Audio")
        XCTAssertEqual(queryValue(request, "Recursive"), "true")
        XCTAssertEqual(queryValue(request, "userId"), "user-1")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="secret-token""#) == true)
        XCTAssertFalse(request.url?.absoluteString.contains("secret-token") == true, "a token in a URL would end up in logs and caches")
    }

    func testALargeLibraryIsReadInPages() async throws {
        registerSignIn()
        let total = JellyfinClient.pageSize + 100
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { request in
            let start = Int(queryValue(request, "StartIndex") ?? "") ?? 0
            let limit = Int(queryValue(request, "Limit") ?? "") ?? 0
            let end = min(start + limit, total)
            return .json(itemsJSON((start..<end).map { itemJSON("id\($0)") }, total: total))
        }
        let tracks = try await makeClient().listTracks(credentials)
        XCTAssertEqual(tracks.count, total)
        XCTAssertEqual(Set(tracks.map(\.id)).count, total, "no item is read twice")
        XCTAssertEqual(stub.requests(toPath: "/Items").count, 2)
    }

    func testAnEmptyPageEndsTheWalkEvenWhenTheTotalSaysMore() async throws {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { request in
            let start = Int(queryValue(request, "StartIndex") ?? "") ?? 0
            return start == 0 ? .json(itemsJSON([itemJSON("a")], total: 99)) : .json(itemsJSON([], total: 99))
        }
        let tracks = try await makeClient().listTracks(credentials)
        XCTAssertEqual(tracks.map(\.id), ["a"])
        XCTAssertEqual(stub.requests(toPath: "/Items").count, 2)
    }

    func testTheListingStopsAtTheCeiling() async throws {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { request in
            let start = Int(queryValue(request, "StartIndex") ?? "") ?? 0
            let limit = Int(queryValue(request, "Limit") ?? "") ?? 0
            return .json(itemsJSON((start..<(start + limit)).map { itemJSON("id\($0)") }, total: 10_000))
        }
        let tracks = try await makeClient().listTracks(credentials, maxItems: 30)
        XCTAssertEqual(tracks.count, 30)
    }

    func testARefusedTokenIsReplacedOnceAndTheRequestRepeated() async throws {
        let signIns = Counter()
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in
            .json(authJSON(token: signIns.next() == 1 ? "old" : "new"))
        }
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { request in
            request.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="old""#) == true
                ? .status(401)
                : .json(itemsJSON([itemJSON("a")], total: 1))
        }
        let tracks = try await makeClient().listTracks(credentials)
        XCTAssertEqual(tracks.map(\.id), ["a"])
        XCTAssertEqual(signIns.count, 2)
    }

    func testAServerThatKeepsRefusingIsReportedRatherThanLoopedOn() async {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { _ in .status(401) }
        do {
            _ = try await makeClient().listTracks(credentials)
            XCTFail("expected failure")
        } catch {
            XCTAssertNotNil(error as? JellyfinError)
        }
        XCTAssertEqual(stub.requests(toPath: "/Items").count, 2, "one try and one retry, no more")
    }

    func testSeveralClientsShareOneSignIn() async throws {
        let signIns = Counter()
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in
            signIns.next()
            return .json(authJSON())
        }
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { _ in .json(itemsJSON([], total: 0)) }
        _ = try await makeClient().listTracks(credentials)
        _ = try await makeClient().listTracks(credentials)
        XCTAssertEqual(signIns.count, 1)
    }

    func testAnUnconfiguredLibraryReadsAsNothingRatherThanAsAnError() async {
        let repository = JellyfinRepository(credentials: JellyfinCredentials(url: ""), client: makeClient())
        XCTAssertFalse(repository.isConfigured)
        let songs = await repository.getSongs()
        XCTAssertTrue(songs.isEmpty)
        XCTAssertTrue(stub.requests.isEmpty)
    }

    // MARK: Streaming

    func testContentInfoComesFromHead() async throws {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "HEAD") { _ in
            .data(Data(), status: 200, headers: ["Content-Length": "5000", "Content-Type": "audio/flac"])
        }
        let info = try await makeClient().audioContentInfo(itemId: "t1", credentials: credentials)
        XCTAssertEqual(info.contentLength, 5000)
        XCTAssertEqual(info.mimeType, "audio/flac")
        XCTAssertEqual(info.fileExtension, "flac")
        let head = try XCTUnwrap(stub.requests(toPath: "/Audio/t1/stream").first)
        XCTAssertEqual(queryValue(head, "static"), "true", "the original file is asked for, not a transcode")
    }

    func testADownloadStreamCarriesTheSignInInItsHeadersAndNeverInTheAddress() async throws {
        registerSignIn(token: "secret-token")
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "HEAD") { _ in
            .data(Data(), status: 200, headers: ["Content-Length": "5000", "Content-Type": "audio/flac"])
        }
        let stream = try await makeClient().downloadStream(itemId: "t1", credentials: credentials)
        XCTAssertEqual(stream.url.absoluteString, "https://jf.example.com/Audio/t1/stream?static=true")
        XCTAssertFalse(stream.url.absoluteString.contains("secret-token"))
        XCTAssertEqual(stream.origin, .networkShare)
        XCTAssertEqual(stream.mimeType, "audio/flac")
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.contentLength, 5000)
        let header = try XCTUnwrap(stream.headers["Authorization"])
        XCTAssertTrue(header.hasPrefix("MediaBrowser "))
        XCTAssertTrue(header.contains("Token=\"secret-token\""))
    }

    func testAnMp3IsLeftForTheDownloaderToSniffRatherThanLabelledHere() async throws {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t2/stream", method: "HEAD") { _ in
            .data(Data(), status: 200, headers: ["Content-Length": "300", "Content-Type": "audio/mpeg"])
        }
        let stream = try await makeClient().downloadStream(itemId: "t2", credentials: credentials)
        XCTAssertNil(stream.format.codec)
        XCTAssertEqual(stream.mimeType, "audio/mpeg")
    }

    func testTheDownloadResolverTakesJellyfinTracksAndPassesEverythingElseOn() async throws {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "HEAD") { _ in
            .data(Data(), status: 200, headers: ["Content-Length": "10", "Content-Type": "audio/flac"])
        }
        struct Other: StreamResolving {
            func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
                ResolvedStream(url: URL(string: "https://example.com/\(song.videoId)")!, origin: .youtube)
            }
        }
        let credentials = self.credentials
        let resolver = JellyfinDownloadResolver(credentials: { credentials }, client: makeClient(), fallback: Other())
        let request = StreamRequest(tier: .lossless)

        let jellyfin = try await resolver.resolveStream(for: Song(videoId: JellyfinConfig.idFor(itemId: "t1"), title: "T", artist: "A"), request: request)
        XCTAssertEqual(jellyfin.origin, .networkShare)

        let youTube = try await resolver.resolveStream(for: Song(videoId: "dQw4w9WgXcQ", title: "T", artist: "A"), request: request)
        XCTAssertEqual(youTube.url.absoluteString, "https://example.com/dQw4w9WgXcQ")

        let unset = JellyfinDownloadResolver(credentials: { nil }, client: makeClient(), fallback: Other())
        do {
            _ = try await unset.resolveStream(for: Song(videoId: JellyfinConfig.idFor(itemId: "t1"), title: "T", artist: "A"), request: request)
            XCTFail("a track of a server that is not set up cannot be resolved")
        } catch {
            XCTAssertTrue(error is JellyfinError)
        }
    }

    func testContentInfoFallsBackToAOneByteRangeWhenHeadIsRefused() async throws {
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "HEAD") { _ in .status(405) }
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "GET") { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-0")
            return .data(Data([1]), status: 206, headers: ["Content-Range": "bytes 0-0/7777", "Content-Type": "audio/mpeg"])
        }
        let info = try await makeClient().audioContentInfo(itemId: "t1", credentials: credentials)
        XCTAssertEqual(info.contentLength, 7777)
        XCTAssertEqual(info.fileExtension, "mp3")
    }

    func testRangedReadsReturnExactlyTheAskedBytes() async throws {
        let bytes = Data((0..<5000).map { UInt8($0 & 0xFF) })
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "GET") { request in
            let numbers = (request.value(forHTTPHeaderField: "Range") ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            return .data(bytes[numbers[0]...numbers[1]], status: 206, headers: ["Content-Range": "bytes \(numbers[0])-\(numbers[1])/5000"])
        }
        let client = makeClient()
        let head = try await client.readRange(itemId: "t1", range: 0..<10, credentials: credentials)
        XCTAssertEqual(head, bytes.prefix(10))
        let middle = try await client.readRange(itemId: "t1", range: 1000..<1500, credentials: credentials)
        XCTAssertEqual(middle, bytes[1000..<1500])
        let empty = try await client.readRange(itemId: "t1", range: 5..<5, credentials: credentials)
        XCTAssertTrue(empty.isEmpty)
    }

    func testAServerThatIgnoresRangeIsNeverTrustedForAnOffset() async throws {
        let bytes = Data((0..<100).map { UInt8($0) })
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "GET") { _ in .data(bytes, status: 200) }
        let client = makeClient()
        let front = try await client.readRange(itemId: "t1", range: 0..<10, credentials: credentials)
        XCTAssertEqual(front, bytes.prefix(10))
        do {
            _ = try await client.readRange(itemId: "t1", range: 50..<60, credentials: credentials)
            XCTFail("bytes from the wrong offset must not be returned")
        } catch {
            XCTAssertNotNil(error as? JellyfinError)
        }
    }

    func testTheAudioSourceStreamsAWholeRangeInPieces() async throws {
        let bytes = Data((0..<3000).map { UInt8($0 & 0xFF) })
        registerSignIn()
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "HEAD") { _ in
            .data(Data(), status: 200, headers: ["Content-Length": "3000", "Content-Type": "audio/mpeg"])
        }
        stub.register(host: "jf.example.com", path: "/Audio/t1/stream", method: "GET") { request in
            let numbers = (request.value(forHTTPHeaderField: "Range") ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            return .data(bytes[numbers[0]...numbers[1]], status: 206)
        }
        let source = JellyfinAudioSource(itemId: "t1", client: makeClient(), credentials: credentials, maxRangeBytes: 1000)
        let info = try await source.contentInfo()
        XCTAssertEqual(info.contentLength, 3000)
        var collected = Data()
        var pieces = 0
        for try await piece in source.stream(0..<3000) {
            collected.append(piece)
            pieces += 1
        }
        XCTAssertEqual(collected, bytes)
        XCTAssertEqual(pieces, 3)
    }
}

final class JellyfinRepositoryTests: XCTestCase {
    private let root = "https://jf.example.com"

    func testARowCarriesTheServersTagsRatherThanAFileName() {
        let track = JellyfinClient.Track(id: "t1", name: "Night Drive", album: "Dusk", albumId: "al1", albumArtist: "Neon",
                                         artists: ["Neon", "Guest"], runTimeTicks: 2_253_000_000, imageTag: nil, albumImageTag: "alb",
                                         artistIds: ["ar1", "ar2"], playlistItemId: "entry1")
        let song = JellyfinRepository.song(for: track, root: root)
        XCTAssertEqual(song.videoId, "jellyfin:t1")
        XCTAssertEqual(song.title, "Night Drive")
        XCTAssertEqual(song.artist, "Neon, Guest")
        XCTAssertEqual(song.albumName, "Dusk")
        XCTAssertEqual(song.durationText, "3:45")
        XCTAssertEqual(song.localUri, "https://jf.example.com/Audio/t1/stream?static=true")
        XCTAssertEqual(song.playbackSource, "Jellyfin")
        XCTAssertEqual(song.playbackSourceId, LocalBrowseID.jellyfin)
        XCTAssertEqual(song.albumId, "jellyfin:album:al1", "the row opens the server's album page")
        XCTAssertEqual(song.artistId, "jellyfin:artist:ar1", "the first credited artist's page")
        XCTAssertEqual(song.setVideoId, "entry1")
        XCTAssertFalse(song.isVideo)
    }

    func testTheCreditFallsBackToTheAlbumArtistThenToUnknown() {
        let album = JellyfinClient.Track(id: "a", name: "T", albumArtist: "Band")
        XCTAssertEqual(JellyfinRepository.song(for: album, root: root).artist, "Band")
        let none = JellyfinClient.Track(id: "b", name: "T")
        XCTAssertEqual(JellyfinRepository.song(for: none, root: root).artist, "Unknown Artist")
        let blank = JellyfinClient.Track(id: "c", name: "  ", albumArtist: " ", artists: [" "])
        let song = JellyfinRepository.song(for: blank, root: root)
        XCTAssertEqual(song.artist, "Unknown Artist")
        XCTAssertEqual(song.title, "Unknown Title")
    }

    func testTheCoverIsTheTracksOwnThenTheAlbumsThenNone() {
        let own = JellyfinClient.Track(id: "t1", name: "T", albumId: "al1", imageTag: "own", albumImageTag: "alb")
        XCTAssertTrue(JellyfinRepository.coverUrl(for: own, root: root)?.contains("/Items/t1/Images/Primary") == true)
        let album = JellyfinClient.Track(id: "t1", name: "T", albumId: "al1", albumImageTag: "alb")
        XCTAssertTrue(JellyfinRepository.coverUrl(for: album, root: root)?.contains("/Items/al1/Images/Primary") == true)
        let bare = JellyfinClient.Track(id: "t1", name: "T", albumId: "al1")
        XCTAssertNil(JellyfinRepository.coverUrl(for: bare, root: root))
        let orphan = JellyfinClient.Track(id: "t1", name: "T", albumImageTag: "alb")
        XCTAssertNil(JellyfinRepository.coverUrl(for: orphan, root: root), "an album tag with no album id names no picture")
    }

    func testAZeroLengthIsNotShownAsAZeroDuration() {
        let song = JellyfinRepository.song(for: JellyfinClient.Track(id: "t", name: "T"), root: root)
        XCTAssertNil(song.durationText)
    }
}
