import BitChordCore
import Lyrics
import SwiftUI

/// The song menu's row for keeping a track's lyrics for offline: looks them up now and saves what
/// is found, or deletes the saved copy. Lyrics already inside a downloaded file need no saving, so
/// the menu leaves this row off for a file on the device.
struct SongLyricsOfflineRow: View {
    let song: Song
    let accent: Color

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var phase = Phase.idle

    private enum Phase {
        case idle, saving, saved, missing, switchedOff
    }

    var body: some View {
        Group {
            switch phase {
            case .idle:
                SheetActionRow(symbol: "text.quote", label: OfflineText.tr("song_save_lyrics"), accent: accent,
                               identifier: "songActions.lyricsOffline") { save() }
            case .saving:
                SheetActionRow(symbol: "text.quote", label: OfflineText.tr("song_lyrics_saving"), accent: accent, enabled: false,
                               identifier: "songActions.lyricsOffline") {}
            case .saved:
                SheetActionRow(symbol: "text.quote", label: OfflineText.tr("song_lyrics_saved"), value: OfflineText.tr("remove"),
                               tint: accent, accent: accent, identifier: "songActions.lyricsOffline") {
                    model.lyrics.unpinLyrics(song.videoId)
                    phase = .idle
                }
            case .missing:
                SheetActionRow(symbol: "text.quote", label: OfflineText.tr("song_lyrics_none"), value: L10n.retry, accent: accent,
                               identifier: "songActions.lyricsOffline") { save() }
            case .switchedOff:
                SheetActionRow(symbol: "text.quote", label: OfflineText.tr("song_lyrics_unavailable"), accent: accent, enabled: false,
                               identifier: "songActions.lyricsOffline") {}
            }
        }
        .task(id: song.videoId) {
            phase = model.lyrics.isLyricsPinned(song.videoId) ? .saved : .idle
        }
    }

    private func save() {
        phase = .saving
        let track = LyricsTrack(videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
                                durationMs: song.durationMillis)
        let preferences = LyricsPreferences(settings: settings)
        let videoId = song.videoId
        Task {
            let outcome = await model.lyrics.pinLyrics(for: track, preferences: preferences)
            // The sheet may have moved on to another song while the lookup ran.
            guard song.videoId == videoId else { return }
            switch outcome {
            case .saved: phase = .saved
            case .notFound: phase = .missing
            case .unavailable: phase = .switchedOff
            }
        }
    }
}
