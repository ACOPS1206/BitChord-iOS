import BitChordCore
import Foundation

// The Jellyfin server as the app's music catalogue: what YouTube Music's repository answers for
// Home, Explore, Search, Library, History and the album / artist / playlist pages, answered from
// the listener's own server and shaped as the same Core types, so the screens that draw one draw the
// other. iOS-only (the Android app has no Jellyfin source).
//
// Titles here are plain English; the app localises the shelf titles it knows (ShelfLocalization).
// Nothing is cached: every call asks the server again, which keeps a library that changes on the
// server (a scan, a favourite from another client) honest.

/// A release, playlist or genre page: its header, its tracks and what can be done to it.
public struct JellyfinSongPage: Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var songs: [Song]
    public var description: String?
    /// Whether an album is hearted (the Jellyfin counterpart of "in the library"); nil when the
    /// page isn't one that can be saved.
    public var saved: Bool?
    /// Whether the playlist is the listener's to edit; nil for an album or genre.
    public var owned: Bool?
    /// The id the save toggle takes (the page's own browse id).
    public var saveId: String?
}

public struct JellyfinMusicLibrary: Sendable {
    /// Ids of the shelves a "See all" opens, so a card row and its full page agree.
    public enum ShelfID {
        public static let albums = "jellyfin:shelf:albums"
        public static let artists = "jellyfin:shelf:artists"
        public static let playlists = "jellyfin:shelf:playlists"
        public static let recentAlbums = "jellyfin:shelf:recent-albums"
        public static let favoriteAlbums = "jellyfin:shelf:favorite-albums"
        public static let randomAlbums = "jellyfin:shelf:random-albums"
        public static let favoriteSongs = "jellyfin:shelf:favorite-songs"
        public static let mostPlayed = "jellyfin:shelf:most-played"
        public static let recentlyPlayed = "jellyfin:shelf:recently-played"
    }

    /// How many cards a Home or Library shelf shows before "See all".
    static let shelfSize = 20

    private let client: JellyfinClient
    let credentials: JellyfinCredentials

    public init(credentials: JellyfinCredentials, client: JellyfinClient) {
        self.credentials = credentials
        self.client = client
    }

    public var isConfigured: Bool { credentials.isConfigured }
    var root: String { credentials.rootUrl }

    // MARK: - Mapping

    func song(_ track: JellyfinClient.Track) -> Song {
        JellyfinRepository.song(for: track, root: root)
    }

    func thumbnail(_ entity: JellyfinClient.Entity) -> String? {
        entity.imageTag.map { JellyfinConfig.imageUrl(root: root, itemId: entity.id, tag: $0) }
    }

    static func browseId(_ entity: JellyfinClient.Entity) -> String {
        switch entity.kind {
        case .album: return JellyfinBrowseID.album(entity.id)
        case .artist: return JellyfinBrowseID.artist(entity.id)
        case .playlist: return JellyfinBrowseID.playlist(entity.id)
        case .genre: return JellyfinBrowseID.genre(entity.id)
        }
    }

    static func subtitle(_ entity: JellyfinClient.Entity) -> String {
        switch entity.kind {
        case .album:
            return ["Album", entity.albumArtist, entity.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ")
        case .artist:
            return "Artist"
        case .playlist:
            return ["Playlist", entity.childCount.map { "\($0) \($0 == 1 ? "song" : "songs")" }].compactMap { $0 }.joined(separator: " • ")
        case .genre:
            return "Genre"
        }
    }

    func browseItem(_ entity: JellyfinClient.Entity) -> BrowseItem {
        let type: BrowseType = entity.kind == .album ? .album : entity.kind == .artist ? .artist : .playlist
        return BrowseItem(
            browseId: Self.browseId(entity),
            title: entity.name,
            subtitle: Self.subtitle(entity),
            thumbnailUrl: thumbnail(entity),
            type: type
        )
    }

    func shelfItem(_ entity: JellyfinClient.Entity) -> ShelfItem {
        ShelfItem(title: entity.name, subtitle: Self.subtitle(entity), thumbnailUrl: thumbnail(entity), videoId: nil, browseId: Self.browseId(entity))
    }

    func shelfItem(_ song: Song) -> ShelfItem {
        ShelfItem(title: song.title, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, videoId: song.videoId, browseId: nil)
    }

    private func shelf(_ title: String, songs: [Song], more: String? = nil) -> HomeShelf? {
        songs.isEmpty ? nil : HomeShelf(title: title, items: songs.map(shelfItem), moreBrowseId: more)
    }

    private func shelf(_ title: String, entities: [JellyfinClient.Entity], more: String? = nil) -> HomeShelf? {
        entities.isEmpty ? nil : HomeShelf(title: title, items: entities.map(shelfItem), moreBrowseId: more)
    }

    // MARK: - Queries

    private func songs(_ configure: (inout JellyfinClient.Query) -> Void, limit: Int? = nil) async throws -> [Song] {
        var query = JellyfinClient.Query.tracks()
        configure(&query)
        query.limit = limit
        return try await client.tracks(credentials, query).map(song)
    }

    private func albums(_ configure: (inout JellyfinClient.Query) -> Void, limit: Int? = nil) async throws -> [JellyfinClient.Entity] {
        var query = JellyfinClient.Query.albums()
        configure(&query)
        query.limit = limit
        return try await client.entities(credentials, query)
    }

    private func recentlyPlayedSongs(limit: Int) async throws -> [Song] {
        try await songs({ $0.filters = ["IsPlayed"]; $0.sortBy = ["DatePlayed"]; $0.descending = true }, limit: limit)
    }

    private func favoriteSongs(limit: Int?) async throws -> [Song] {
        try await songs({ $0.filters = ["IsFavorite"]; $0.sortBy = ["SortName"] }, limit: limit)
    }

    private func mostPlayedSongs(limit: Int) async throws -> [Song] {
        try await songs({ $0.filters = ["IsPlayed"]; $0.sortBy = ["PlayCount"]; $0.descending = true }, limit: limit)
    }

    private func recentAlbums(limit: Int?) async throws -> [JellyfinClient.Entity] {
        try await albums({ $0.sortBy = ["DateCreated"]; $0.descending = true }, limit: limit)
    }

    private func randomAlbums(limit: Int) async throws -> [JellyfinClient.Entity] {
        try await albums({ $0.sortBy = ["Random"] }, limit: limit)
    }

    private func favoriteAlbums(limit: Int?) async throws -> [JellyfinClient.Entity] {
        try await albums({ $0.filters = ["IsFavorite"]; $0.sortBy = ["SortName"] }, limit: limit)
    }

    private func allAlbums(limit: Int?) async throws -> [JellyfinClient.Entity] {
        try await albums({ $0.sortBy = ["SortName"] }, limit: limit)
    }

    private func allArtists(limit: Int?) async throws -> [JellyfinClient.Entity] {
        var query = JellyfinClient.Query()
        query.sortBy = ["SortName"]
        query.limit = limit
        return try await client.albumArtists(credentials, query)
    }

    private func playlistEntities() async throws -> [JellyfinClient.Entity] {
        var query = JellyfinClient.Query.playlists()
        query.sortBy = ["SortName"]
        return try await client.entities(credentials, query)
    }

    // MARK: - Home

    /// The Home feed: recent plays, new and favourite music, and a few albums to wander into.
    /// A shelf the server can't fill is left out; the feed fails only when nothing answered.
    public func home() async throws -> [HomeShelf] {
        let size = Self.shelfSize
        async let played = attempt { try await self.recentlyPlayedSongs(limit: size) }
        async let added = attempt { try await self.recentAlbums(limit: size) }
        async let favorites = attempt { try await self.favoriteSongs(limit: size) }
        async let most = attempt { try await self.mostPlayedSongs(limit: size) }
        async let random = attempt { try await self.randomAlbums(limit: size) }
        let results: [Result<HomeShelf?, Error>] = [
            await played.map { shelf("Recently played", songs: $0, more: ShelfID.recentlyPlayed) },
            await added.map { shelf("Recently added", entities: $0, more: ShelfID.recentAlbums) },
            await favorites.map { shelf("Favorite songs", songs: $0, more: ShelfID.favoriteSongs) },
            await most.map { shelf("Most played", songs: $0, more: ShelfID.mostPlayed) },
            await random.map { shelf("Albums to explore", entities: $0, more: ShelfID.randomAlbums) },
        ]
        return try Self.collect(results)
    }

    /// The "Recently played" row alone, which Home refreshes after each listen.
    public func recentlyPlayedShelf() async throws -> HomeShelf? {
        shelf("Recently played", songs: try await recentlyPlayedSongs(limit: Self.shelfSize), more: ShelfID.recentlyPlayed)
    }

    /// The ids of every song the listener has hearted, to seed the heart on rows that arrive
    /// without one (Home cards, search hits, the player).
    public func favoriteSongIds() async throws -> Set<String> {
        Set(try await favoriteSongs(limit: nil).map(\.videoId))
    }

    /// Plays, newest first.
    public func history() async throws -> [Song] {
        try await recentlyPlayedSongs(limit: 200)
    }

    // MARK: - Genres (Explore)

    public func genres() async throws -> [MoodGenreSection] {
        let genres = try await client.genres(credentials)
        guard !genres.isEmpty else { return [] }
        let items = genres.map { MoodGenre(title: $0.name, browseId: JellyfinBrowseID.genre($0.id), params: nil, thumbnailUrl: thumbnail($0)) }
        return [MoodGenreSection(title: "Genres", items: items)]
    }

    public func genreShelves(browseId: String) async throws -> [HomeShelf] {
        guard let id = JellyfinBrowseID.itemId(of: browseId) else { return [] }
        async let albumRows = attempt { try await self.albums({ $0.genreIds = [id]; $0.sortBy = ["SortName"] }, limit: 40) }
        async let songRows = attempt { try await self.songs({ $0.genreIds = [id]; $0.sortBy = ["Random"] }, limit: 40) }
        let results: [Result<HomeShelf?, Error>] = [
            await albumRows.map { shelf("Albums", entities: $0) },
            await songRows.map { shelf("Songs", songs: $0) },
        ]
        return try Self.collect(results)
    }

    /// A cover for a genre button: its first album's.
    public func genreArtwork(browseId: String) async throws -> String? {
        guard let id = JellyfinBrowseID.itemId(of: browseId) else { return nil }
        let albums = try await albums({ $0.genreIds = [id]; $0.sortBy = ["SortName"] }, limit: 8)
        return albums.compactMap { thumbnail($0) }.first
    }

    // MARK: - Search

    public func search(query text: String, filter: SearchFilter) async throws -> [SearchResult] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let mixed = filter == .all
        async let songRows = attempt { () -> [Song] in
            guard filter == .songs || mixed else { return [] }
            return try await self.songs({ $0.searchTerm = term }, limit: mixed ? 6 : 40)
        }
        async let albumRows = attempt { () -> [JellyfinClient.Entity] in
            guard filter == .albums || mixed else { return [] }
            return try await self.albums({ $0.searchTerm = term }, limit: mixed ? 5 : 40)
        }
        async let artistRows = attempt { () -> [JellyfinClient.Entity] in
            guard filter == .artists || mixed else { return [] }
            var query = JellyfinClient.Query()
            query.searchTerm = term
            query.limit = mixed ? 5 : 40
            return try await self.client.artists(self.credentials, query)
        }
        async let playlistRows = attempt { () -> [JellyfinClient.Entity] in
            guard filter == .playlists || mixed else { return [] }
            var query = JellyfinClient.Query.playlists()
            query.searchTerm = term
            query.limit = mixed ? 3 : 40
            return try await self.client.entities(self.credentials, query)
        }
        let results: [Result<[SearchResult], Error>] = [
            await songRows.map { rows in rows.enumerated().map { index, song in mixed && index == 0 ? .topTrack(song) : .track(song) } },
            await artistRows.map { $0.map { .browse(self.browseItem($0)) } },
            await albumRows.map { $0.map { .browse(self.browseItem($0)) } },
            await playlistRows.map { $0.map { .browse(self.browseItem($0)) } },
        ]
        return try Self.collectLists(results).flatMap { $0 }
    }

    /// Completions for the search box: the names of the best few matches.
    public func suggestions(for input: String) async throws -> [String] {
        let rows = try await search(query: input, filter: .all)
        var seen = Set<String>()
        var names: [String] = []
        for row in rows {
            let name: String
            switch row {
            case .topTrack(let song), .track(let song): name = song.title
            case .browse(let item): name = item.title
            }
            if seen.insert(name.lowercased()).inserted { names.append(name) }
        }
        return Array(names.prefix(8))
    }

    // MARK: - Library

    /// What the Library screen calls the shelf of the listener's playlists, which it looks for by
    /// name (it leads that shelf with the tile that makes a new one). The same as the YouTube
    /// feed's, which this module cannot see.
    static let playlistsShelfTitle = "Playlists"

    /// The listener's library: hearted songs, and shelves for their playlists and for the albums and
    /// artists on the server.
    public func library() async throws -> LibraryPage {
        async let liked = attempt { try await self.favoriteSongs(limit: 2_000) }
        async let favoriteCover = attempt { try await self.favoriteSongs(limit: 1) }
        async let playlistRows = attempt { try await self.playlistEntities() }
        async let albumRows = attempt { try await self.allAlbums(limit: Self.shelfSize * 2) }
        async let artistRows = attempt { try await self.allArtists(limit: Self.shelfSize * 2) }
        async let favoriteAlbumRows = attempt { try await self.favoriteAlbums(limit: Self.shelfSize) }
        let coverResult = await favoriteCover
        let shelves: [Result<HomeShelf?, Error>] = [
            // Opened under the "VL" id, as the YouTube feed's playlists are and as the picker and the
            // rename and delete paths name them, so the store matches a card to its playlist.
            // Led by the hearted songs as a playlist of their own, as Liked Music leads YouTube's.
            await playlistRows.map { rows in
                let favorites = ShelfItem(title: "Favorite songs", subtitle: "Playlist",
                                          thumbnailUrl: (try? coverResult.get())?.first?.thumbnailUrl, videoId: nil,
                                          browseId: "VL" + JellyfinBrowseID.favorites)
                return HomeShelf(
                    title: Self.playlistsShelfTitle,
                    items: [favorites] + rows.map { entity in
                        ShelfItem(title: entity.name, subtitle: Self.subtitle(entity), thumbnailUrl: self.thumbnail(entity),
                                  videoId: nil, browseId: "VL" + Self.browseId(entity))
                    },
                    moreBrowseId: ShelfID.playlists
                )
            },
            await favoriteAlbumRows.map { shelf("Favorite albums", entities: $0, more: ShelfID.favoriteAlbums) },
            await albumRows.map { shelf("Albums", entities: $0, more: ShelfID.albums) },
            await artistRows.map { shelf("Artists", entities: $0, more: ShelfID.artists) },
        ]
        let likedResult = await liked
        let shelfRows = try Self.collect(shelves)
        // The library is empty only when every part failed; one that answered is shown.
        if case .failure(let error) = likedResult, shelfRows.isEmpty { throw error }
        return LibraryPage(likedSongs: (try? likedResult.get()) ?? [], librarySongs: [], shelves: shelfRows)
    }

    public func userPlaylists() async throws -> [UserPlaylist] {
        try await playlistEntities().map {
            UserPlaylist(
                playlistId: JellyfinBrowseID.playlist($0.id),
                title: $0.name,
                subtitle: $0.childCount.map { "\($0) \($0 == 1 ? "song" : "songs")" } ?? "",
                thumbnailUrl: thumbnail($0)
            )
        }
    }

    /// The cards behind a "See all" (the ``ShelfID`` ids).
    public func shelfItems(browseId: String) async throws -> [ShelfItem] {
        switch browseId {
        case ShelfID.albums: return try await allAlbums(limit: nil).map(shelfItem)
        case ShelfID.artists: return try await allArtists(limit: nil).map(shelfItem)
        case ShelfID.playlists: return try await playlistEntities().map(shelfItem)
        case ShelfID.recentAlbums: return try await recentAlbums(limit: 200).map(shelfItem)
        case ShelfID.favoriteAlbums: return try await favoriteAlbums(limit: nil).map(shelfItem)
        case ShelfID.randomAlbums: return try await randomAlbums(limit: 60).map(shelfItem)
        case ShelfID.favoriteSongs: return try await favoriteSongs(limit: nil).map(shelfItem)
        case ShelfID.mostPlayed: return try await mostPlayedSongs(limit: 100).map(shelfItem)
        case ShelfID.recentlyPlayed: return try await recentlyPlayedSongs(limit: 100).map(shelfItem)
        default: return []
        }
    }

    // MARK: - Pages

    /// An album, playlist or genre page.
    public func songPage(browseId: String) async throws -> JellyfinSongPage {
        guard let id = JellyfinBrowseID.itemId(of: browseId), let kind = JellyfinBrowseID.kind(of: browseId) else {
            throw JellyfinError("Not a Jellyfin page")
        }
        if JellyfinBrowseID.isFavorites(browseId) {
            let songs = try await everyFavoriteSong()
            return JellyfinSongPage(title: "Favorite songs", subtitle: "Playlist", thumbnailUrl: songs.first?.thumbnailUrl,
                                    songs: songs, description: nil, saved: nil, owned: false, saveId: nil)
        }
        let entity = try await client.entity(credentials, id: id)
        let isGenre = browseId.contains(JellyfinBrowseID.genrePrefix)
        let tracks: [JellyfinClient.Track]
        if kind == .playlist, !isGenre {
            tracks = try await client.playlistTracks(credentials, playlistId: id)
        } else {
            var query = JellyfinClient.Query.tracks()
            if isGenre {
                query.genreIds = [id]
                query.sortBy = ["SortName"]
            } else {
                query.parentId = id
                query.sortBy = ["ParentIndexNumber", "IndexNumber", "SortName"]
            }
            tracks = try await client.tracks(credentials, query, maxItems: 5_000)
        }
        let isAlbum = kind == .album
        let isPlaylist = kind == .playlist && !isGenre
        let songs = tracks.map(song)
        return JellyfinSongPage(
            title: entity?.name ?? songs.first?.albumName ?? "",
            subtitle: entity.map(Self.subtitle) ?? "",
            thumbnailUrl: entity.flatMap(thumbnail),
            songs: songs,
            description: entity?.overview.flatMap { $0.isEmpty ? nil : $0 },
            saved: isAlbum ? entity?.isFavorite ?? false : nil,
            owned: isPlaylist ? true : nil,
            saveId: isAlbum ? browseId : nil
        )
    }

    /// An artist page: their most played songs, then their albums.
    public func artistPage(browseId: String) async throws -> ArtistPage {
        guard let id = JellyfinBrowseID.itemId(of: browseId) else { throw JellyfinError("Not a Jellyfin artist") }
        async let entityResult = attempt { try await self.client.entity(self.credentials, id: id) }
        async let topResult = attempt { try await self.songs({ $0.artistIds = [id]; $0.sortBy = ["PlayCount", "SortName"]; $0.descending = true }, limit: 10) }
        async let albumResult = attempt { try await self.albums({ $0.albumArtistIds = [id]; $0.sortBy = ["ProductionYear", "SortName"]; $0.descending = true }, limit: 100) }
        async let appearsResult = attempt { try await self.albums({ $0.artistIds = [id]; $0.sortBy = ["ProductionYear", "SortName"]; $0.descending = true }, limit: 100) }
        let (entityRow, top, own, appears) = (await entityResult, await topResult, await albumResult, await appearsResult)
        let entity = (try? entityRow.get()) ?? nil
        let ownAlbums = (try? own.get()) ?? []
        let ownIds = Set(ownAlbums.map(\.id))
        let features = ((try? appears.get()) ?? []).filter { !ownIds.contains($0.id) }
        if entity == nil, case .failure(let error) = top { throw error }
        let sections = [
            shelf("Albums", entities: ownAlbums),
            shelf("Appears on", entities: features),
        ].compactMap { $0 }
        return ArtistPage(
            songs: (try? top.get()) ?? [],
            moreSongsBrowseId: browseId,
            sections: sections,
            thumbnailUrl: entity.flatMap(thumbnail),
            name: entity?.name,
            description: entity?.overview.flatMap { $0.isEmpty ? nil : $0 },
            // Following an artist is hearting it, the one verb Jellyfin has for it.
            subscription: entity.map { SubscriptionState(channelId: $0.id, subscribed: $0.isFavorite) }
        )
    }

    /// Every song of an artist, or of an album, playlist or genre.
    public func allSongs(browseId: String) async throws -> [Song] {
        guard let id = JellyfinBrowseID.itemId(of: browseId) else { return [] }
        if JellyfinBrowseID.kind(of: browseId) == .artist {
            return try await songs({ $0.artistIds = [id]; $0.sortBy = ["Album", "ParentIndexNumber", "IndexNumber", "SortName"] }, limit: nil)
        }
        return try await songPage(browseId: browseId).songs
    }

    // MARK: - Whole-library lists (offline saving)

    /// The most songs ``everySong(maxItems:)`` will list. Far past any home library; a bound so a
    /// server that keeps answering with rows cannot make the walk endless.
    public static let wholeLibraryLimit = 100_000

    /// Every song on the server, grouped by artist then album in track order, so a download of the
    /// lot finishes one album before starting the next.
    public func everySong(maxItems: Int = JellyfinMusicLibrary.wholeLibraryLimit) async throws -> [Song] {
        var query = JellyfinClient.Query.tracks()
        query.sortBy = ["AlbumArtist", "Album", "ParentIndexNumber", "IndexNumber", "SortName"]
        return try await client.tracks(credentials, query, maxItems: maxItems).map(song)
    }

    /// Every hearted song on the server (the list behind "Favorite songs").
    public func everyFavoriteSong(maxItems: Int = JellyfinMusicLibrary.wholeLibraryLimit) async throws -> [Song] {
        var query = JellyfinClient.Query.tracks()
        query.filters = ["IsFavorite"]
        query.sortBy = ["SortName"]
        return try await client.tracks(credentials, query, maxItems: maxItems).map(song)
    }

    // MARK: - Radio

    /// A mix seeded from a track (or an album, artist or playlist), without the seed itself.
    public func radio(seed: String) async throws -> [Song] {
        let itemId = JellyfinConfig.itemIdOf(seed) ?? JellyfinBrowseID.itemId(of: seed) ?? seed
        return try await client.instantMix(credentials, itemId: itemId).map(song).filter { $0.videoId != seed }
    }

    // MARK: - Favourites and plays

    public func isFavorite(videoId: String) async throws -> Bool {
        guard let id = JellyfinConfig.itemIdOf(videoId) else { return false }
        return try await client.item(credentials, id: id)?.userData?.isFavorite ?? false
    }

    /// Hearts a song, an album (by browse id) or an artist (by item id).
    public func setFavorite(id: String, favorite: Bool) async throws {
        let itemId = JellyfinConfig.itemIdOf(id) ?? JellyfinBrowseID.itemId(of: id) ?? id
        try await client.setFavorite(credentials, itemId: itemId, favorite: favorite)
    }

    /// Counts a listen. A row that isn't Jellyfin's is ignored.
    public func markPlayed(videoId: String) async throws {
        guard let id = JellyfinConfig.itemIdOf(videoId) else { return }
        try await client.markPlayed(credentials, itemId: id)
    }

    // MARK: - Playlists

    private static func playlistItemId(_ playlistId: String) -> String {
        JellyfinBrowseID.itemId(of: playlistId) ?? playlistId
    }

    private static func itemIds(_ videoIds: [String]) -> [String] {
        videoIds.compactMap(JellyfinConfig.itemIdOf)
    }

    /// Makes a playlist; returns its id the way ``userPlaylists()`` names it.
    public func createPlaylist(title: String, videoIds: [String]) async throws -> String {
        let id = try await client.createPlaylist(credentials, name: title, itemIds: Self.itemIds(videoIds))
        return JellyfinBrowseID.playlist(id)
    }

    public func addToPlaylist(playlistId: String, videoIds: [String]) async throws {
        try await client.addToPlaylist(credentials, playlistId: Self.playlistItemId(playlistId), itemIds: Self.itemIds(videoIds))
    }

    /// Removes the entries named by their playlist-entry ids (``Song/setVideoId``).
    public func removeFromPlaylist(playlistId: String, entryIds: [String]) async throws {
        try await client.removeFromPlaylist(credentials, playlistId: Self.playlistItemId(playlistId), entryIds: entryIds)
    }

    public func renamePlaylist(playlistId: String, title: String) async throws {
        try await client.renamePlaylist(credentials, playlistId: Self.playlistItemId(playlistId), name: title)
    }

    public func deletePlaylist(playlistId: String) async throws {
        try await client.deleteItem(credentials, itemId: Self.playlistItemId(playlistId))
    }

    // MARK: - Helpers

    private func attempt<T: Sendable>(_ operation: @Sendable () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await operation()) } catch { return .failure(error) }
    }

    /// The values of the parts that answered, in order. Fails with the first error only when no
    /// part answered at all, so one slow or refused query doesn't blank a whole screen.
    private static func collect<T>(_ results: [Result<T?, Error>]) throws -> [T] {
        var values: [T] = []
        var firstError: Error?
        var answered = false
        for result in results {
            switch result {
            case .success(let value):
                answered = true
                if let value { values.append(value) }
            case .failure(let error):
                firstError = firstError ?? error
            }
        }
        if !answered, let firstError { throw firstError }
        return values
    }

    private static func collectLists<T>(_ results: [Result<[T], Error>]) throws -> [[T]] {
        try collect(results.map { $0.map { Optional($0) } })
    }
}
