import BitChordCore
import Downloads
import Foundation
import NetworkLibrary
import PlaybackQueue

// The app's active music source: YouTube Music, the listener's Jellyfin server, or a music folder
// or archive on this device. One setting
// (`AppSettings.musicSource`) decides which of the three Home, Explore, Search, Library, History and
// the album / artist / playlist pages show; the two are never blended. iOS-only: the Android app
// has no Jellyfin source.

extension AppModel {
    /// Whether Jellyfin is the source in force (chosen, and with a server set up).
    var isJellyfinActive: Bool { settings.activeMusicSource == .jellyfin }

    /// Whether the local source (a music folder or archive) is the source in force.
    var isLocalActive: Bool { settings.activeMusicSource == .localFiles }

    /// The chosen folder or archive as a catalogue, nil until one is set up and indexed.
    var localLibrary: LocalMusicLibrary? { isLocalActive ? localSource.library : nil }

    /// The saved server's sign-in, nil until one is set up.
    var jellyfinCredentials: JellyfinCredentials? { JellyfinCredentials(settings: settings) }

    /// The saved server as a music catalogue, nil until one is set up.
    var jellyfinLibrary: JellyfinMusicLibrary? { JellyfinMusicLibrary(settings: settings) }

    /// What Home, Explore and Search read.
    var catalog: BrowseCatalog {
        if isJellyfinActive, let library = jellyfinLibrary { return JellyfinCatalog(library: library, likeState: likeState) }
        if let library = localLibrary { return LocalCatalog(library: library) }
        return repository
    }

    /// Whether the heart is offered on `song`: a Jellyfin track needs the server, any other row a
    /// YouTube sign-in (a file on this device has nothing to rate).
    func canRate(_ song: Song) -> Bool {
        if JellyfinConfig.isJellyfinId(song.videoId) { return jellyfinCredentials != nil }
        if LocalTrack.isLocalID(song.videoId) { return false }
        return accounts.isSignedIn && song.localUri == nil
    }

    /// Who the screens' content belongs to: the signed-in YouTube listener, or the Jellyfin account
    /// on its server. A change (switching source included) reloads the page.
    var sourceListenerKey: String? {
        if isJellyfinActive, let credentials = jellyfinCredentials {
            return "jellyfin|\(credentials.rootUrl)|\(credentials.username)"
        }
        if isLocalActive { return "local|\(settings.localSourceName)|\(localSource.revision)" }
        return accounts.listenerKey
    }

    /// Whether the source has a listener: a Jellyfin account always does (the server is set up), a
    /// folder has no account at all; YouTube Music needs its sign-in.
    var sourceIsSignedIn: Bool { isJellyfinActive || isLocalActive || accounts.isSignedIn }

    /// Which catalogue Explore and Search are reading, so a switch reloads them. Unlike
    /// ``sourceListenerKey`` it doesn't change when a YouTube listener signs in or out.
    var catalogKey: String {
        if isLocalActive { return sourceListenerKey ?? "local" }
        return isJellyfinActive ? (sourceListenerKey ?? "jellyfin") : "youtube"
    }
}

extension AppModel {
    /// Writes lyrics files for the local source's songs (`ids`, or all of them): a `.lrc` beside each
    /// song of a folder, `.lrc` entries added to a plain TAR. Says how it went above the mini player
    /// unless `announce` is off (the Settings row shows its own result).
    @discardableResult
    func saveLyricsFiles(ids: [String]?, announce: Bool = true) async -> LocalLyricsWriter.Summary? {
        do {
            let summary = try await localSource.saveLyricsFiles(for: ids, lyrics: downloadLyrics)
            if announce {
                player.notice = QueueNotice(
                    message: LocalSourceText.saveLyricsSummary(saved: summary.saved, alreadyThere: summary.alreadyThere, noLyrics: summary.noLyrics),
                    symbol: summary.saved > 0 ? AppSymbol.check : AppSymbol.error
                )
            }
            return summary
        } catch {
            let message = (error as? LocalLyricsWriter.Failure) == .unsupportedArchive
                ? LocalSourceText.saveLyricsUnsupported : LocalSourceText.saveLyricsNotWritable
            if announce { player.notice = QueueNotice(message: message, symbol: AppSymbol.error) }
            return nil
        }
    }
}

extension JellyfinCredentials {
    /// The server saved in Settings, nil until one is set up.
    @MainActor
    init?(settings: AppSettings) {
        guard settings.isJellyfinConfigured else { return nil }
        let credentials = JellyfinCredentials(url: settings.jellyfinUrl, username: settings.jellyfinUsername, password: settings.jellyfinPassword)
        guard credentials.isConfigured else { return nil }
        self = credentials
    }
}

extension JellyfinMusicLibrary {
    /// The server saved in Settings as a music catalogue, nil until one is set up.
    @MainActor
    init?(settings: AppSettings) {
        guard let credentials = JellyfinCredentials(settings: settings) else { return nil }
        self.init(credentials: credentials, client: JellyfinClient())
    }
}
