import BitChordCore
import Foundation

// The rest of Jellyfin's music API that the app's Home, Search, Library and detail pages are built
// from: filtered and sorted item queries, artists, genres, playlists, favourites, play marks and
// instant mixes. iOS-only (the Android app has no Jellyfin source).
//
// Every call goes through `authorized`, so the token stays in the header and a stale session is
// replaced once. Newer and older server routes are both spoken where Jellyfin renamed one.

extension JellyfinClient {
    /// An album, an artist, a playlist or a genre.
    public struct Entity: Hashable, Sendable {
        public enum Kind: String, Hashable, Sendable {
            case album, artist, playlist, genre

            init?(type: String?) {
                switch type {
                case "MusicAlbum": self = .album
                case "MusicArtist": self = .artist
                case "Playlist": self = .playlist
                case "MusicGenre": self = .genre
                default: return nil
                }
            }

            /// The `IncludeItemTypes` value that lists this kind.
            var itemType: String {
                switch self {
                case .album: return "MusicAlbum"
                case .artist: return "MusicArtist"
                case .playlist: return "Playlist"
                case .genre: return "MusicGenre"
                }
            }
        }

        public var id: String
        public var kind: Kind
        public var name: String
        /// An album's artist.
        public var albumArtist: String?
        public var year: Int?
        /// How many tracks (a playlist, an album) or albums (an artist) it holds, when the server says.
        public var childCount: Int?
        public var imageTag: String?
        public var overview: String?
        public var isFavorite: Bool

        public init(
            id: String,
            kind: Kind,
            name: String,
            albumArtist: String? = nil,
            year: Int? = nil,
            childCount: Int? = nil,
            imageTag: String? = nil,
            overview: String? = nil,
            isFavorite: Bool = false
        ) {
            self.id = id
            self.kind = kind
            self.name = name
            self.albumArtist = albumArtist
            self.year = year
            self.childCount = childCount
            self.imageTag = imageTag
            self.overview = overview
            self.isFavorite = isFavorite
        }
    }

    /// What one `/Items`-shaped request asks for. Empty fields are left out of the URL.
    public struct Query: Sendable {
        public var types: [String] = []
        public var recursive: Bool? = true
        public var sortBy: [String] = []
        public var descending = false
        public var filters: [String] = []
        public var parentId: String?
        public var artistIds: [String] = []
        public var albumArtistIds: [String] = []
        public var genreIds: [String] = []
        public var ids: [String] = []
        public var searchTerm: String?
        public var startIndex = 0
        public var limit: Int?
        /// Extra `Fields` beyond the ones every listing asks for.
        public var fields: [String] = []

        public init(types: [String] = []) { self.types = types }

        public static func tracks() -> Query { Query(types: ["Audio"]) }
        public static func albums() -> Query { Query(types: ["MusicAlbum"]) }
        public static func playlists() -> Query { Query(types: ["Playlist"]) }

        func queryItems(userId: String) -> [URLQueryItem] {
            var items = [URLQueryItem(name: "userId", value: userId)]
            func add(_ name: String, _ values: [String]) {
                if !values.isEmpty { items.append(URLQueryItem(name: name, value: values.joined(separator: ","))) }
            }
            add("IncludeItemTypes", types)
            if let recursive { items.append(URLQueryItem(name: "Recursive", value: recursive ? "true" : "false")) }
            add("SortBy", sortBy)
            if !sortBy.isEmpty, descending { items.append(URLQueryItem(name: "SortOrder", value: "Descending")) }
            add("Filters", filters)
            if let parentId { items.append(URLQueryItem(name: "ParentId", value: parentId)) }
            add("ArtistIds", artistIds)
            add("AlbumArtistIds", albumArtistIds)
            add("GenreIds", genreIds)
            add("Ids", ids)
            if let searchTerm, !searchTerm.isEmpty { items.append(URLQueryItem(name: "searchTerm", value: searchTerm)) }
            add("Fields", ["ChildCount", "Overview"] + fields)
            items.append(URLQueryItem(name: "EnableImageTypes", value: "Primary"))
            items.append(URLQueryItem(name: "ImageTypeLimit", value: "1"))
            items.append(URLQueryItem(name: "StartIndex", value: String(startIndex)))
            if let limit { items.append(URLQueryItem(name: "Limit", value: String(limit))) }
            return items
        }
    }

    /// One answered page: its rows and how many the query matches in all.
    struct Listing {
        var items: [JellyfinItem]
        var total: Int
    }

    // MARK: - Reading

    /// One page of `path` (`/Items` by default), as the raw rows.
    func listing(_ credentials: JellyfinCredentials, path: String = "/Items", _ query: Query) async throws -> Listing {
        let (body, response) = try await authorized(credentials) { session in
            var request = try self.makeRequest(credentials, path: path, query: query.queryItems(userId: session.userId))
            request.setValue(self.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
            return request
        }
        guard (200...299).contains(response.statusCode) else { throw JellyfinError(Self.describe(status: response.statusCode)) }
        // Some routes (InstantMix, Latest) answer a bare array on older servers.
        if let result = try? JSONDecoder().decode(JellyfinItemsResult.self, from: body) {
            return Listing(items: result.items, total: result.totalRecordCount ?? query.startIndex + result.items.count)
        }
        if let items = try? JSONDecoder().decode([JellyfinItem].self, from: body) {
            return Listing(items: items, total: query.startIndex + items.count)
        }
        throw JellyfinError("The server's library answer was not understood")
    }

    /// Up to `maxItems` rows of `path`, walked page by page. Stops on an empty page even when the
    /// total says more, so a server that lost items between pages can't hold the loop forever.
    func allItems(_ credentials: JellyfinCredentials, path: String = "/Items", _ query: Query, maxItems: Int = 5_000) async throws -> [JellyfinItem] {
        var rows: [JellyfinItem] = []
        var query = query
        while rows.count < maxItems {
            query.limit = min(Self.pageSize, maxItems - rows.count)
            let page = try await listing(credentials, path: path, query)
            rows.append(contentsOf: page.items)
            query.startIndex += page.items.count
            if page.items.isEmpty || query.startIndex >= page.total { break }
        }
        return rows
    }

    /// The tracks `query` matches (the first `limit` of them when one is set).
    public func tracks(_ credentials: JellyfinCredentials, _ query: Query, path: String = "/Items", maxItems: Int = 5_000) async throws -> [Track] {
        let rows = query.limit != nil
            ? try await listing(credentials, path: path, query).items
            : try await allItems(credentials, path: path, query, maxItems: maxItems)
        return rows.compactMap(\.track)
    }

    /// The albums, playlists or genres `query` matches.
    public func entities(_ credentials: JellyfinCredentials, _ query: Query, path: String = "/Items", maxItems: Int = 5_000) async throws -> [Entity] {
        let rows = query.limit != nil
            ? try await listing(credentials, path: path, query).items
            : try await allItems(credentials, path: path, query, maxItems: maxItems)
        return rows.compactMap(\.entity)
    }

    /// Artists with an album of their own (not every featured name). `/Artists` lists the others too.
    public func albumArtists(_ credentials: JellyfinCredentials, _ query: Query, maxItems: Int = 5_000) async throws -> [Entity] {
        var query = query
        query.types = []
        query.recursive = nil
        return try await entities(credentials, query, path: "/Artists/AlbumArtists", maxItems: maxItems)
    }

    /// Every artist, featured names included — what a search should find.
    public func artists(_ credentials: JellyfinCredentials, _ query: Query, maxItems: Int = 5_000) async throws -> [Entity] {
        var query = query
        query.types = []
        query.recursive = nil
        return try await entities(credentials, query, path: "/Artists", maxItems: maxItems)
    }

    public func genres(_ credentials: JellyfinCredentials, _ query: Query = Query(), maxItems: Int = 500) async throws -> [Entity] {
        var query = query
        query.types = []
        query.recursive = nil
        if query.sortBy.isEmpty { query.sortBy = ["SortName"] }
        return try await entities(credentials, query, path: "/MusicGenres", maxItems: maxItems)
    }

    /// One album, artist, playlist, genre or track by id.
    func item(_ credentials: JellyfinCredentials, id: String) async throws -> JellyfinItem? {
        var query = Query()
        query.ids = [id]
        query.recursive = true
        query.limit = 1
        return try await listing(credentials, query).items.first
    }

    public func entity(_ credentials: JellyfinCredentials, id: String) async throws -> Entity? {
        try await item(credentials, id: id)?.entity
    }

    /// The tracks of a playlist, in its order, each with the entry id removing it needs.
    public func playlistTracks(_ credentials: JellyfinCredentials, playlistId: String) async throws -> [Track] {
        var query = Query()
        query.recursive = nil
        return try await tracks(credentials, query, path: "/Playlists/\(playlistId)/Items", maxItems: 10_000)
    }

    /// An endless-radio style mix seeded from a track, album, artist, playlist or genre.
    public func instantMix(_ credentials: JellyfinCredentials, itemId: String, limit: Int = 50) async throws -> [Track] {
        var query = Query()
        query.recursive = nil
        query.limit = limit
        return try await tracks(credentials, query, path: "/Items/\(itemId)/InstantMix")
    }

    // MARK: - Writing

    /// Hearts or un-hearts any item. The route moved in Jellyfin 10.9; the old one is tried when the
    /// new one is not there.
    public func setFavorite(_ credentials: JellyfinCredentials, itemId: String, favorite: Bool) async throws {
        try await write(
            credentials,
            method: favorite ? "POST" : "DELETE",
            candidates: [
                { "/UserFavoriteItems/\(itemId)?userId=\($0)" },
                { "/Users/\($0)/FavoriteItems/\(itemId)" },
            ]
        )
    }

    /// Records a play, which is what lands the track in "recently played" and counts it.
    public func markPlayed(_ credentials: JellyfinCredentials, itemId: String) async throws {
        try await write(
            credentials,
            method: "POST",
            candidates: [
                { "/UserPlayedItems/\(itemId)?userId=\($0)" },
                { "/Users/\($0)/PlayedItems/\(itemId)" },
            ]
        )
    }

    /// Makes a playlist and returns its id.
    public func createPlaylist(_ credentials: JellyfinCredentials, name: String, itemIds: [String]) async throws -> String {
        let (body, response) = try await authorized(credentials) { session in
            var request = try self.makeRequest(credentials, path: "/Playlists")
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(self.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONEncoder().encode(CreatePlaylistRequest(name: name, ids: itemIds, userId: session.userId))
            return request
        }
        guard (200...299).contains(response.statusCode) else { throw JellyfinError(Self.describe(status: response.statusCode)) }
        guard let id = (try? JSONDecoder().decode(CreatePlaylistResult.self, from: body))?.id, !id.isEmpty else {
            throw JellyfinError("The server's answer was not understood")
        }
        return id
    }

    public func addToPlaylist(_ credentials: JellyfinCredentials, playlistId: String, itemIds: [String]) async throws {
        guard !itemIds.isEmpty else { return }
        let ids = itemIds.joined(separator: ",")
        try await write(credentials, method: "POST", candidates: [{ "/Playlists/\(playlistId)/Items?ids=\(ids)&userId=\($0)" }])
    }

    /// Removes entries by their ``Track/playlistItemId`` (not their track ids).
    public func removeFromPlaylist(_ credentials: JellyfinCredentials, playlistId: String, entryIds: [String]) async throws {
        guard !entryIds.isEmpty else { return }
        try await write(credentials, method: "DELETE", candidates: [{ _ in "/Playlists/\(playlistId)/Items?entryIds=\(entryIds.joined(separator: ","))" }])
    }

    public func renamePlaylist(_ credentials: JellyfinCredentials, playlistId: String, name: String) async throws {
        try await write(credentials, method: "POST", candidates: [{ _ in "/Playlists/\(playlistId)" }], json: ["Name": name])
    }

    /// Deletes a playlist (or any item the user may delete).
    public func deleteItem(_ credentials: JellyfinCredentials, itemId: String) async throws {
        try await write(credentials, method: "DELETE", candidates: [{ _ in "/Items/\(itemId)" }])
    }

    /// Sends a write to the first of `candidates` the server has a route for (a 404 or 405 moves on
    /// to the next), and fails on any other answer outside 2xx.
    private func write(
        _ credentials: JellyfinCredentials,
        method: String,
        candidates: [@Sendable (String) -> String],
        json: [String: String]? = nil
    ) async throws {
        var last = 404
        for candidate in candidates {
            let (_, response) = try await authorized(credentials) { session in
                let target = candidate(session.userId)
                let parts = target.split(separator: "?", maxSplits: 1).map(String.init)
                var query: [URLQueryItem] = []
                if parts.count == 2 {
                    query = URLComponents(string: "?" + parts[1])?.queryItems ?? []
                }
                var request = try self.makeRequest(credentials, path: parts[0], query: query)
                request.httpMethod = method
                request.setValue(self.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
                if let json {
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONSerialization.data(withJSONObject: json)
                }
                return request
            }
            if (200...299).contains(response.statusCode) { return }
            last = response.statusCode
            if last != 404 && last != 405 { break }
        }
        throw JellyfinError(Self.describe(status: last))
    }
}

private struct CreatePlaylistRequest: Encodable {
    var name: String
    var ids: [String]
    var userId: String

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case ids = "Ids"
        case userId = "UserId"
        case mediaType = "MediaType"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(ids, forKey: .ids)
        try container.encode(userId, forKey: .userId)
        try container.encode("Audio", forKey: .mediaType)
    }
}

private struct CreatePlaylistResult: Decodable {
    var id: String
    enum CodingKeys: String, CodingKey { case id = "Id" }
}
