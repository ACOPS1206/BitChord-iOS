import BitChordCore
import Downloads
import Foundation

/// Tells the ``AutoKeeper`` what is heard and what is liked. A play counts once the track has run
/// for half its length or half a minute, whichever is less, so a skip doesn't.
///
/// Only the track that is playing can be liked from the player, so that is the only like heard
/// here; a song liked from a menu is counted by the plays it gets afterwards.
@MainActor
final class AutoKeepObserver: PlaybackEventObserver {
    private let keeper: () -> AutoKeeper?
    private var current: String?
    private var counted = false

    init(keeper: @escaping () -> AutoKeeper?) {
        self.keeper = keeper
    }

    func playback(didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool, previousPositionMs: Int64) {
        current = song.videoId
        counted = false
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        guard isPlaying, !counted, current == song.videoId else { return }
        let threshold = durationMs > 0 ? min(30_000, durationMs / 2) : 30_000
        guard positionMs >= threshold, let keeper = keeper() else { return }
        counted = true
        keeper.listened(song)
        // After the count, so a song that has just been kept is already on the ledger.
        keeper.settle()
    }

    func playback(didChangeLike status: LikeStatus, song: Song) {
        guard status == .like else { return }
        keeper()?.liked(song)
    }

    func playbackDidStop() {
        current = nil
    }
}
