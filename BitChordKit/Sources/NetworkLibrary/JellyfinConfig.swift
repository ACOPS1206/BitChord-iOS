import BitChordCore
import Foundation

// Jellyfin music library configuration and row identity. iOS-only: the Android app has no Jellyfin
// source, so nothing here ports Kotlin.
//
// A Jellyfin server is treated like the other remote libraries (SMB, WebDAV): the listener's own
// music, shown in the same Songs / Artists / Albums page as on-device files. Unlike them it knows
// each track's tags, so rows carry the server's title, artist, album, length and cover instead of
// guessing them from a filename. Tracks are streamed as the original file (`static=true`) over
// ranged GETs, so the audio cache can serve, seek and keep them like any other remote file.

/// Jellyfin server configuration and the identity of its rows.
public enum JellyfinConfig {
    /// The browse id of the Jellyfin library page (`LocalBrowseID.jellyfin`).
    public static let browseID = LocalBrowseID.jellyfin

    /// What `Song.playbackSource` names the library as.
    public static let sourceName = "Jellyfin"

    /// Prefix of a track's id. Keeps it from colliding with a YouTube id, a local URI, a module
    /// source key or another remote library's id.
    static let idPrefix = "jellyfin:"

    /// The server address as typed, trimmed and without trailing slashes, with `https://` assumed
    /// when no scheme is given. A path is kept, since Jellyfin is often served from a sub-path
    /// (`https://example.com/jellyfin`) behind a reverse proxy.
    public static func normalizeUrl(_ raw: String) -> String {
        WebDavConfig.normalizeUrl(raw)
    }

    /// Whether `url` names a server that can be dialled: an http(s) address with a host.
    public static func isConfigured(_ url: String) -> Bool {
        WebDavConfig.isConfigured(url)
    }

    public static func hostOf(_ url: String) -> String? {
        WebDavConfig.hostOf(url)
    }

    /// Stable track id for a Jellyfin item. The item id is the server's own and is unique across
    /// its libraries; the server address is not part of it so that moving the server to another
    /// address (the same library, a new hostname) keeps history, likes and cached audio.
    public static func idFor(itemId: String) -> String {
        idPrefix + itemId
    }

    /// Whether `videoId` is a Jellyfin *track*. Albums, artists, playlists and genres share the
    /// `jellyfin:` prefix as browse ids (`jellyfin:album:<id>`); a server's item id is a plain GUID
    /// with no colon, so a colon after the prefix marks a page, not a track.
    public static func isJellyfinId(_ videoId: String) -> Bool {
        videoId.hasPrefix(idPrefix) && !videoId.dropFirst(idPrefix.count).contains(":")
    }

    /// The server's item id behind a track id, or nil for anything that isn't a Jellyfin track.
    public static func itemIdOf(_ videoId: String) -> String? {
        guard isJellyfinId(videoId) else { return nil }
        let id = String(videoId.dropFirst(idPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// The original file of an audio item. `static=true` asks for the file as stored rather than a
    /// transcode, which is what makes ranged reads (and so seeking and caching) exact.
    public static func streamUrl(root: String, itemId: String) -> String {
        "\(root)/Audio/\(itemId)/stream?static=true"
    }

    /// The cover of `itemId` as the server's image endpoint serves it. `tag` is the image's own
    /// version tag: a new cover gets a new URL, so no stale copy is kept by the image cache.
    public static func imageUrl(root: String, itemId: String, tag: String?, maxWidth: Int = 600) -> String {
        var url = "\(root)/Items/\(itemId)/Images/Primary?maxWidth=\(maxWidth)&quality=90"
        if let tag, !tag.isEmpty { url += "&tag=\(tag)" }
        return url
    }
}

/// Everything needed to sign in to one Jellyfin server.
///
/// Held outside UserDefaults so the network layer never touches storage: the app builds it from
/// its settings when it needs the server. The password lives in Core's `KeychainStore` (via
/// `AppSettings`); this value only carries it to the sign-in request, and never to any other.
public struct JellyfinCredentials: Hashable, Sendable {
    /// The normalised server root (no trailing slash).
    public var rootUrl: String
    public var username: String
    public var password: String

    public init(url: String, username: String = "", password: String = "") {
        self.rootUrl = JellyfinConfig.normalizeUrl(url)
        self.username = username
        self.password = password
    }

    /// A Jellyfin sign-in needs an address and a user name; the password may be empty, since
    /// Jellyfin allows passwordless users.
    public var isConfigured: Bool {
        JellyfinConfig.isConfigured(rootUrl) && !username.isEmpty
    }
}
