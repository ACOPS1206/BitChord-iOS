import BitChordCore
import BitChordTestSupport
import XCTest
@testable import NetworkLibrary

// Jellyfin as the app's music catalogue (Home, Search, Library and the album / artist / playlist
// pages), over stubbed HTTP. iOS-only: the Android app has no Jellyfin source.

private func queryValue(_ request: URLRequest, _ name: String) -> String? {
    request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
        .queryItems?.first { $0.name == name }?.value
}

private func list(_ items: [String], total: Int? = nil) -> URLProtocolStub.Response {
    .json(#"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(total ?? items.count)}"#)
}

private func track(_ id: String, _ name: String, artist: String = "Daft Punk", artistId: String = "ar1", album: String = "Discovery",
                   albumId: String = "al1", favorite: Bool = false, entry: String? = nil) -> String {
    let entryField = entry.map { #","PlaylistItemId":"\#($0)""# } ?? ""
    return #"{"Id":"\#(id)","Name":"\#(name)","Type":"Audio","Album":"\#(album)","AlbumId":"\#(albumId)","AlbumPrimaryImageTag":"t1","Artists":["\#(artist)"],"ArtistItems":[{"Id":"\#(artistId)","Name":"\#(artist)"}],"RunTimeTicks":2400000000,"UserData":{"IsFavorite":\#(favorite)}\#(entryField)}"#
}

private func album(_ id: String, _ name: String, artist: String = "Daft Punk", year: Int = 2001, favorite: Bool = false) -> String {
    #"{"Id":"\#(id)","Name":"\#(name)","Type":"MusicAlbum","AlbumArtist":"\#(artist)","ProductionYear":\#(year),"ImageTags":{"Primary":"img"},"UserData":{"IsFavorite":\#(favorite)}}"#
}

private func artistItem(_ id: String, _ name: String, favorite: Bool = false) -> String {
    #"{"Id":"\#(id)","Name":"\#(name)","Type":"MusicArtist","Overview":"French duo","ImageTags":{"Primary":"face"},"UserData":{"IsFavorite":\#(favorite)}}"#
}

private func playlistItem(_ id: String, _ name: String, count: Int) -> String {
    #"{"Id":"\#(id)","Name":"\#(name)","Type":"Playlist","ChildCount":\#(count),"ImageTags":{"Primary":"pl"}}"#
}

final class JellyfinMusicLibraryTests: XCTestCase {
    private var stub: URLProtocolStub!
    private let credentials = JellyfinCredentials(url: "https://jf.example.com", username: "me", password: "pw")

    override func setUp() {
        super.setUp()
        stub = URLProtocolStub()
        stub.register(host: "jf.example.com", path: "/Users/AuthenticateByName", method: "POST") { _ in
            .json(#"{"User":{"Id":"u1"},"AccessToken":"tok"}"#)
        }
    }

    override func tearDown() {
        stub = nil
        super.tearDown()
    }

    private func makeLibrary() -> JellyfinMusicLibrary {
        let client = JellyfinClient(session: stub.makeSession(), sessions: JellyfinSessions(), deviceId: "test-device")
        return JellyfinMusicLibrary(credentials: credentials, client: client)
    }

    private func onItems(_ respond: @escaping @Sendable (URLRequest) -> URLProtocolStub.Response) {
        stub.register(host: "jf.example.com", path: "/Items", method: "GET") { respond($0) }
    }

    // MARK: Rows

    func testATrackRowLinksItsArtistAndAlbumPages() async throws {
        onItems { _ in list([track("t1", "One More Time")]) }
        let page = try await makeLibrary().allSongs(browseId: JellyfinBrowseID.album("al1"))
        let song = try XCTUnwrap(page.first)
        XCTAssertEqual(song.videoId, "jellyfin:t1")
        XCTAssertEqual(song.artistId, "jellyfin:artist:ar1")
        XCTAssertEqual(song.albumId, "jellyfin:album:al1")
        XCTAssertEqual(song.durationText, "4:00")
    }

    // MARK: Home

    func testHomeFillsItsShelvesFromTheServersOwnSortsAndFilters() async throws {
        onItems { request in
            let types = queryValue(request, "IncludeItemTypes")
            if types == "MusicAlbum" { return list([album("al1", "Discovery")]) }
            if queryValue(request, "Filters") == "IsPlayed", queryValue(request, "SortBy") == "DatePlayed" {
                return list([track("t1", "One More Time")])
            }
            if queryValue(request, "Filters") == "IsFavorite" { return list([track("t2", "Aerodynamic", favorite: true)]) }
            return list([])
        }
        let shelves = try await makeLibrary().home()
        XCTAssertEqual(shelves.map(\.title), ["Recently played", "Recently added", "Favorite songs", "Albums to explore"])
        XCTAssertEqual(shelves[0].items.first?.videoId, "jellyfin:t1")
        let albumCard = try XCTUnwrap(shelves[1].items.first)
        XCTAssertEqual(albumCard.browseId, "jellyfin:album:al1")
        XCTAssertEqual(albumCard.subtitle, "Album • Daft Punk • 2001")
        XCTAssertEqual(shelves[1].moreBrowseId, JellyfinMusicLibrary.ShelfID.recentAlbums)

        let recent = try XCTUnwrap(stub.requests(toPath: "/Items").first { queryValue($0, "SortBy") == "DatePlayed" })
        XCTAssertEqual(queryValue(recent, "SortOrder"), "Descending")
        XCTAssertEqual(queryValue(recent, "userId"), "u1")
        XCTAssertTrue(recent.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="tok""#) == true)
        XCTAssertFalse(recent.url?.absoluteString.contains("tok") ?? true, "the token is never in the URL")
    }

    func testHomeSurvivesAShelfThatFailsButNotAServerThatAnswersNothing() async throws {
        onItems { request in
            queryValue(request, "IncludeItemTypes") == "MusicAlbum" ? URLProtocolStub.Response.status(500) : list([track("t1", "One More Time")])
        }
        let shelves = try await makeLibrary().home()
        XCTAssertFalse(shelves.isEmpty, "the shelves that answered are shown")
        XCTAssertFalse(shelves.contains { $0.title == "Recently added" })

        onItems { _ in .status(500) }
        do {
            _ = try await makeLibrary().home()
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? JellyfinError, JellyfinError("Server answered 500"))
        }
    }

    // MARK: Explore

    func testGenresBecomeButtonsThatOpenTheirOwnPages() async throws {
        stub.register(host: "jf.example.com", path: "/MusicGenres", method: "GET") { _ in
            list([#"{"Id":"g1","Name":"Electronic","Type":"MusicGenre"}"#])
        }
        onItems { request in
            queryValue(request, "GenreIds") == "g1" && queryValue(request, "IncludeItemTypes") == "MusicAlbum"
                ? list([album("al1", "Discovery")]) : list([track("t1", "One More Time")])
        }
        let library = makeLibrary()
        let sections = try await library.genres()
        let genre = try XCTUnwrap(sections.first?.items.first)
        XCTAssertEqual(genre.title, "Electronic")
        XCTAssertEqual(genre.browseId, "jellyfin:genre:g1")

        let shelves = try await library.genreShelves(browseId: genre.browseId)
        XCTAssertEqual(shelves.map(\.title), ["Albums", "Songs"])
        let artwork = try await library.genreArtwork(browseId: genre.browseId)
        XCTAssertTrue(artwork?.contains("/Items/al1/Images/Primary") == true)
    }

    // MARK: Search

    func testAnUnfilteredSearchLeadsWithATopTrackAndMixesEveryKind() async throws {
        onItems { request in
            switch queryValue(request, "IncludeItemTypes") {
            case "Audio": return list([track("t1", "Digital Love"), track("t2", "Voyager")])
            case "MusicAlbum": return list([album("al1", "Discovery")])
            case "Playlist": return list([playlistItem("p1", "Daft mix", count: 12)])
            default: return list([])
            }
        }
        stub.register(host: "jf.example.com", path: "/Artists", method: "GET") { _ in list([artistItem("ar1", "Daft Punk")]) }

        let rows = try await makeLibrary().search(query: "daft", filter: .all)
        guard case .topTrack(let top) = rows[0] else { return XCTFail("the first row is the top track: \(rows)") }
        XCTAssertEqual(top.title, "Digital Love")
        XCTAssertEqual(rows.compactMap(\.song).count, 2)
        let kinds = rows.compactMap { row -> BrowseType? in
            if case .browse(let item) = row { return item.type }
            return nil
        }
        XCTAssertEqual(kinds, [.artist, .album, .playlist])
        XCTAssertEqual(queryValue(try XCTUnwrap(stub.requests(toPath: "/Items").first), "searchTerm"), "daft")
    }

    func testAFilteredSearchAsksForThatKindOnly() async throws {
        onItems { _ in list([album("al1", "Discovery")]) }
        let rows = try await makeLibrary().search(query: "disc", filter: .albums)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(stub.requests(toPath: "/Items").count, 1)
        XCTAssertTrue(stub.requests(toPath: "/Artists").isEmpty)
        let none = try await makeLibrary().search(query: "  ", filter: .all)
        XCTAssertTrue(none.isEmpty)
    }

    func testSuggestionsAreTheNamesOfTheBestMatchesWithoutRepeats() async throws {
        onItems { request in
            queryValue(request, "IncludeItemTypes") == "Audio"
                ? list([track("t1", "Discovery"), track("t2", "Digital Love")]) : list([album("al1", "Discovery")])
        }
        stub.register(host: "jf.example.com", path: "/Artists", method: "GET") { _ in list([]) }
        let names = try await makeLibrary().suggestions(for: "di")
        XCTAssertEqual(names, ["Discovery", "Digital Love"])
    }

    // MARK: Library

    func testTheLibraryHoldsHeartedSongsAndShelvesForAlbumsAndArtists() async throws {
        onItems { request in
            if queryValue(request, "Filters") == "IsFavorite", queryValue(request, "IncludeItemTypes") == "Audio" {
                return list([track("t1", "One More Time", favorite: true)])
            }
            if queryValue(request, "IncludeItemTypes") == "Playlist" { return list([playlistItem("p1", "Road trip", count: 3)]) }
            let plainAlbums = queryValue(request, "IncludeItemTypes") == "MusicAlbum" && queryValue(request, "Filters") == nil
            return plainAlbums ? list([album("al1", "Discovery")]) : list([])
        }
        stub.register(host: "jf.example.com", path: "/Artists/AlbumArtists", method: "GET") { _ in list([artistItem("ar1", "Daft Punk")]) }
        let page = try await makeLibrary().library()
        XCTAssertEqual(page.likedSongs.map(\.videoId), ["jellyfin:t1"])
        XCTAssertEqual(page.shelves.map(\.title), ["Playlists", "Albums", "Artists"], "the listener's own playlists lead, as on the YouTube feed")
        XCTAssertEqual(page.shelves[0].items.first?.browseId, "VLjellyfin:playlist:favorites", "the hearted songs lead the playlists, as a page of their own")
        XCTAssertEqual(page.shelves[0].items.dropFirst().first?.browseId, "VLjellyfin:playlist:p1")
        XCTAssertEqual(page.shelves[0].moreBrowseId, JellyfinMusicLibrary.ShelfID.playlists)
        XCTAssertEqual(page.shelves[2].items.first?.browseId, "jellyfin:artist:ar1")
        XCTAssertEqual(page.shelves[1].moreBrowseId, JellyfinMusicLibrary.ShelfID.albums)
    }

    func testTheFavoritesPageIsAPlaylistOfTheHeartedSongs() async throws {
        onItems { request in
            if queryValue(request, "Filters") == "IsFavorite", queryValue(request, "IncludeItemTypes") == "Audio" {
                return list([track("t1", "One More Time", favorite: true), track("t2", "Aerodynamic", favorite: true)])
            }
            return list([])
        }
        XCTAssertTrue(JellyfinBrowseID.isFavorites("VLjellyfin:playlist:favorites"))
        XCTAssertFalse(JellyfinBrowseID.isFavorites("VLjellyfin:playlist:p1"))
        let page = try await makeLibrary().songPage(browseId: "VLjellyfin:playlist:favorites")
        XCTAssertEqual(page.songs.map(\.videoId), ["jellyfin:t1", "jellyfin:t2"])
        XCTAssertEqual(page.title, "Favorite songs")
        XCTAssertEqual(page.owned, false, "not a playlist to rename, delete or add to")
        let all = try await makeLibrary().allSongs(browseId: "VLjellyfin:playlist:favorites")
        XCTAssertEqual(all.count, 2, "Download all reads the same list")
    }

    func testPlaylistsAreListedWithTheirSizeAndOpenUnderAVLId() async throws {
        onItems { _ in list([playlistItem("p1", "Road trip", count: 1), playlistItem("p2", "Focus", count: 30)]) }
        let playlists = try await makeLibrary().userPlaylists()
        XCTAssertEqual(playlists.map(\.title), ["Road trip", "Focus"])
        XCTAssertEqual(playlists[0].subtitle, "1 song")
        XCTAssertEqual(playlists[1].subtitle, "30 songs")
        XCTAssertEqual(playlists[0].browseId, "VLjellyfin:playlist:p1")
        XCTAssertEqual(BrowseType.of(browseId: playlists[0].browseId), .playlist)
        XCTAssertEqual(JellyfinBrowseID.itemId(of: playlists[0].browseId), "p1")
    }

    func testAShelfsSeeAllMatchesItsCards() async throws {
        onItems { request in
            XCTAssertEqual(queryValue(request, "SortBy"), "SortName")
            return list([album("al1", "Discovery"), album("al2", "Homework")])
        }
        let cards = try await makeLibrary().shelfItems(browseId: JellyfinMusicLibrary.ShelfID.albums)
        XCTAssertEqual(cards.map(\.title), ["Discovery", "Homework"])
        let unknown = try await makeLibrary().shelfItems(browseId: "jellyfin:shelf:nope")
        XCTAssertTrue(unknown.isEmpty)
    }

    // MARK: Pages

    func testAnAlbumPageListsItsTracksInDiscOrderAndTellsWhetherItIsHearted() async throws {
        onItems { request in
            if queryValue(request, "Ids") == "al1" { return list([album("al1", "Discovery", favorite: true)]) }
            XCTAssertEqual(queryValue(request, "ParentId"), "al1")
            XCTAssertEqual(queryValue(request, "SortBy"), "ParentIndexNumber,IndexNumber,SortName")
            return list([track("t1", "One More Time"), track("t2", "Aerodynamic")])
        }
        let page = try await makeLibrary().songPage(browseId: "jellyfin:album:al1")
        XCTAssertEqual(page.title, "Discovery")
        XCTAssertEqual(page.songs.map(\.title), ["One More Time", "Aerodynamic"])
        XCTAssertEqual(page.saved, true)
        XCTAssertEqual(page.saveId, "jellyfin:album:al1")
        XCTAssertNil(page.owned)
    }

    func testAPlaylistPageKeepsEachEntrysIdSoItCanBeRemoved() async throws {
        onItems { request in
            queryValue(request, "Ids") == "p1" ? list([playlistItem("p1", "Road trip", count: 2)]) : list([])
        }
        stub.register(host: "jf.example.com", path: "/Playlists/p1/Items", method: "GET") { _ in
            list([track("t1", "One More Time", entry: "e1"), track("t1", "One More Time", entry: "e2")])
        }
        let page = try await makeLibrary().songPage(browseId: "VLjellyfin:playlist:p1")
        XCTAssertEqual(page.songs.map(\.setVideoId), ["e1", "e2"], "the same song twice is two entries")
        XCTAssertEqual(page.owned, true)
        XCTAssertNil(page.saved)
    }

    func testAnArtistPageHasTopSongsAlbumsAndAFollowStateThatIsAHeart() async throws {
        onItems { request in
            if queryValue(request, "Ids") == "ar1" { return list([artistItem("ar1", "Daft Punk", favorite: true)]) }
            if queryValue(request, "IncludeItemTypes") == "MusicAlbum" {
                return queryValue(request, "AlbumArtistIds") == "ar1"
                    ? list([album("al1", "Discovery")]) : list([album("al1", "Discovery"), album("al9", "Tron Legacy", artist: "Various")])
            }
            XCTAssertEqual(queryValue(request, "ArtistIds"), "ar1")
            return list([track("t1", "One More Time")])
        }
        let page = try await makeLibrary().artistPage(browseId: "jellyfin:artist:ar1")
        XCTAssertEqual(page.name, "Daft Punk")
        XCTAssertEqual(page.songs.map(\.title), ["One More Time"])
        XCTAssertEqual(page.sections.map(\.title), ["Albums", "Appears on"])
        XCTAssertEqual(page.sections[1].items.map(\.title), ["Tron Legacy"], "an album already listed isn't repeated")
        XCTAssertEqual(page.subscription, SubscriptionState(channelId: "ar1", subscribed: true))
        XCTAssertEqual(page.moreSongsBrowseId, "jellyfin:artist:ar1")
        XCTAssertTrue(page.thumbnailUrl?.contains("/Items/ar1/Images/Primary") == true)
    }

    // MARK: Radio

    func testRadioIsTheServersInstantMixWithoutTheSeed() async throws {
        stub.register(host: "jf.example.com", path: "/Items/t1/InstantMix", method: "GET") { request in
            XCTAssertEqual(queryValue(request, "Limit"), "50")
            return list([track("t1", "One More Time"), track("t2", "Aerodynamic")])
        }
        let songs = try await makeLibrary().radio(seed: "jellyfin:t1")
        XCTAssertEqual(songs.map(\.videoId), ["jellyfin:t2"])
    }

    // MARK: Favourites and plays

    func testHeartingUsesTheCurrentRouteAndFallsBackToTheOldOne() async throws {
        stub.register(host: "jf.example.com", path: "/UserFavoriteItems/t1", method: "POST") { _ in .status(404) }
        stub.register(host: "jf.example.com", path: "/Users/u1/FavoriteItems/t1", method: "POST") { _ in .status(200) }
        stub.register(host: "jf.example.com", path: "/UserFavoriteItems/t1", method: "DELETE") { _ in .status(404) }
        stub.register(host: "jf.example.com", path: "/Users/u1/FavoriteItems/t1", method: "DELETE") { _ in .status(200) }
        let library = makeLibrary()
        try await library.setFavorite(id: "jellyfin:t1", favorite: true)
        XCTAssertEqual(stub.requests(toPath: "/Users/u1/FavoriteItems/t1").map(\.httpMethod), ["POST"])
        try await library.setFavorite(id: "jellyfin:t1", favorite: false)
        XCTAssertEqual(stub.requests(toPath: "/Users/u1/FavoriteItems/t1").map(\.httpMethod), ["POST", "DELETE"])
    }

    func testAnAlbumOrAnArtistIsHeartedByItsBrowseId() async throws {
        stub.register(host: "jf.example.com", path: "/UserFavoriteItems/al1", method: "POST") { request in
            XCTAssertEqual(queryValue(request, "userId"), "u1")
            return .status(200)
        }
        try await makeLibrary().setFavorite(id: "jellyfin:album:al1", favorite: true)
        XCTAssertEqual(stub.requests(toPath: "/UserFavoriteItems/al1").count, 1)
    }

    func testAServerErrorOnAHeartIsNotSwallowed() async {
        stub.register(host: "jf.example.com", path: "/UserFavoriteItems/t1", method: "POST") { _ in .status(500) }
        do {
            try await makeLibrary().setFavorite(id: "jellyfin:t1", favorite: true)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? JellyfinError, JellyfinError("Server answered 500"))
        }
        XCTAssertTrue(stub.requests(toPath: "/Users/u1/FavoriteItems/t1").isEmpty, "only a missing route falls back")
    }

    func testTheHeartedSongsCanSeedTheHeartOnRowsThatArriveWithoutOne() async throws {
        onItems { request in
            XCTAssertEqual(queryValue(request, "Filters"), "IsFavorite")
            return list([track("t1", "One More Time", favorite: true), track("t2", "Aerodynamic", favorite: true)])
        }
        let ids = try await makeLibrary().favoriteSongIds()
        XCTAssertEqual(ids, ["jellyfin:t1", "jellyfin:t2"])
    }

    func testAPlayIsCountedOnlyForAJellyfinRow() async throws {
        stub.register(host: "jf.example.com", path: "/UserPlayedItems/t1", method: "POST") { _ in .status(200) }
        let library = makeLibrary()
        try await library.markPlayed(videoId: "jellyfin:t1")
        try await library.markPlayed(videoId: "dQw4w9WgXcQ")
        XCTAssertEqual(stub.requests(toPath: "/UserPlayedItems/t1").count, 1)
        XCTAssertEqual(stub.requests.filter { $0.url?.path.contains("Played") == true }.count, 1)
    }

    // MARK: Playlists

    func testCreatingAPlaylistSendsItsNameAndTracksAndReturnsTheServersId() async throws {
        stub.register(host: "jf.example.com", path: "/Playlists", method: "POST") { _ in .json(#"{"Id":"newp"}"#) }
        let id = try await makeLibrary().createPlaylist(title: "Road trip", videoIds: ["jellyfin:t1", "dQw4w9WgXcQ", "jellyfin:t2"])
        XCTAssertEqual(id, "jellyfin:playlist:newp")
        let body = try XCTUnwrap(stub.requests(toPath: "/Playlists").first?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["Name"] as? String, "Road trip")
        XCTAssertEqual(body["Ids"] as? [String], ["t1", "t2"], "only the server's own tracks go in")
        XCTAssertEqual(body["UserId"] as? String, "u1")
        XCTAssertEqual(body["MediaType"] as? String, "Audio")
    }

    func testEditingAPlaylistAddsRemovesRenamesAndDeletes() async throws {
        stub.register(host: "jf.example.com", path: "/Playlists/p1/Items", method: "POST") { _ in .status(204) }
        stub.register(host: "jf.example.com", path: "/Playlists/p1/Items", method: "DELETE") { _ in .status(204) }
        stub.register(host: "jf.example.com", path: "/Playlists/p1", method: "POST") { _ in .status(204) }
        stub.register(host: "jf.example.com", path: "/Items/p1", method: "DELETE") { _ in .status(204) }
        let library = makeLibrary()
        try await library.addToPlaylist(playlistId: "jellyfin:playlist:p1", videoIds: ["jellyfin:t1", "jellyfin:t2"])
        try await library.removeFromPlaylist(playlistId: "VLjellyfin:playlist:p1", entryIds: ["e1", "e2"])
        try await library.renamePlaylist(playlistId: "jellyfin:playlist:p1", title: "Renamed")
        try await library.deletePlaylist(playlistId: "jellyfin:playlist:p1")

        let add = try XCTUnwrap(stub.requests(toPath: "/Playlists/p1/Items").first { $0.httpMethod == "POST" })
        XCTAssertEqual(queryValue(add, "ids"), "t1,t2")
        XCTAssertEqual(queryValue(add, "userId"), "u1")
        let remove = try XCTUnwrap(stub.requests(toPath: "/Playlists/p1/Items").first { $0.httpMethod == "DELETE" })
        XCTAssertEqual(queryValue(remove, "entryIds"), "e1,e2")
        let rename = try XCTUnwrap(stub.requests(toPath: "/Playlists/p1").first?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(rename, ["Name": "Renamed"])
        XCTAssertEqual(stub.requests(toPath: "/Items/p1").count, 1)
    }

    func testAddingNothingToAPlaylistSendsNothing() async throws {
        try await makeLibrary().addToPlaylist(playlistId: "jellyfin:playlist:p1", videoIds: ["dQw4w9WgXcQ"])
        XCTAssertTrue(stub.requests.isEmpty)
    }
}
