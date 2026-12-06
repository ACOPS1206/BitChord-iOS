import Foundation

/// Strings for the local music source, which the Android app has no counterpart for (LocalSource.xcstrings).
/// English until they are translated.
enum LocalSourceText {
    /// The string for `key` in the chosen language, or in English when that language has none.
    static func tr(_ key: String) -> String {
        let chosen = NSLocalizedString(key, tableName: "LocalSource", bundle: LanguageBundle.current, value: key, comment: "")
        if chosen != key { return chosen }
        guard let path = Bundle.main.path(forResource: "en", ofType: "lproj"), let english = Bundle(path: path) else { return key }
        return NSLocalizedString(key, tableName: "LocalSource", bundle: english, value: key, comment: "")
    }

    static var musicSource: String { tr("music_source_local") }
    static var title: String { tr("local_source_title") }
    static var footer: String { tr("local_source_footer") }
    static var choose: String { tr("local_source_choose") }
    static var chooseAnother: String { tr("local_source_choose_replace") }
    static var chooseSubtitle: String { tr("local_source_choose_subtitle") }
    static var rescan: String { tr("local_source_rescan") }
    static var rescanSubtitle: String { tr("local_source_rescan_subtitle") }
    static var indexSizeSubtitle: String { tr("local_source_index_size_subtitle") }
    static var unpackedSubtitle: String { tr("local_source_unpacked_subtitle") }
    static var limit: String { tr("local_source_limit") }
    static var clearUnpacked: String { tr("local_source_clear_unpacked") }
    static var remove: String { tr("local_source_remove") }
    static var removeSubtitle: String { tr("local_source_remove_subtitle") }
    static var notSetUp: String { tr("local_source_not_set_up") }
    static var pageNotFound: String { tr("local_source_page_not_found") }
    static var readOnly: String { tr("local_source_read_only") }
    static var nothingFound: String { tr("local_source_nothing_found") }
    static var unreadable: String { tr("local_source_unreadable") }
    static var empty: String { tr("local_source_empty") }
    static var ok: String { tr("local_source_ok") }

    static func summary(name: String, songs: Int, albums: Int, artists: Int) -> String {
        String(format: tr("local_source_summary"), locale: LanguageBundle.locale, name, songs, albums, artists)
    }
    static func reading(_ done: Int, of total: Int) -> String {
        String(format: tr("local_source_reading"), locale: LanguageBundle.locale, done, total)
    }
    static var saveLyricsAll: String { tr("local_source_save_lyrics_all") }
    static var saveLyricsFolder: String { tr("local_source_save_lyrics_folder") }
    static var saveLyricsTar: String { tr("local_source_save_lyrics_tar") }
    static var saveLyricsUnsupported: String { tr("local_source_save_lyrics_unsupported") }
    static var saveLyricsStop: String { tr("local_source_save_lyrics_stop") }
    static var saveLyricsNotWritable: String { tr("local_source_save_lyrics_not_writable") }
    static var saveLyricsSong: String { tr("local_source_save_lyrics_song") }
    static var saveLyricsSongs: String { tr("local_source_save_lyrics_songs") }
    static func saveLyricsProgress(_ done: Int, of total: Int) -> String {
        String(format: tr("local_source_save_lyrics_progress"), locale: LanguageBundle.locale, done, total)
    }
    static func saveLyricsSummary(saved: Int, alreadyThere: Int, noLyrics: Int) -> String {
        String(format: tr("local_source_save_lyrics_summary"), locale: LanguageBundle.locale, saved, alreadyThere, noLyrics)
    }
    static func indexSize(_ size: String) -> String {
        String(format: tr("local_source_index_size"), locale: LanguageBundle.locale, size)
    }
    static func unpacked(_ used: String, of limit: String) -> String {
        String(format: tr("local_source_unpacked"), locale: LanguageBundle.locale, used, limit)
    }
}
