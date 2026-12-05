import Foundation
import Lyrics
import Observation
import SwiftUI

/// The panel's line-level state: which rows are being sung, which one the page is heading for,
/// and whether the reader has taken over the scroll (Android: the state half of `LyricsPanel` in
/// PlayerLyrics.kt). Updated from the frame clock, but only *published* when a value changes, so a
/// frame costs a comparison and the SwiftUI list re-renders a few times per line, not per frame.
@MainActor
@Observable
final class LyricsPanelModel {
    private(set) var lines: [LyricLine] = []
    /// Whether the source stamps its lines at all. Plain lyrics don't follow the song.
    private(set) var isSynced = false
    /// Only a song that actually names a second voice is laid out as a duet.
    private(set) var isDuet = false
    /// Every row still being sung (overlapping vocals included).
    private(set) var activeRows: [Int] = []
    /// The uppermost unfinished vocal: owns the brightness until its end.
    private(set) var scrollLine = -1
    /// Where the page is heading — a run-up ahead of the singing, so the words are under your
    /// eye when they land rather than settling after the downbeat.
    private(set) var leadLine = -1
    /// Reading by hand: following is suspended, the blur clears and the stack flattens.
    var browsing = false
    /// The list is moving under a finger or a fling.
    var isScrolling = false

    /// The row the stack arranges itself around.
    var focusLine: Int { leadLine >= 0 ? leadLine : scrollLine }

    func setLines(_ lines: [LyricLine]) {
        guard lines != self.lines else { return }
        self.lines = lines
        let synced = lines.contains { $0.timeMs > 0 }
        if synced != isSynced { isSynced = synced }
        let duet = lines.contains { $0.alignment == .end }
        if duet != isDuet { isDuet = duet }
        activeRows = []
        scrollLine = -1
        leadLine = -1
    }

    /// Re-derives the line-level state for a lyric position. Cheap, and silent unless something
    /// changed.
    func update(positionMs: Int) {
        guard isSynced else {
            if !activeRows.isEmpty { activeRows = [] }
            if scrollLine != -1 { scrollLine = -1 }
            if leadLine != -1 { leadLine = -1 }
            return
        }
        let rows = LyricFocus.activeRows(lines, positionMs: positionMs)
        if rows != activeRows { activeRows = rows }
        let scroll = rows.first ?? -1
        if scroll != scrollLine { scrollLine = scroll }
        let ahead = positionMs + LyricFocus.scrollLeadMs(lines, positionMs: positionMs)
        let lead = LyricFocus.activeRows(lines, positionMs: ahead).first ?? -1
        if lead != leadLine { leadLine = lead }
    }

    func isActive(_ index: Int) -> Bool { isSynced && activeRows.contains(index) }

    /// Signed distance from the line being sung — brightness can't run ahead of the words.
    func offset(of index: Int) -> Int { scrollLine < 0 ? 0 : index - scrollLine }
}

/// How a row looks for where it sits relative to the singing (the browsing flatten, PRESSED_SCALE,
/// and the Android app's LINE_FALLOFF_* / INACTIVE_SCALE, which iOS tunes toward Apple Music: the
/// lines around the sung one are much dimmer, blur further out, and sit a little smaller).
/// Pure, so the hierarchy is testable.
enum LyricRowStyle {
    /// Indexed by distance from the playing line; the last entry stands for everything further.
    static let falloffAlpha: [Double] = [1, 0.55, 0.45, 0.38, 0.32]
    static let falloffBlur: [CGFloat] = [0, 1.5, 2.5, 3.5, 4.5]
    static let browsingAlpha = 0.8
    static let inactiveScale: CGFloat = 0.94
    static let pressedScale: CGFloat = 0.96
    /// The unsung tail of a word-synced line, and a not-yet-sung line on a line-synced source.
    static let unsungAlpha = 0.35
    static let plainAlpha = 0.95
    static let backingAlpha = 0.72
    static let subAlpha = 0.85
    /// Apple's bloom on the line being sung, at its very strongest.
    static let glowAlpha: CGFloat = 0.62

    static func step(forDistance distance: Int) -> Int { min(abs(distance), falloffAlpha.count - 1) }

    static func alpha(synced: Bool, active: Bool, browsing: Bool, distance: Int) -> Double {
        if !synced { return plainAlpha }
        if active { return 1 }
        if browsing { return browsingAlpha }
        return falloffAlpha[step(forDistance: distance)]
    }

    /// Blur only where the listener wants it and the page is following along; never on the
    /// playing line.
    static func blur(synced: Bool, active: Bool, browsing: Bool, distance: Int, blurEnabled: Bool) -> CGFloat {
        if !synced || !blurEnabled || browsing || active { return 0 }
        return falloffBlur[step(forDistance: distance)]
    }

    /// Whether a line's background vocal is drawn: while it is sung, and whenever the page is not
    /// following the singing.
    static func backingShown(synced: Bool, active: Bool, browsing: Bool) -> Bool {
        !synced || active || browsing
    }

    static func scale(pressed: Bool, active: Bool) -> CGFloat {
        if pressed { return pressedScale }
        return active ? 1 : inactiveScale
    }

    /// The whole-line brightness of a line with no word timings: lit once it starts (or when the
    /// source has no timing at all), otherwise held back to match a word-synced line's tail.
    static func litAlpha(synced: Bool, sung: Bool, active: Bool) -> Double {
        (!synced || sung || active) ? 1 : unsungAlpha
    }

    /// The dim copy under a word-synced line's sweep: fully lit once the page has left it.
    static func tailAlpha(sung: Bool) -> Double { sung ? 1 : unsungAlpha }
}

/// The curve and timings every handover runs on (Android's LYRIC_EASING, LYRIC_SETTLE_MS).
enum LyricMotion {
    /// Away quickly, in slowly and softly — one curve for dimming, blurring, scaling and the scroll.
    static func easing(milliseconds: Int) -> Animation {
        .timingCurve(0.41, 0, 0.12, 0.99, duration: Double(milliseconds) / 1_000)
    }

    static let settle = easing(milliseconds: 400)

    /// The page's own move to the sung line: quick off the mark, a long soft landing (Apple
    /// Music's feel). The rows' fan-out reads the same curve (``LyricHandover``), so the page and
    /// the rows trailing it stay on one clock.
    static func glide(milliseconds: Int) -> Animation {
        .timingCurve(LyricHandover.controlPoints.0, LyricHandover.controlPoints.1,
                     LyricHandover.controlPoints.2, LyricHandover.controlPoints.3,
                     duration: Double(milliseconds) / 1_000)
    }

    /// A row growing to the line being sung, or shrinking from it: a soft spring (mass 2, stiffness
    /// 100, damping 25 — AMLL's, which settles in about two thirds of a second without a visible
    /// overshoot), slower and rounder than the dimming and the blur.
    static let scale = Animation.interpolatingSpring(mass: 2, stiffness: 100, damping: 25)

    /// The background vocal fading in as its line is sung and out as the page leaves (0.3 s).
    static func backingReveal(reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : .easeInOut(duration: 0.3)
    }

    /// What iOS's Reduce Motion puts in place of the travel: a short, gentle ease, never a snap.
    static let reduced = Animation.easeInOut(duration: Double(LyricFollow.shortEase.durationMs) / 1_000)

    /// The panel's curve, or the short ease under Reduce Motion. The in-app "Reduce animation"
    /// toggle does not come here: on Android it gates only the glow and the sub-lyric reveal.
    static func easing(milliseconds: Int, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : easing(milliseconds: milliseconds)
    }

    /// A line followed late, after a move that was still running when it landed: the
    /// move takes the time left to the line's stamp, so the page catches up rather than trailing a
    /// whole run-up behind. Never shorter than the Reduce Motion ease, never longer than the run-up.
    static func catchUpMs(lineStartMs: Int, positionMs: Int, runUpMs: Int) -> Int {
        min(max(lineStartMs - positionMs, LyricFollow.shortEase.durationMs), runUpMs)
    }

    /// How the page gets to the playing line.
    static func follow(placed: Bool, systemReduceMotion: Bool, rowOnScreen: Bool, leadMs: Int) -> LyricFollow {
        if !placed { return .jump }
        if systemReduceMotion { return .shortEase }
        return rowOnScreen ? .glide(milliseconds: leadMs) : .staged
    }
}

/// How the page gets to the playing line (Android: the `LaunchedEffect(focusLine, ...)` in PlayerLyrics.kt).
enum LyricFollow: Equatable {
    /// The first placement of a track: straight to the line, no travel.
    case jump
    /// The line is on screen: the run-up's own duration, on the panel's curve.
    case glide(milliseconds: Int)
    /// The line is somewhere off screen (a seek): the list's own staged scroll.
    case staged
    /// iOS's Reduce Motion: the travel is replaced by a short, gentle ease.
    case shortEase

    var animation: Animation? {
        switch self {
        case .jump: nil
        case .glide(let milliseconds): LyricMotion.glide(milliseconds: milliseconds)
        case .staged: .smooth(duration: Double(durationMs) / 1_000)
        case .shortEase: LyricMotion.reduced
        }
    }

    /// How long the move takes: the page is still on its way until then.
    var durationMs: Int {
        switch self {
        case .jump: 0
        case .glide(let milliseconds): milliseconds
        case .staged: 500
        case .shortEase: 200
        }
    }
}

/// How the rows fan out as the page moves between lines (Android: STAGGER_STEPS, STAGGER_FRACTION,
/// ScrollRun, and the row's `translationY`, PlayerLyrics.kt:359-366, 1804-1868; on iOS seven rows
/// at 8 % a step, each step 5 % shorter than the one before, on a quicker curve: the open-source
/// Apple Music clone AMLL fans every visible row out like that, 50 ms apart, each step shrinking
/// by the same 5 %, which is the wave that runs down the whole page rather than the top of it).
///
/// The rows do not travel as a block. Each row after the one being scrolled to sets off a little
/// later than the row before it, up to seven rows back, on the same curve as the scroll, so the
/// spacing opens as the page leaves and closes as it arrives. Rows at or above the new line move
/// with the list and carry no offset at all.
enum LyricHandover {
    static let steps = 7
    static let fraction = 0.08
    /// Each step after the first is this much of the one before it.
    static let decay = 0.95
    /// The scroll's cubic-bezier, which the rows' offsets are read off as well. No overshoot: a
    /// row never trails backwards.
    static let controlPoints: (Double, Double, Double, Double) = (0.16, 0, 0.19, 1)
    private static let curve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: controlPoints.0, y: controlPoints.1),
        endControlPoint: UnitPoint(x: controlPoints.2, y: controlPoints.3)
    )

    /// The last row to arrive does so this long after the page sets off.
    static func spanMs(durationMs: Int) -> Double { Double(durationMs) + delayMs(behind: steps, durationMs: durationMs) }

    /// How long a row `behind` rows after the new line waits before it follows: the sum of the
    /// steps up to it, each a `fraction` of the move and `decay` of the one before.
    static func delayMs(behind: Int, durationMs: Int) -> Double {
        var delay = 0.0
        var step = fraction * Double(durationMs)
        for _ in 0..<min(max(behind, 0), steps) {
            delay += step
            step *= decay
        }
        return delay
    }

    /// Rows behind the one being scrolled to are the ones that fan out: those after it on a move
    /// down the list, those before it on a move back up.
    static func behind(index: Int, focus: Int, delta: CGFloat) -> Int {
        delta >= 0 ? index - focus : focus - index
    }

    /// How far below (for a downward move: the sign of `delta`) where the list has taken it a row
    /// is held back, `elapsedMs` into a move of `delta` points over `durationMs`.
    static func shift(delta: CGFloat, elapsedMs: Double, durationMs: Int, delayMs: Double) -> CGFloat {
        guard delayMs > 0, durationMs > 0 else { return 0 }
        func eased(_ ms: Double) -> Double { curve.value(at: min(max(ms / Double(durationMs), 0), 1)) }
        return delta * CGFloat(eased(elapsedMs) - eased(elapsedMs - delayMs))
    }
}

extension String {
    /// Whether a translation actually says something different from the original — a line the
    /// service handed back unchanged gets no second copy of itself.
    func lyricDiffers(from original: String) -> Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != original.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

extension LyricLine {
    /// The answering vocal without the parentheses text-only sources wrap it in; Apple Music
    /// draws the equivalent line bare. Applied to the words too, so the sweep still finds each
    /// word in the text it draws.
    func withoutBracketPunctuation() -> LyricLine {
        func strip(_ string: String) -> String {
            string.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var copy = self
        copy.text = strip(text)
        copy.words = words.compactMap { word in
            let text = strip(word.text)
            return text.isEmpty ? nil : LyricWord(startMs: word.startMs, endMs: word.endMs, text: text)
        }
        return copy
    }
}
