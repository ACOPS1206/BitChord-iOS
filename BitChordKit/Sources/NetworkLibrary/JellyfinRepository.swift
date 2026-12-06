import BitChordCore
import Foundation

// The Jellyfin library as Song rows, shaped like the on-device library so the same Songs / Artists
// / Albums view can draw it. iOS-only: the Android app has no Jellyfin source.
//
// Stateless apart from its client: every load asks the server again. Unlike the SMB and WebDAV
// libraries, which read a title and artist out of each file name, the rows here carry what the
// server's tags say, which is why a library that is badly named on disk still lists correctly.

/// The Jellyfin server as song rows.
public struct JellyfinRepository: Sendable {
    private let client: JellyfinClient
    private let credentials: JellyfinCredentials

    public init(credentials: JellyfinCredentials, client: JellyfinClient) {
        self.credentials = credentials
        self.client = client
    }

    public var isConfigured: Bool {
        credentials.isConfigured
    }

    /// Every audio item on the server as a row. Empty when unconfigured or when the server can't
    /// be read; the caller probes ``testConnection()`` to tell those apart from an empty library.
    public func getSongs() async -> [Song] {
        guard credentials.isConfigured else { return [] }
        guard let tracks = try? await client.listTracks(credentials) else { return [] }
        return tracks.map { Self.song(for: $0, root: credentials.rootUrl) }
    }

    public func testConnection() async throws {
        try await client.testConnection(credentials)
    }

    /// The row for one track.
    static func song(for track: JellyfinClient.Track, root: String) -> Song {
        // The track's own credits win over the album's: a compilation's tracks name their
        // performers, and the album artist there is "Various Artists".
        let credited = track.artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let albumArtist = track.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let artist = !credited.isEmpty ? credited.joined(separator: ", ") : (albumArtist.isEmpty ? "Unknown Artist" : albumArtist)

        let title = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album?.trimmingCharacters(in: .whitespacesAndNewlines)
        let millis = track.durationMillis

        return Song(
            videoId: JellyfinConfig.idFor(itemId: track.id),
            title: title.isEmpty ? "Unknown Title" : title,
            artist: artist,
            thumbnailUrl: coverUrl(for: track, root: root),
            durationText: millis > 0 ? DurationText.format(millis: millis) : nil,
            artistId: track.artistIds.first.map(JellyfinBrowseID.artist),
            albumId: track.albumId.map(JellyfinBrowseID.album),
            albumName: album?.isEmpty == false ? album : nil,
            setVideoId: track.playlistItemId,
            localUri: JellyfinConfig.streamUrl(root: root, itemId: track.id),
            playbackSource: JellyfinConfig.sourceName,
            playbackSourceType: .browse,
            playbackSourceId: JellyfinConfig.browseID
        )
    }

    /// The track's own cover when it has one, else its album's (which is what most tracks use,
    /// and which every track of the album shares, so the image cache fetches it once). Nil when
    /// the server has neither, so the row draws its placeholder instead of a failed request.
    static func coverUrl(for track: JellyfinClient.Track, root: String) -> String? {
        if let tag = track.imageTag {
            return JellyfinConfig.imageUrl(root: root, itemId: track.id, tag: tag)
        }
        if let albumId = track.albumId, let tag = track.albumImageTag {
            return JellyfinConfig.imageUrl(root: root, itemId: albumId, tag: tag)
        }
        return nil
    }
}
