import BitChordCore
import Foundation

// A minimal Jellyfin client over an injected URLSession: sign in with a user name and password,
// list the server's audio items, and read a track's bytes in ranges. iOS-only (Android has no
// Jellyfin source).
//
// Only what the library view and the audio cache need is spoken: `/System/Info/Public`,
// `/Users/AuthenticateByName`, `/Items` and `/Audio/{id}/stream`. Every call after sign-in carries
// the access token in the `Authorization` header, never in the URL, so the token cannot end up in
// a stored song row, a log line or a cache key.

/// Why a Jellyfin operation failed. The message is user-presentable.
public struct JellyfinError: Error, LocalizedError, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A Jellyfin client over an injected `URLSession` (so tests can stub it with `URLProtocolStub`
/// from BitChordTestSupport).
public struct JellyfinClient: Sendable {
    /// A signed-in session: the token to send and the user it belongs to.
    public struct Session: Hashable, Sendable {
        public var accessToken: String
        public var userId: String

        public init(accessToken: String, userId: String) {
            self.accessToken = accessToken
            self.userId = userId
        }
    }

    /// One audio item as the server describes it.
    public struct Track: Hashable, Sendable {
        public var id: String
        public var name: String
        public var album: String?
        public var albumId: String?
        public var albumArtist: String?
        /// The performers credited on the track itself, which can differ from the album's artist.
        public var artists: [String]
        /// The track's length in 100-nanosecond ticks, Jellyfin's unit.
        public var runTimeTicks: Int64?
        /// The version tag of the track's own cover, when it has one.
        public var imageTag: String?
        /// The version tag of the album's cover, which most tracks use.
        public var albumImageTag: String?
        /// The ids of the credited artists, in the order of ``artists``; empty when the server
        /// didn't say. The first one is the artist page this track links to.
        public var artistIds: [String]
        /// Whether the signed-in user has favourited the track (the heart).
        public var isFavorite: Bool
        /// This row's own identity inside a playlist (the same track twice is two entries), which
        /// removing it from the playlist needs. Only playlist listings carry it.
        public var playlistItemId: String?

        public init(
            id: String,
            name: String,
            album: String? = nil,
            albumId: String? = nil,
            albumArtist: String? = nil,
            artists: [String] = [],
            runTimeTicks: Int64? = nil,
            imageTag: String? = nil,
            albumImageTag: String? = nil,
            artistIds: [String] = [],
            isFavorite: Bool = false,
            playlistItemId: String? = nil
        ) {
            self.id = id
            self.name = name
            self.album = album
            self.albumId = albumId
            self.albumArtist = albumArtist
            self.artists = artists
            self.runTimeTicks = runTimeTicks
            self.imageTag = imageTag
            self.albumImageTag = albumImageTag
            self.artistIds = artistIds
            self.isFavorite = isFavorite
            self.playlistItemId = playlistItemId
        }

        public var durationMillis: Int {
            runTimeTicks.map { Int(max($0, 0) / 10_000) } ?? 0
        }
    }

    /// What Jellyfin names itself as when signing in. Shown to the user on the server's devices
    /// page, so it says which app the session belongs to.
    private static let clientName = "BitChord"
    private static let deviceName = "BitChord iOS"
    private static let clientVersion = "1.0"

    /// How many items one listing page asks for. Large enough to keep a big library to a few
    /// round trips, small enough that a page stays a quick answer on a slow link.
    static let pageSize = 500

    private let session: URLSession
    private let sessions: JellyfinSessions
    private let deviceId: String

    /// - Parameters:
    ///   - session: the URLSession every request goes through.
    ///   - sessions: where signed-in sessions are kept between requests. Shared by default, so the
    ///     several clients the app makes (one per listing, one per played track) sign in once.
    ///   - deviceId: this install's identity on the server; stable across launches by default.
    public init(
        session: URLSession = BitChordHTTP.session,
        sessions: JellyfinSessions = .shared,
        deviceId: String = JellyfinDeviceID.current()
    ) {
        self.session = session
        self.sessions = sessions
        self.deviceId = deviceId
    }

    // MARK: - Signing in

    /// Checks that `credentials` reach a Jellyfin server and sign in to it. Always signs in afresh
    /// rather than trusting a kept session: a Test button that answered "Connected" from memory
    /// would not notice a password changed on the server.
    public func testConnection(_ credentials: JellyfinCredentials) async throws {
        guard JellyfinConfig.isConfigured(credentials.rootUrl) else { throw JellyfinError("Enter a http(s) server URL") }
        guard !credentials.username.isEmpty else { throw JellyfinError("Enter a user name") }
        // The public info answers without a login, so a wrong address and a wrong password are
        // told apart.
        let (_, info) = try await send(makeRequest(credentials, path: "/System/Info/Public"))
        guard (200...299).contains(info.statusCode) else { throw JellyfinError(Self.describe(status: info.statusCode)) }
        _ = try await signIn(credentials)
    }

    func signIn(_ credentials: JellyfinCredentials) async throws -> Session {
        var request = try makeRequest(credentials, path: "/Users/AuthenticateByName")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(AuthenticationRequest(username: credentials.username, password: credentials.password))
        let (body, response) = try await send(request)
        switch response.statusCode {
        case 200...299:
            guard let result = try? JSONDecoder().decode(AuthenticationResult.self, from: body),
                  !result.accessToken.isEmpty, !result.user.id.isEmpty
            else { throw JellyfinError("The server's sign-in answer was not understood") }
            return Session(accessToken: result.accessToken, userId: result.user.id)
        case 401, 403:
            throw JellyfinError("Wrong user name or password")
        case let code:
            throw JellyfinError(Self.describe(status: code))
        }
    }

    // MARK: - Listing

    /// Every audio item in the server's libraries the user can see, in a stable order.
    ///
    /// - Parameter maxItems: a ceiling on a very large library, so a listing can't grow without
    ///   bound; the same trade the WebDAV listing makes.
    public func listTracks(_ credentials: JellyfinCredentials, maxItems: Int = 25_000) async throws -> [Track] {
        guard credentials.isConfigured else { throw JellyfinError("Jellyfin is not configured") }
        var tracks: [Track] = []
        var start = 0
        while tracks.count < maxItems {
            let page = try await listPage(credentials, startIndex: start, limit: min(Self.pageSize, maxItems - tracks.count))
            tracks.append(contentsOf: page.items)
            start += page.received
            // An empty page ends the walk even when the total says more: a server that lost items
            // between pages must not keep this loop asking forever.
            if page.received == 0 || start >= page.total { break }
        }
        return tracks
    }

    private func listPage(_ credentials: JellyfinCredentials, startIndex: Int, limit: Int) async throws -> (items: [Track], received: Int, total: Int) {
        let (body, response) = try await authorized(credentials) { session in
            var request = try self.makeRequest(credentials, path: "/Items", query: [
                URLQueryItem(name: "userId", value: session.userId),
                URLQueryItem(name: "IncludeItemTypes", value: "Audio"),
                URLQueryItem(name: "Recursive", value: "true"),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "EnableImageTypes", value: "Primary"),
                URLQueryItem(name: "ImageTypeLimit", value: "1"),
                URLQueryItem(name: "EnableUserData", value: "false"),
                URLQueryItem(name: "StartIndex", value: String(startIndex)),
                URLQueryItem(name: "Limit", value: String(limit)),
            ])
            request.setValue(self.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
            return request
        }
        guard (200...299).contains(response.statusCode) else { throw JellyfinError(Self.describe(status: response.statusCode)) }
        guard let result = try? JSONDecoder().decode(JellyfinItemsResult.self, from: body) else {
            throw JellyfinError("The server's library answer was not understood")
        }
        // `received` is what the server sent, not what was kept: the total counts every item, so a
        // page with a row that wasn't a track must still advance the offset by all of it.
        return (result.items.compactMap(\.track), result.items.count, result.totalRecordCount ?? startIndex + result.items.count)
    }

    // MARK: - Streaming

    /// Length and type of the original file of `itemId`: HEAD first, falling back to a one-byte
    /// range read when the server (or a proxy in front of it) won't answer HEAD.
    public func audioContentInfo(itemId: String, credentials: JellyfinCredentials) async throws -> RemoteContentInfo {
        let url = try streamUrl(itemId, credentials)
        if let info = try? await contentInfoFromHead(url, credentials: credentials) { return info }
        let probe = try await getRange(url: url, range: 0..<1, credentials: credentials)
        if let header = probe.response.value(forHTTPHeaderField: "Content-Range"),
           let total = header.split(separator: "/").last.flatMap({ Int64($0) })
        {
            return Self.contentInfo(length: total, response: probe.response)
        }
        throw JellyfinError("No length for this track")
    }

    private func contentInfoFromHead(_ url: URL, credentials: JellyfinCredentials) async throws -> RemoteContentInfo {
        let (_, response) = try await authorized(credentials) { session in
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            request.setValue(self.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
            return request
        }
        guard (200...299).contains(response.statusCode),
              let raw = response.value(forHTTPHeaderField: "Content-Length"), let length = Int64(raw), length > 0
        else { throw JellyfinError("Info failed") }
        return Self.contentInfo(length: length, response: response)
    }

    /// The bytes in `range` of the original file. A server that ignores Range answers 200 with the
    /// whole file; the read is sliced down for the front of the file and refused elsewhere, rather
    /// than returning bytes from the wrong offset.
    public func readRange(itemId: String, range: Range<Int64>, credentials: JellyfinCredentials) async throws -> Data {
        guard !range.isEmpty else { return Data() }
        let probe = try await getRange(url: streamUrl(itemId, credentials), range: range, credentials: credentials)
        if probe.response.statusCode == 206 { return probe.data }
        guard range.lowerBound == 0 else { throw JellyfinError("The server does not support ranged reads") }
        return probe.data.prefix(Int(range.count))
    }

    private func getRange(url: URL, range: Range<Int64>, credentials: JellyfinCredentials) async throws -> (data: Data, response: HTTPURLResponse) {
        let (data, response) = try await authorized(credentials) { session in
            var request = URLRequest(url: url)
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            request.setValue(self.authorization(token: session.accessToken), forHTTPHeaderField: "Authorization")
            return request
        }
        guard response.statusCode == 206 || response.statusCode == 200 else {
            throw JellyfinError(Self.describe(status: response.statusCode))
        }
        return (data, response)
    }

    /// What a download needs to fetch the original file of `itemId` itself: its address, the
    /// `Authorization` header carrying the sign-in (the token stays out of the URL, so a log or a
    /// saved queue never holds one in an address), and the length and type the server reports.
    public func downloadStream(itemId: String, credentials: JellyfinCredentials) async throws -> ResolvedStream {
        let url = try streamUrl(itemId, credentials)
        let info = try await audioContentInfo(itemId: itemId, credentials: credentials)
        let session = try await sessions.session(for: credentials) { try await signIn(credentials) }
        let codec = Self.codec(forExtension: info.fileExtension)
        return ResolvedStream(
            url: url,
            origin: .networkShare,
            mimeType: info.mimeType,
            format: StreamFormat(codec: codec),
            headers: ["Authorization": authorization(token: session.accessToken)],
            contentLength: info.contentLength
        )
    }

    /// The codec a download is filed under for a file `fileExtension` long (see
    /// `DownloadStore.storable`), where the extension says it; nil leaves the bytes to be sniffed.
    static func codec(forExtension fileExtension: String) -> String? {
        switch fileExtension {
        case "flac": return "flac"
        case "wav": return "wav"
        case "m4a": return "m4a"
        default: return nil
        }
    }

    private func streamUrl(_ itemId: String, _ credentials: JellyfinCredentials) throws -> URL {
        guard let url = URL(string: JellyfinConfig.streamUrl(root: credentials.rootUrl, itemId: itemId)) else {
            throw JellyfinError("Bad server URL")
        }
        return url
    }

    private static func contentInfo(length: Int64, response: HTTPURLResponse) -> RemoteContentInfo {
        let mime = response.mimeType
        return RemoteContentInfo(contentLength: length, mimeType: mime, fileExtension: fileExtension(forMime: mime))
    }

    /// The extension a MIME type implies, for the content-type mapping when the type alone isn't
    /// enough: the stream URL has no extension of its own.
    static func fileExtension(forMime mime: String?) -> String {
        switch mime?.lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/mp4", "audio/m4a", "audio/x-m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/ogg": return "ogg"
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/webm": return "webm"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        default: return ""
        }
    }

    // MARK: - Requests

    /// Runs a request that needs a session. A 401 means the kept token is no longer good (the
    /// server restarted its sessions, or the device was signed out from its dashboard): the kept
    /// session is dropped and the request is made once more under a new sign-in.
    func authorized(
        _ credentials: JellyfinCredentials,
        _ build: @Sendable (Session) throws -> URLRequest
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        guard credentials.isConfigured else { throw JellyfinError("Jellyfin is not configured") }
        for attempt in 0..<2 {
            let current = try await sessions.session(for: credentials) { try await signIn(credentials) }
            let (body, response) = try await send(build(current))
            if response.statusCode == 401, attempt == 0 {
                await sessions.forget(credentials, token: current.accessToken)
                continue
            }
            return (body, response)
        }
        throw JellyfinError("Not authorized")
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (body, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw JellyfinError("Bad response") }
        return (body, http)
    }

    /// A request to `path` on the server, carrying the client identity but no token.
    func makeRequest(_ credentials: JellyfinCredentials, path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard var components = URLComponents(string: credentials.rootUrl + path) else { throw JellyfinError("Bad server URL") }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw JellyfinError("Bad server URL") }
        var request = URLRequest(url: url)
        request.setValue(authorization(token: nil), forHTTPHeaderField: "Authorization")
        return request
    }

    /// The `Authorization` header Jellyfin reads: the client's identity, and the token once signed in.
    func authorization(token: String?) -> String {
        var fields = [
            "Client=\"\(Self.clientName)\"",
            "Device=\"\(Self.deviceName)\"",
            "DeviceId=\"\(deviceId)\"",
            "Version=\"\(Self.clientVersion)\"",
        ]
        if let token { fields.append("Token=\"\(token)\"") }
        return "MediaBrowser " + fields.joined(separator: ", ")
    }

    /// A short, user-presentable reason for an HTTP status.
    static func describe(status: Int) -> String {
        switch status {
        case 401, 403: return "The server refused this account (\(status))"
        case 404: return "Not a Jellyfin server at this address (404)"
        default: return "Server answered \(status)"
        }
    }
}

// MARK: - Wire types

private struct AuthenticationRequest: Encodable {
    var username: String
    var password: String

    enum CodingKeys: String, CodingKey {
        case username = "Username"
        case password = "Pw"
    }
}

private struct AuthenticationResult: Decodable {
    struct User: Decodable {
        var id: String
        enum CodingKeys: String, CodingKey { case id = "Id" }
    }

    var accessToken: String
    var user: User

    enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken"
        case user = "User"
    }
}

/// A page of items as the server answers one.
struct JellyfinItemsResult: Decodable {
    var items: [JellyfinItem]
    var totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

/// One row of an answer. Every field but the id is optional, so an item with a missing tag still
/// decodes.
struct JellyfinItem: Decodable {
    struct NameId: Decodable {
        var id: String?
        var name: String?
        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
        }
    }

    struct UserData: Decodable {
        var isFavorite: Bool?
        var playCount: Int?
        enum CodingKeys: String, CodingKey {
            case isFavorite = "IsFavorite"
            case playCount = "PlayCount"
        }
    }

    var id: String
    var name: String?
    var type: String?
    var album: String?
    var albumId: String?
    var albumArtist: String?
    var artists: [String]?
    var artistItems: [NameId]?
    var runTimeTicks: Int64?
    var imageTags: [String: String]?
    var albumPrimaryImageTag: String?
    var productionYear: Int?
    var childCount: Int?
    var overview: String?
    var userData: UserData?
    var playlistItemId: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case album = "Album"
        case albumId = "AlbumId"
        case albumArtist = "AlbumArtist"
        case artists = "Artists"
        case artistItems = "ArtistItems"
        case runTimeTicks = "RunTimeTicks"
        case imageTags = "ImageTags"
        case albumPrimaryImageTag = "AlbumPrimaryImageTag"
        case productionYear = "ProductionYear"
        case childCount = "ChildCount"
        case overview = "Overview"
        case userData = "UserData"
        case playlistItemId = "PlaylistItemId"
    }

    var track: JellyfinClient.Track? {
        guard !id.isEmpty else { return nil }
        return JellyfinClient.Track(
            id: id,
            name: name ?? "",
            album: album,
            albumId: albumId,
            albumArtist: albumArtist,
            artists: artists ?? [],
            runTimeTicks: runTimeTicks,
            imageTag: imageTags?["Primary"],
            albumImageTag: albumPrimaryImageTag,
            artistIds: (artistItems ?? []).compactMap(\.id),
            isFavorite: userData?.isFavorite ?? false,
            playlistItemId: playlistItemId
        )
    }

    /// The album, artist, playlist or genre this row is; nil for a track or anything else.
    var entity: JellyfinClient.Entity? {
        guard !id.isEmpty, let kind = JellyfinClient.Entity.Kind(type: type) else { return nil }
        return JellyfinClient.Entity(
            id: id,
            kind: kind,
            name: name ?? "",
            albumArtist: albumArtist ?? artists?.first,
            year: productionYear,
            childCount: childCount,
            imageTag: imageTags?["Primary"],
            overview: overview,
            isFavorite: userData?.isFavorite ?? false
        )
    }
}

// MARK: - Sessions

/// Signed-in sessions kept for the life of the process, by the credentials that made them.
///
/// Shared so every client the app builds (one per listing, one per track that plays) reuses one
/// sign-in instead of making a new session on the server for each. The tokens are only held in
/// memory: a relaunch signs in once more.
public actor JellyfinSessions {
    public static let shared = JellyfinSessions()

    private var kept: [JellyfinCredentials: JellyfinClient.Session] = [:]
    private var signingIn: [JellyfinCredentials: Task<JellyfinClient.Session, Error>] = [:]

    public init() {}

    /// The kept session for `credentials`, signing in with `signIn` when there is none. Callers
    /// arriving while a sign-in is running wait for it, so a screen of covers and a playing track
    /// ask the server for one session between them.
    func session(
        for credentials: JellyfinCredentials,
        signIn: @escaping @Sendable () async throws -> JellyfinClient.Session
    ) async throws -> JellyfinClient.Session {
        if let session = kept[credentials] { return session }
        if let running = signingIn[credentials] { return try await running.value }
        let task = Task { try await signIn() }
        signingIn[credentials] = task
        do {
            let session = try await task.value
            kept[credentials] = session
            signingIn[credentials] = nil
            return session
        } catch {
            signingIn[credentials] = nil
            throw error
        }
    }

    /// Drops the kept session, but only if it is still the one that was refused: another request
    /// may have signed in again meanwhile, and that session is good.
    func forget(_ credentials: JellyfinCredentials, token: String) {
        if kept[credentials]?.accessToken == token { kept[credentials] = nil }
    }
}

/// This install's identity on Jellyfin servers.
///
/// A server lists each signed-in device once, by its id. Generated on first use and kept, so the
/// listener's devices page shows one BitChord entry rather than one per launch.
public enum JellyfinDeviceID {
    static let defaultsKey = "com.music.bitchord.jellyfin.deviceId"

    public static func current(defaults: UserDefaults = .standard) -> String {
        if let existing = defaults.string(forKey: defaultsKey), !existing.isEmpty { return existing }
        let created = UUID().uuidString
        defaults.set(created, forKey: defaultsKey)
        return created
    }
}
