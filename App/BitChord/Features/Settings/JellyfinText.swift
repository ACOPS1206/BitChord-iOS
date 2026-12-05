import Foundation

/// Strings for the Jellyfin library, which the Android app has no counterpart for (Jellyfin.xcstrings).
/// The ones that say what an existing Android string says carry its translations; the rest are in
/// English until they are translated.
enum JellyfinText {
    /// The string for `key` in the chosen language, or in English when that language has none. An
    /// in-app language override looks in one language's folder only, where a key nobody translated
    /// would otherwise come back as the key itself.
    static func tr(_ key: String) -> String {
        let chosen = NSLocalizedString(key, tableName: "Jellyfin", bundle: LanguageBundle.current, value: key, comment: "")
        if chosen != key { return chosen }
        guard let path = Bundle.main.path(forResource: "en", ofType: "lproj"), let english = Bundle(path: path) else { return key }
        return NSLocalizedString(key, tableName: "Jellyfin", bundle: english, value: key, comment: "")
    }

    static var jellyfin: String { tr("jellyfin") }
    static var editorHelp: String { tr("jellyfin_description") }
    static var serverUrlHint: String { tr("jellyfin_server_url_hint") }
    static var empty: String { tr("jellyfin_empty") }
    static var subtitle: String { tr("jellyfin_subtitle") }
    static var notConfigured: String { tr("jellyfin_not_configured") }
    static var disconnect: String { tr("jellyfin_disconnect") }
    static var shelfRecentlyAdded: String { tr("jellyfin_shelf_recently_added") }
    static var shelfFavoriteSongs: String { tr("jellyfin_shelf_favorite_songs") }
    static var shelfMostPlayed: String { tr("jellyfin_shelf_most_played") }
    static var shelfAlbumsToExplore: String { tr("jellyfin_shelf_albums_to_explore") }
    static var shelfFavoriteAlbums: String { tr("jellyfin_shelf_favorite_albums") }
    static var shelfAppearsOn: String { tr("jellyfin_shelf_appears_on") }
    static var shelfGenres: String { tr("jellyfin_shelf_genres") }
    static var musicSource: String { tr("music_source_title") }
    static var musicSourceYouTubeMusic: String { tr("music_source_youtube_music") }
    static var musicSourceJellyfin: String { tr("music_source_jellyfin") }
    static var homeBanner: String { tr("jellyfin_home_banner") }
    static var musicSourceFooter: String { tr("music_source_footer") }
    static func testFailed(_ reason: String) -> String {
        String(format: tr("jellyfin_test_failed"), locale: LanguageBundle.locale, reason)
    }
}
