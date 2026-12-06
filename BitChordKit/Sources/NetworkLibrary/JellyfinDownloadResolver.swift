import BitChordCore
import Foundation

/// Resolves a Jellyfin track for a download: the server's original file with the sign-in in its
/// headers. Anything else is passed to the resolver the app already uses (YouTube, add-ons).
///
/// iOS only, like the rest of the Jellyfin source. The file is saved as the server stores it
/// (`static=true`, never a transcode), so a FLAC stays a FLAC. What the downloader cannot keep on
/// this device (Ogg, Opus, WebM: AVPlayer will not play them) it refuses by name.
public struct JellyfinDownloadResolver: StreamResolving {
    /// The saved server's credentials now, nil when none are set up.
    public typealias Credentials = @Sendable () async -> JellyfinCredentials?

    private let credentials: Credentials
    private let client: JellyfinClient
    private let fallback: any StreamResolving

    public init(credentials: @escaping Credentials, client: JellyfinClient = JellyfinClient(), fallback: any StreamResolving) {
        self.credentials = credentials
        self.client = client
        self.fallback = fallback
    }

    public func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        guard let itemId = JellyfinConfig.itemIdOf(song.videoId) else {
            return try await fallback.resolveStream(for: song, request: request)
        }
        guard let credentials = await credentials(), credentials.isConfigured else {
            throw JellyfinError("Jellyfin is not set up, so this track cannot be saved")
        }
        return try await client.downloadStream(itemId: itemId, credentials: credentials)
    }
}
