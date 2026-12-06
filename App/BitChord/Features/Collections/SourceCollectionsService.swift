import BitChordCore
import Canvas
import Downloads
import Foundation
import InnerTube
import NetworkLibrary
import Replay

// The Collections screens' service when the app has several music sources: the Library, History,
// playlists and album / artist pages come from the one in force (`AppSettings.activeMusicSource`),
// and a page that is plainly another's (a Jellyfin browse id, a Jellyfin track, a page of the local
// folder) goes to its own source whichever is active, so a card never opens on the wrong catalogue.
// The local folder is read-only: no playlists, no hearts, no history. Everything that
// is about the device (downloads, Replay, canvases) is the same for both and is the YouTube
// service's, unchanged.

@MainActor
final class SourceCollectionsService: CollectionsService {
    private let youTube: CollectionsService
    private let likeState: LikeState
    private let isJellyfinActive: () -> Bool
    private let jellyfin: () -> JellyfinMusicLibrary?
    private let jellyfinUser: () -> String?
    private let isLocalActive: () -> Bool
    private let local: () -> LocalMusicLibrary?
    private let localName: () -> String

    init(
        youTube: CollectionsService,
        likeState: LikeState,
        isJellyfinActive: @escaping () -> Bool,
        jellyfin: @escaping () -> JellyfinMusicLibrary?,
        jellyfinUser: @escaping () -> String?,
        isLocalActive: @escaping () -> Bool = { false },
        local: @escaping () -> LocalMusicLibrary? = { nil },
        localName: @escaping () -> String = { "" }
    ) {
        self.youTube = youTube
        self.likeState = likeState
        self.isJellyfinActive = isJellyfinActive
        self.jellyfin = jellyfin
        self.jellyfinUser = jellyfinUser
        self.isLocalActive = isLocalActive
        self.local = local
        self.localName = localName
    }

    private var active: Bool { isJellyfinActive() }
    private var localActive: Bool { isLocalActive() }

    private func folder() throws -> LocalMusicLibrary {
        guard let library = local() else { throw LocalSourceError.notSetUp }
        return library
    }

    private static func isLocalPage(_ id: String) -> Bool { LocalMusicLibrary.BrowseID.isLocalFolder(id) }

    private func server() throws -> JellyfinMusicLibrary {
        guard let library = jellyfin() else { throw JellyfinError("Jellyfin is not configured") }
        return library
    }

    private static func isJellyfin(_ id: String) -> Bool {
        JellyfinBrowseID.isJellyfin(id) || JellyfinConfig.isJellyfinId(id)
    }

    // MARK: - Who is listening

    var isSignedIn: Bool { localActive ? local() != nil : active ? jellyfin() != nil : youTube.isSignedIn }

    var listenerKey: String? {
        if localActive { return "local|\(localName())" }
        if active, let user = jellyfinUser() { return "jellyfin|\(user)" }
        return youTube.listenerKey
    }

    var accountName: String {
        if localActive { return localName() }
        if active, let user = jellyfinUser() { return user }
        return youTube.accountName
    }

    // MARK: - Library and history

    func library() async throws -> LibraryPage {
        if localActive { return try folder().library() }
        guard active else { return try await youTube.library() }
        let page = try await server().library()
        likeState.seedLiked(Set(page.likedSongs.map(\.videoId)))
        return page
    }

    func syncLikedMusic(from token: String) async {
        guard !active, !localActive else { return }
        await youTube.syncLikedMusic(from: token)
    }

    func userPlaylists() async throws -> [UserPlaylist] {
        if localActive { return [] }
        return active ? try await server().userPlaylists() : try await youTube.userPlaylists()
    }

    func history() async throws -> [Song] {
        if localActive { return [] }
        return active ? try await server().history() : try await youTube.history()
    }

    // MARK: - Pages

    func browseSongs(_ browseId: String) async throws -> YTMusicRepository.SongPage {
        if Self.isLocalPage(browseId) {
            guard let page = try folder().songPage(browseId: browseId) else { throw LocalSourceError.notFound }
            return YTMusicRepository.SongPage(
                songs: page.songs,
                continuation: nil,
                library: nil,
                owned: false,
                header: InnerTubeParser.BrowseHeader(title: page.title, subtitle: page.subtitle, thumbnailUrl: page.thumbnailUrl),
                description: nil
            )
        }
        guard JellyfinBrowseID.isJellyfin(browseId) else { return try await youTube.browseSongs(browseId) }
        let page = try await server().songPage(browseId: browseId)
        return YTMusicRepository.SongPage(
            songs: page.songs,
            continuation: nil,
            library: page.saveId.flatMap { id in page.saved.map { LibraryState(playlistId: id, saved: $0) } },
            owned: page.owned,
            header: InnerTubeParser.BrowseHeader(title: page.title, subtitle: page.subtitle, thumbnailUrl: page.thumbnailUrl),
            description: page.description
        )
    }

    func moreSongs(_ token: String) async throws -> YTMusicRepository.SongPage {
        try await youTube.moreSongs(token)
    }

    func artistPage(_ browseId: String) async throws -> ArtistPage {
        if Self.isLocalPage(browseId) {
            guard let page = try folder().artistPage(browseId: browseId) else { throw LocalSourceError.notFound }
            return page
        }
        return JellyfinBrowseID.isJellyfin(browseId) ? try await server().artistPage(browseId: browseId) : try await youTube.artistPage(browseId)
    }

    func allSongs(_ browseId: String) async throws -> [Song] {
        if Self.isLocalPage(browseId) { return try folder().allSongs(browseId: browseId) }
        return JellyfinBrowseID.isJellyfin(browseId) ? try await server().allSongs(browseId: browseId) : try await youTube.allSongs(browseId)
    }

    func shelfItems(_ browseId: String) async throws -> [ShelfItem] {
        if browseId.hasPrefix("localfolder:shelf:") { return try folder().shelfItems(browseId: browseId) }
        return browseId.hasPrefix("jellyfin:shelf:") ? try await server().shelfItems(browseId: browseId) : try await youTube.shelfItems(browseId)
    }

    func playlistOwned(_ browseId: String) async throws -> Bool? {
        if Self.isLocalPage(browseId) { return false }
        guard JellyfinBrowseID.isJellyfin(browseId) else { return try await youTube.playlistOwned(browseId) }
        // A playlist on the listener's own server is theirs to edit; an album or genre is not a playlist.
        return JellyfinBrowseID.kind(of: browseId) == .playlist && !browseId.contains(JellyfinBrowseID.genrePrefix)
            && !JellyfinBrowseID.isFavorites(browseId)
    }

    // MARK: - Saving and following

    func setSaved(playlistId: String, saved: Bool) async throws {
        if Self.isLocalPage(playlistId) { return }
        if JellyfinBrowseID.isJellyfin(playlistId) {
            try await server().setFavorite(id: playlistId, favorite: saved)
        } else {
            try await youTube.setSaved(playlistId: playlistId, saved: saved)
        }
    }

    func setSubscribed(channelId: String, subscribed: Bool) async throws {
        if localActive || Self.isLocalPage(channelId) { return }
        // A Jellyfin artist's "channel" is its item id, which no YouTube channel looks like (`UC…`).
        if active, !channelId.hasPrefix("UC") {
            try await server().setFavorite(id: channelId, favorite: subscribed)
        } else {
            try await youTube.setSubscribed(channelId: channelId, subscribed: subscribed)
        }
    }

    // MARK: - Playlists

    func createPlaylist(title: String, privacy: PlaylistPrivacy, videoIds: [String]) async throws -> String {
        if localActive { throw LocalSourceError.readOnly }
        return active ? try await server().createPlaylist(title: title, videoIds: videoIds)
               : try await youTube.createPlaylist(title: title, privacy: privacy, videoIds: videoIds)
    }

    func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String] {
        guard JellyfinBrowseID.isJellyfin(playlistId) else { return try await youTube.addToPlaylist(playlistId: playlistId, videoIds: videoIds) }
        try await server().addToPlaylist(playlistId: playlistId, videoIds: videoIds)
        // The server names an entry only when the playlist is read again.
        return [:]
    }

    func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws {
        guard JellyfinBrowseID.isJellyfin(playlistId) else { return try await youTube.removeFromPlaylist(playlistId: playlistId, entries: entries) }
        try await server().removeFromPlaylist(playlistId: playlistId, entryIds: entries.map(\.setVideoId))
    }

    func renamePlaylist(playlistId: String, title: String) async throws {
        if JellyfinBrowseID.isJellyfin(playlistId) {
            try await server().renamePlaylist(playlistId: playlistId, title: title)
        } else {
            try await youTube.renamePlaylist(playlistId: playlistId, title: title)
        }
    }

    func deletePlaylist(playlistId: String) async throws {
        if JellyfinBrowseID.isJellyfin(playlistId) {
            try await server().deletePlaylist(playlistId: playlistId)
        } else {
            try await youTube.deletePlaylist(playlistId: playlistId)
        }
    }

    // MARK: - A track's own state

    func songMenu(videoId: String) async throws -> SongMenu {
        // A file in a folder has nothing to heart and no library to add it to.
        if LocalTrack.isLocalID(videoId) {
            return SongMenu(likeStatus: .indifferent, inLibrary: false, addToLibraryToken: nil, removeFromLibraryToken: nil)
        }
        guard JellyfinConfig.isJellyfinId(videoId) else { return try await youTube.songMenu(videoId: videoId) }
        let favorite = try await server().isFavorite(videoId: videoId)
        // Jellyfin has no "add to library" verb (every track on the server is in it), so no tokens.
        return SongMenu(likeStatus: favorite ? .like : .indifferent, inLibrary: false, addToLibraryToken: nil, removeFromLibraryToken: nil)
    }

    func setLibraryStatus(token: String) async throws {
        try await youTube.setLibraryStatus(token: token)
    }

    // MARK: - On this device (the same for both sources)

    func downloadedPlaylistSongs(_ browseId: String) -> [Song]? { youTube.downloadedPlaylistSongs(browseId) }
    func localSongs(_ browseId: String) -> [Song]? { youTube.localSongs(browseId) }
    var downloadedPlaylists: [SavedCollection] { youTube.downloadedPlaylists }
    func replayCards() async -> (cards: [ReplayHeroCard], memberSince: String?) { await youTube.replayCards() }
    func albumCanvas(_ album: String, artist: String, spotifyFirst: Bool) async -> CanvasArtwork? {
        await youTube.albumCanvas(album, artist: artist, spotifyFirst: spotifyFirst)
    }

    func downloadState(_ videoId: String) -> DownloadState? { youTube.downloadState(videoId) }
    func isDownloaded(_ videoId: String) -> Bool { youTube.isDownloaded(videoId) }
    func cancelDownload(_ videoId: String) { youTube.cancelDownload(videoId) }
    func deleteDownload(_ videoId: String) { youTube.deleteDownload(videoId) }
    func dismissDownloadFailure(_ videoId: String) { youTube.dismissDownloadFailure(videoId) }
    var isWaitingForWiFi: Bool { youTube.isWaitingForWiFi }
    func downloadRecordId(for browseId: String) -> String? { youTube.downloadRecordId(for: browseId) }
    func deleteDownloadedCollection(_ recordId: String) { youTube.deleteDownloadedCollection(recordId) }
    func releaseIsDownloading(_ browseId: String) -> Bool { youTube.releaseIsDownloading(browseId) }
}

/// Why the local source can't answer, in the words a page shows.
enum LocalSourceError: LocalizedError {
    case notSetUp
    case notFound
    case readOnly

    var errorDescription: String? {
        switch self {
        case .notSetUp: return LocalSourceText.notSetUp
        case .notFound: return LocalSourceText.pageNotFound
        case .readOnly: return LocalSourceText.readOnly
        }
    }
}
