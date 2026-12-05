import BitChordCore
import InnerTube
import NetworkLibrary
import XCTest
@testable import BitChord

// "Music source": one setting decides whether Home, Explore, Search, the Library, History and the
// album / artist / playlist pages show YouTube Music or the listener's Jellyfin server, never a
// blend. These drive the app's own wiring against a Jellyfin server on the loopback. (PORTING.md
// "Music source".)

private let jellyfinAuth = #"{"User":{"Id":"u1"},"AccessToken":"src-token"}"#

private func items(_ rows: [String]) -> StubbedHTTPResponse {
    .json(#"{"Items":[\#(rows.joined(separator: ","))],"TotalRecordCount":\#(rows.count)}"#)
}

private func trackJSON(_ id: String, _ name: String, favorite: Bool = false, entry: String? = nil) -> String {
    let entryField = entry.map { #","PlaylistItemId":"\#($0)""# } ?? ""
    return #"{"Id":"\#(id)","Name":"\#(name)","Type":"Audio","Album":"Discovery","AlbumId":"al1","Artists":["Daft Punk"],"ArtistItems":[{"Id":"ar1","Name":"Daft Punk"}],"RunTimeTicks":2400000000,"UserData":{"IsFavorite":\#(favorite)}\#(entryField)}"#
}

private func albumJSON(_ id: String, _ name: String, favorite: Bool = false) -> String {
    #"{"Id":"\#(id)","Name":"\#(name)","Type":"MusicAlbum","AlbumArtist":"Daft Punk","ProductionYear":2001,"UserData":{"IsFavorite":\#(favorite)}}"#
}

private func query(_ request: RecordedHTTPRequest, _ name: String) -> String? {
    URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

/// A Jellyfin server on the loopback that signs anyone in and answers the rest from `answer`.
private func jellyfinServer(_ answer: @escaping @Sendable (RecordedHTTPRequest) -> StubbedHTTPResponse?) throws -> LoopbackHTTPServer {
    try LoopbackHTTPServer { request in
        if request.path == "/Users/AuthenticateByName" { return .json(jellyfinAuth) }
        return answer(request) ?? .status(404)
    }
}

@MainActor
final class MusicSourceSettingTests: XCTestCase {
    func testTheSourceInForceDecidesWhatHomeAndSearchRead() {
        let settings = makeTestSettings()
        let app = makeAppModel(self, settings: settings)
        XCTAssertTrue(app.catalog is YTMusicRepository, "YouTube Music is the default")
        XCTAssertEqual(app.catalogKey, "youtube")
        XCTAssertFalse(app.isJellyfinActive)

        settings.musicSource = .jellyfin
        XCTAssertTrue(app.catalog is YTMusicRepository, "a choice of Jellyfin means nothing without a server")

        settings.configureJellyfin(url: "https://jf.example.com", username: "me", password: "pw")
        XCTAssertTrue(app.catalog is JellyfinCatalog)
        XCTAssertTrue(app.isJellyfinActive)
        XCTAssertEqual(app.sourceListenerKey, "jellyfin|https://jf.example.com|me")
        XCTAssertEqual(app.catalogKey, "jellyfin|https://jf.example.com|me")
        XCTAssertTrue(app.sourceIsSignedIn, "a Jellyfin listener needs no YouTube sign-in")

        settings.clearJellyfin()
        XCTAssertTrue(app.catalog is YTMusicRepository, "forgetting the server returns the app to YouTube Music")
        XCTAssertEqual(app.catalogKey, "youtube")
    }

    func testTheHeartIsOfferedOnAJellyfinTrackOnlyWithAServerAndOnAYouTubeTrackOnlyWhenSignedIn() {
        let settings = makeTestSettings()
        let app = makeAppModel(self, settings: settings)
        let jellyfinSong = Song(videoId: "jellyfin:t1", title: "Song", artist: "Artist", localUri: "https://jf.example.com/Audio/t1/stream?static=true")
        let youTubeSong = Song(videoId: "dQw4w9WgXcQ", title: "Song", artist: "Artist")
        XCTAssertFalse(app.canRate(jellyfinSong))
        XCTAssertFalse(app.canRate(youTubeSong), "signed out of YouTube Music")
        settings.configureJellyfin(url: "https://jf.example.com", username: "me", password: "pw")
        XCTAssertTrue(app.canRate(jellyfinSong), "even though the row carries a stream address")
        XCTAssertFalse(app.canRate(youTubeSong))
    }
}

@MainActor
final class JellyfinCatalogTests: XCTestCase {
    private func makeCatalog(_ server: LoopbackHTTPServer) -> JellyfinCatalog {
        let credentials = JellyfinCredentials(url: server.baseURL.absoluteString, username: "me", password: "pw")
        let library = JellyfinMusicLibrary(credentials: credentials, client: JellyfinClient(sessions: JellyfinSessions()))
        return JellyfinCatalog(library: library, likeState: LikeState())
    }

    func testHomeLeadsWithRecentsAndHasNoSecondPageOrSupplements() async throws {
        let server = try jellyfinServer { request in
            guard request.path == "/Items" else { return nil }
            if query(request, "IncludeItemTypes") == "MusicAlbum" { return items([albumJSON("al1", "Discovery")]) }
            return items([trackJSON("t1", "One More Time")])
        }
        try await server.start(for: self)
        let catalog = makeCatalog(server)

        let feed = try await catalog.home()
        XCTAssertNil(feed.continuation)
        XCTAssertFalse(feed.shelves.contains { $0.title == "Recently played" }, "Recents is its own request")
        XCTAssertTrue(feed.shelves.contains { $0.title == "Recently added" })

        let recentsShelf = try await catalog.homeRecentlyPlayed()
        let recents = try XCTUnwrap(recentsShelf)
        XCTAssertEqual(recents.title, HomeScreen.recentsTitle)
        XCTAssertEqual(recents.items.first?.videoId, "jellyfin:t1")

        let supplement = try await catalog.homeSupplement(browseId: "FEmusic_new_releases")
        XCTAssertTrue(supplement.isEmpty)
        let more = try await catalog.moreHome(token: "x")
        XCTAssertTrue(more.shelves.isEmpty)
        XCTAssertNil(more.continuation)
    }

    func testTheHeartsTheServerKnowsAreSeededWhenHomeLoads() async throws {
        let server = try jellyfinServer { request in
            guard request.path == "/Items" else { return nil }
            return query(request, "Filters") == "IsFavorite" ? items([trackJSON("t9", "Hearted", favorite: true)]) : items([])
        }
        try await server.start(for: self)
        let likes = LikeState()
        let credentials = JellyfinCredentials(url: server.baseURL.absoluteString, username: "me", password: "pw")
        let library = JellyfinMusicLibrary(credentials: credentials, client: JellyfinClient(sessions: JellyfinSessions()))
        _ = try? await JellyfinCatalog(library: library, likeState: likes).home()
        await waitUntil("the heart is seeded") { likes.status(for: "jellyfin:t9") == .like }
    }

    func testSearchAnswersThroughTheCatalogueShapeTheScreensExpect() async throws {
        let server = try jellyfinServer { request in
            guard request.path == "/Items" else { return request.path == "/Artists" ? items([]) : nil }
            return query(request, "IncludeItemTypes") == "Audio" ? items([trackJSON("t1", "Digital Love")]) : items([])
        }
        try await server.start(for: self)
        let catalog = makeCatalog(server)

        let page = try await catalog.searchPage(query: "digital", filter: .all)
        XCTAssertNil(page.continuation)
        XCTAssertEqual(page.rows.compactMap(\.song).map(\.title), ["Digital Love"])
        let next = try await catalog.searchContinuation(token: "x", filter: .all)
        XCTAssertTrue(next.rows.isEmpty)
        let typeahead = try await catalog.searchTypeahead(input: "dig")
        XCTAssertFalse(typeahead.rows.isEmpty)
        let suggestions = try await catalog.searchSuggestions(input: "dig")
        XCTAssertEqual(suggestions, ["Digital Love"])
    }
}

@MainActor
final class SourceCollectionsServiceTests: XCTestCase {
    private struct Rig {
        let service: SourceCollectionsService
        let youTube: FakeCollectionsService
        let likes: LikeState
        let server: LoopbackHTTPServer
        var active: Flag
    }

    @MainActor
    final class Flag {
        var jellyfin = false
    }

    private func makeRig(_ answer: @escaping @Sendable (RecordedHTTPRequest) -> StubbedHTTPResponse?) async throws -> Rig {
        let server = try jellyfinServer(answer)
        try await server.start(for: self)
        let credentials = JellyfinCredentials(url: server.baseURL.absoluteString, username: "me", password: "pw")
        let library = JellyfinMusicLibrary(credentials: credentials, client: JellyfinClient(sessions: JellyfinSessions()))
        let youTube = FakeCollectionsService()
        let likes = LikeState()
        let flag = Flag()
        let service = SourceCollectionsService(
            youTube: youTube,
            likeState: likes,
            isJellyfinActive: { flag.jellyfin },
            jellyfin: { library },
            jellyfinUser: { "me" }
        )
        return Rig(service: service, youTube: youTube, likes: likes, server: server, active: flag)
    }

    func testTheLibraryIsTheActiveSourcesAndSeedsItsHearts() async throws {
        let rig = try await makeRig { request in
            guard request.path == "/Items" else { return request.path == "/Artists/AlbumArtists" ? items([]) : nil }
            if query(request, "Filters") == "IsFavorite", query(request, "IncludeItemTypes") == "Audio" {
                return items([trackJSON("t1", "One More Time", favorite: true)])
            }
            return items([])
        }
        XCTAssertEqual(rig.service.listenerKey, "listener-1")
        _ = try await rig.service.library()
        XCTAssertTrue(rig.youTube.calls.contains("library"), "YouTube Music's library while it is the source")

        rig.active.jellyfin = true
        XCTAssertEqual(rig.service.listenerKey, "jellyfin|me")
        XCTAssertEqual(rig.service.accountName, "me")
        XCTAssertTrue(rig.service.isSignedIn)
        let page = try await rig.service.library()
        XCTAssertEqual(page.likedSongs.map(\.videoId), ["jellyfin:t1"])
        XCTAssertEqual(rig.likes.status(for: "jellyfin:t1"), .like)
        XCTAssertEqual(rig.youTube.calls.filter { $0 == "library" }.count, 1, "the server's library did not ask YouTube Music")
    }

    func testAJellyfinPageOpensOnItsServerWhicheverSourceIsActiveAndAYouTubePageDoesNot() async throws {
        let rig = try await makeRig { request in
            guard request.path == "/Items" else { return nil }
            if query(request, "Ids") == "al1" { return items([albumJSON("al1", "Discovery", favorite: true)]) }
            return items([trackJSON("t1", "One More Time"), trackJSON("t2", "Aerodynamic")])
        }
        rig.youTube.songPages["MPREb_x"] = YTMusicRepository.SongPage(songs: [Song(videoId: "yt000000001", title: "YT", artist: "A")], continuation: nil)

        let page = try await rig.service.browseSongs("jellyfin:album:al1")
        XCTAssertEqual(page.songs.map(\.title), ["One More Time", "Aerodynamic"])
        XCTAssertEqual(page.header?.title, "Discovery")
        XCTAssertEqual(page.library, LibraryState(playlistId: "jellyfin:album:al1", saved: true))
        XCTAssertNil(page.owned)

        let youTubePage = try await rig.service.browseSongs("MPREb_x")
        XCTAssertEqual(youTubePage.songs.map(\.videoId), ["yt000000001"])
        XCTAssertEqual(rig.youTube.calls, ["browse:MPREb_x"])

        let owned = try await rig.service.playlistOwned("jellyfin:playlist:p1")
        XCTAssertEqual(owned, true)
        let albumOwned = try await rig.service.playlistOwned("jellyfin:album:al1")
        XCTAssertEqual(albumOwned, false)
    }

    func testSavingAnAlbumAndFollowingAnArtistAreHearts() async throws {
        let rig = try await makeRig { request in
            request.method == "POST" && request.path.hasPrefix("/UserFavoriteItems/") ? .status(200) : nil
        }
        rig.active.jellyfin = true
        try await rig.service.setSaved(playlistId: "jellyfin:album:al1", saved: true)
        try await rig.service.setSubscribed(channelId: "ar1", subscribed: true)
        XCTAssertEqual(rig.server.requests.filter { $0.path.hasPrefix("/UserFavoriteItems/") }.map(\.path),
                       ["/UserFavoriteItems/al1", "/UserFavoriteItems/ar1"])
        XCTAssertTrue(rig.youTube.calls.isEmpty)

        try await rig.service.setSubscribed(channelId: "UCabcdefghijklmnopqrstuv", subscribed: true)
        XCTAssertEqual(rig.youTube.calls, ["subscribed:UCabcdefghijklmnopqrstuv:true"], "a YouTube channel stays YouTube's")
    }

    func testPlaylistsAreMadeAndEditedOnTheServerWhileItIsTheSource() async throws {
        let rig = try await makeRig { request in
            switch (request.method, request.path) {
            case ("POST", "/Playlists"): return .json(#"{"Id":"newp"}"#)
            case ("POST", "/Playlists/p1/Items"), ("DELETE", "/Playlists/p1/Items"): return .status(204)
            default: return nil
            }
        }
        rig.active.jellyfin = true
        let id = try await rig.service.createPlaylist(title: "Road trip", privacy: .private, videoIds: ["jellyfin:t1"])
        XCTAssertEqual(id, "jellyfin:playlist:newp")
        let added = try await rig.service.addToPlaylist(playlistId: "jellyfin:playlist:p1", videoIds: ["jellyfin:t2"])
        XCTAssertTrue(added.isEmpty)
        try await rig.service.removeFromPlaylist(playlistId: "VLjellyfin:playlist:p1", entries: [PlaylistEntryRef(setVideoId: "e1", videoId: "jellyfin:t2")])

        let remove = try XCTUnwrap(rig.server.requests.first { $0.method == "DELETE" })
        XCTAssertEqual(query(remove, "entryIds"), "e1")
        XCTAssertTrue(rig.youTube.createdPlaylists.isEmpty && rig.youTube.added.isEmpty && rig.youTube.removed.isEmpty)
    }

    func testAJellyfinTracksMenuStatesItsHeartAndOffersNoLibraryToggle() async throws {
        let rig = try await makeRig { request in
            request.path == "/Items" ? items([trackJSON("t1", "One More Time", favorite: true)]) : nil
        }
        let menu = try await rig.service.songMenu(videoId: "jellyfin:t1")
        XCTAssertEqual(menu.likeStatus, .like)
        XCTAssertFalse(menu.inLibrary)
        XCTAssertNil(menu.addToLibraryToken)
        XCTAssertTrue(rig.youTube.calls.isEmpty)
    }
}

@MainActor
final class JellyfinPlaybackWiringTests: XCTestCase {
    func testALikeOnAJellyfinTrackIsAFavouriteOnTheServer() async throws {
        let server = try jellyfinServer { request in
            request.path == "/UserFavoriteItems/t1" ? .status(200) : nil
        }
        try await server.start(for: self)
        let settings = makeTestSettings()
        settings.configureJellyfin(url: server.baseURL.absoluteString, username: "me", password: "pw")
        let app = makeAppModel(self, settings: settings)
        let song = Song(videoId: "jellyfin:t1", title: "Song", artist: "Artist")

        app.player.toggleLike(song)
        await waitUntil("the favourite reaches the server") { server.requests.contains { $0.path == "/UserFavoriteItems/t1" } }
        let request = try XCTUnwrap(server.requests.first { $0.path == "/UserFavoriteItems/t1" })
        XCTAssertEqual(request.method, "POST")
        XCTAssertTrue(request.headers["authorization"]?.contains(#"Token="src-token""#) == true)

        app.player.toggleLike(song)
        await waitUntil("the favourite is withdrawn") { server.requests.contains { $0.method == "DELETE" && $0.path == "/UserFavoriteItems/t1" } }
    }

    func testAJellyfinStationIsTheServersInstantMixAndAYouTubeFileHasNone() async throws {
        let server = try jellyfinServer { request in
            request.path == "/Items/t1/InstantMix" ? items([trackJSON("t1", "Seed"), trackJSON("t2", "Next")]) : nil
        }
        try await server.start(for: self)
        let credentials = JellyfinCredentials(url: server.baseURL.absoluteString, username: "me", password: "pw")
        let library = JellyfinMusicLibrary(credentials: credentials, client: JellyfinClient(sessions: JellyfinSessions()))
        let app = makeAppModel(self)
        let radio = SourceRadioSource(youTube: InnerTubeRadioSource(repository: app.repository), jellyfin: { library })

        let seeded = Song(videoId: "jellyfin:t1", title: "Seed", artist: "A", localUri: "https://jf.example.com/Audio/t1/stream?static=true")
        let seed = await radio.youtubeSeed(for: seeded)
        XCTAssertEqual(seed, "jellyfin:t1", "no YouTube match is made for a server track")
        let next = try await radio.radio(seedVideoId: "jellyfin:t1")
        XCTAssertEqual(next.map(\.videoId), ["jellyfin:t2"])

        let file = Song(videoId: "file:///a.mp3", title: "File", artist: "A", localUri: "file:///a.mp3")
        let none = await radio.youtubeSeed(for: file)
        XCTAssertNil(none)
        let unset = SourceRadioSource(youTube: InnerTubeRadioSource(repository: app.repository), jellyfin: { nil })
        let empty = try await unset.radio(seedVideoId: "jellyfin:t1")
        XCTAssertTrue(empty.isEmpty, "no server set up, no station")
    }

    func testAPlayIsCountedOnceAfterHalfAMinuteAndNotForASkip() async throws {
        let server = try jellyfinServer { request in
            request.path == "/UserPlayedItems/t1" ? .status(200) : nil
        }
        try await server.start(for: self)
        let credentials = JellyfinCredentials(url: server.baseURL.absoluteString, username: "me", password: "pw")
        let library = JellyfinMusicLibrary(credentials: credentials, client: JellyfinClient(sessions: JellyfinSessions()))
        let observer = JellyfinPlayObserver(library: { library })
        let song = Song(videoId: "jellyfin:t1", title: "Song", artist: "Artist")

        observer.playback(didStart: song, durationMs: 240_000, isPlaying: true, previous: nil, previousListened: false, previousPositionMs: 0)
        observer.playback(progress: song, positionMs: 5_000, durationMs: 240_000, isPlaying: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(server.requests.filter { $0.path == "/UserPlayedItems/t1" }.isEmpty, "a skip is not a listen")

        observer.playback(progress: song, positionMs: 31_000, durationMs: 240_000, isPlaying: true)
        observer.playback(progress: song, positionMs: 36_000, durationMs: 240_000, isPlaying: true)
        await waitUntil("the play is counted") { server.requests.contains { $0.path == "/UserPlayedItems/t1" } }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.requests.filter { $0.path == "/UserPlayedItems/t1" }.count, 1, "counted once per play")

        let youTube = Song(videoId: "dQw4w9WgXcQ", title: "Song", artist: "Artist")
        observer.playback(didStart: youTube, durationMs: 240_000, isPlaying: true, previous: song, previousListened: true, previousPositionMs: 240_000)
        observer.playback(progress: youTube, positionMs: 60_000, durationMs: 240_000, isPlaying: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.requests.filter { $0.path.hasPrefix("/UserPlayedItems/") }.count, 1, "a YouTube row is never reported to the server")
    }
}
