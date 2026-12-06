import Downloads
import Foundation
import Observation
import os

// iOS only: the switches behind "Offline storage". Kept in their own UserDefaults keys rather than
// in AppSettings: they have no Android counterpart, so they are not part of the shared backup
// format, and a backup restored from Android leaves them alone.

/// Strings the offline storage screens need (OfflineSaves.xcstrings).
enum OfflineText {
    static func tr(_ key: String) -> String {
        NSLocalizedString(key, tableName: "OfflineSaves", bundle: LanguageBundle.current, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: tr(key), locale: LanguageBundle.locale, arguments: arguments)
    }

    static var title: String { tr("offline_saves_title") }
}

/// Whether offline mode is on, readable from any thread. Playback and the lyrics lookup ask from
/// off the main actor; the setting itself lives on it.
final class OfflineModeFlag: Sendable {
    static let key = "offline_mode"
    private let state: OSAllocatedUnfairLock<Bool>

    init(defaults: UserDefaults = .standard) {
        state = OSAllocatedUnfairLock(initialState: defaults.bool(forKey: Self.key))
    }

    var isOn: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

@MainActor
@Observable
final class OfflineSaveSettings {
    private enum Key {
        static let autoKeep = "offline_auto_keep"
        static let capGB = "offline_auto_keep_cap_gb"
        static let plays = "offline_auto_keep_plays"
        static let liked = "offline_auto_keep_liked"
        static let lyricsWithDownloads = "offline_lyrics_with_downloads"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let flag: OfflineModeFlag

    /// Play only what is on the device and ask no server for lyrics.
    var offlineMode: Bool {
        didSet {
            defaults.set(offlineMode, forKey: OfflineModeFlag.key)
            flag.isOn = offlineMode
        }
    }
    /// Download streamed songs that have earned it (see ``AutoKeeper``).
    var autoKeep: Bool { didSet { defaults.set(autoKeep, forKey: Key.autoKeep) } }
    var autoKeepCapGB: Int { didSet { defaults.set(autoKeepCapGB, forKey: Key.capGB) } }
    var autoKeepPlays: Int { didSet { defaults.set(autoKeepPlays, forKey: Key.plays) } }
    var autoKeepLiked: Bool { didSet { defaults.set(autoKeepLiked, forKey: Key.liked) } }
    /// Keep a copy of a download's lyrics beside the lyrics already written into its file.
    var saveLyricsWithDownloads: Bool { didSet { defaults.set(saveLyricsWithDownloads, forKey: Key.lyricsWithDownloads) } }

    init(flag: OfflineModeFlag, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.flag = flag
        offlineMode = defaults.bool(forKey: OfflineModeFlag.key)
        autoKeep = defaults.bool(forKey: Key.autoKeep)
        autoKeepCapGB = defaults.object(forKey: Key.capGB) as? Int ?? 2
        autoKeepPlays = defaults.object(forKey: Key.plays) as? Int ?? 3
        autoKeepLiked = defaults.object(forKey: Key.liked) as? Bool ?? true
        saveLyricsWithDownloads = defaults.object(forKey: Key.lyricsWithDownloads) as? Bool ?? true
    }

    /// What the keeper is told.
    var rules: AutoKeepRules {
        AutoKeepRules(isOn: autoKeep, capBytes: Int64(autoKeepCapGB) * AutoKeepRules.gigabyte,
                      playsToKeep: autoKeepPlays, keepsLikedAtOnce: autoKeepLiked)
    }
}
