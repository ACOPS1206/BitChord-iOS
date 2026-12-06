import Downloads
import XCTest
@testable import BitChord

/// The switches behind Offline storage: their defaults, that the offline switch reaches the flag
/// playback and lyrics read from other threads, and that the strings are there in two languages.
@MainActor
final class OfflineSaveSettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private var savedOverride: String?

    override func setUp() {
        super.setUp()
        suite = "offline-saves-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        savedOverride = LanguageBundle.override
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        LanguageBundle.override = savedOverride
        super.tearDown()
    }

    func testNothingIsOnUntilAskedForAndTheDefaultsAreModest() {
        let settings = OfflineSaveSettings(flag: OfflineModeFlag(defaults: defaults), defaults: defaults)
        XCTAssertFalse(settings.offlineMode)
        XCTAssertFalse(settings.autoKeep)
        XCTAssertEqual(settings.rules, AutoKeepRules(isOn: false, capBytes: 2 * AutoKeepRules.gigabyte, playsToKeep: 3, keepsLikedAtOnce: true))
        XCTAssertTrue(settings.saveLyricsWithDownloads)
    }

    func testTheOfflineSwitchReachesTheFlagAndSurvivesARelaunch() {
        let flag = OfflineModeFlag(defaults: defaults)
        let settings = OfflineSaveSettings(flag: flag, defaults: defaults)
        settings.offlineMode = true
        XCTAssertTrue(flag.isOn)
        XCTAssertTrue(OfflineModeFlag(defaults: defaults).isOn, "read back at launch, before any screen has")
        settings.offlineMode = false
        XCTAssertFalse(flag.isOn)
    }

    func testTheRulesFollowTheChoices() {
        let settings = OfflineSaveSettings(flag: OfflineModeFlag(defaults: defaults), defaults: defaults)
        settings.autoKeep = true
        settings.autoKeepCapGB = 5
        settings.autoKeepPlays = 10
        settings.autoKeepLiked = false
        XCTAssertEqual(settings.rules, AutoKeepRules(isOn: true, capBytes: 5 * AutoKeepRules.gigabyte, playsToKeep: 10, keepsLikedAtOnce: false))

        let again = OfflineSaveSettings(flag: OfflineModeFlag(defaults: defaults), defaults: defaults)
        XCTAssertEqual(again.rules, settings.rules)
    }

    func testTheStringsAreTranslatedAndTheCountsFill() {
        LanguageBundle.override = "en"
        XCTAssertEqual(OfflineText.title, "Offline storage")
        XCTAssertEqual(OfflineText.format("auto_keep_plays_value", 3), "3 plays")
        XCTAssertEqual(OfflineText.format("lyrics_for_backup_progress", 2, 9), "Saving 2 of 9…")
        LanguageBundle.override = "ko"
        XCTAssertEqual(OfflineText.title, "오프라인 저장소")
        XCTAssertEqual(OfflineText.format("lyrics_for_backup_progress", 2, 9), "9곡 중 2곡 저장 중…")
    }
}
