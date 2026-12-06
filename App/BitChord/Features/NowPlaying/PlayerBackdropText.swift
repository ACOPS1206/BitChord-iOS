import Foundation

/// Strings for the player's moving backdrop, which the Android app has no counterpart for
/// (PlayerBackdrop.xcstrings). English until they are translated.
enum PlayerBackdropText {
    /// The string for `key` in the chosen language, or in English when that language has none (an
    /// in-app language override looks in one language's folder only).
    static func tr(_ key: String) -> String {
        let chosen = NSLocalizedString(key, tableName: "PlayerBackdrop", bundle: LanguageBundle.current, value: key, comment: "")
        if chosen != key { return chosen }
        guard let path = Bundle.main.path(forResource: "en", ofType: "lproj"), let english = Bundle(path: path) else { return key }
        return NSLocalizedString(key, tableName: "PlayerBackdrop", bundle: english, value: key, comment: "")
    }

    static var drifting: String { tr("player_backdrop_drifting") }
    static var driftingSubtitle: String { tr("player_backdrop_drifting_subtitle") }
    static var lowPower: String { tr("player_backdrop_low_power") }
    static var lowPowerSubtitle: String { tr("player_backdrop_low_power_subtitle") }
}
