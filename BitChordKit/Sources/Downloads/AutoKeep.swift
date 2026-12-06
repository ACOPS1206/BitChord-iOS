import BitChordCore
import Foundation

// iOS only. Songs that are streamed become downloads on their own once they are clearly wanted: a
// song heard a few times, or one that is liked. Not a cache (the audio cache keeps what played
// until it is full, and forgets); these are saved files, in the same library as the user's own
// downloads, until the space set aside for them is used up, when the ones heard longest ago go.

/// What the user set for keeping streamed songs.
public struct AutoKeepRules: Equatable, Sendable {
    public var isOn: Bool
    /// The most that kept songs may take on disk. Downloads the user asked for are not counted.
    public var capBytes: Int64
    /// How many plays (each one past the half-minute mark) make a song worth keeping.
    public var playsToKeep: Int
    /// Whether liking a song keeps it at once, without waiting for the plays.
    public var keepsLikedAtOnce: Bool

    public init(isOn: Bool = false, capBytes: Int64 = 2 * AutoKeepRules.gigabyte, playsToKeep: Int = 3, keepsLikedAtOnce: Bool = true) {
        self.isOn = isOn
        self.capBytes = capBytes
        self.playsToKeep = playsToKeep
        self.keepsLikedAtOnce = keepsLikedAtOnce
    }

    public static let gigabyte: Int64 = 1_000_000_000
    /// The space limits offered, in gigabytes.
    public static let capChoicesGB = [1, 2, 5, 10, 20]
    /// The play counts offered.
    public static let playChoices = [2, 3, 5, 10]
}

/// What the keeper remembers between launches.
public struct AutoKeepLedger: Codable, Equatable, Sendable {
    /// A song the keeper downloaded, and so may delete.
    public struct Kept: Codable, Equatable, Sendable, Identifiable {
        public var videoId: String
        public var title: String
        public var artist: String
        public var keptAt: Date
        public var lastPlayedAt: Date
        public var id: String { videoId }
    }

    /// How often a song not yet kept has been heard.
    public struct Tally: Codable, Equatable, Sendable {
        public var count: Int
        public var last: Date
    }

    public var kept: [String: Kept] = [:]
    public var tallies: [String: Tally] = [:]

    /// How many songs' play counts are remembered; the least recently heard go first.
    static let tallyLimit = 500

    public init() {}

    mutating func trimTallies() {
        guard tallies.count > Self.tallyLimit else { return }
        for id in tallies.sorted(by: { $0.value.last < $1.value.last }).prefix(tallies.count - Self.tallyLimit).map(\.key) {
            tallies[id] = nil
        }
    }
}

/// The decisions, apart from the disk and the network.
public enum AutoKeepPolicy {
    /// Whether a song heard `plays` times (and `liked` or not) should be kept now.
    public static func shouldKeep(plays: Int, liked: Bool, rules: AutoKeepRules) -> Bool {
        guard rules.isOn else { return false }
        return (liked && rules.keepsLikedAtOnce) || plays >= max(1, rules.playsToKeep)
    }

    /// Which of `kept` to delete so what is left fits `capBytes`: the one heard longest ago first.
    /// A song with no size (not on disk yet) counts for nothing and is never chosen; one in
    /// `protected` (playing, say) is passed over.
    public static func evictions(kept: [AutoKeepLedger.Kept], sizes: [String: Int64], capBytes: Int64, protected: Set<String> = []) -> [String] {
        var total = kept.reduce(Int64(0)) { $0 + (sizes[$1.videoId] ?? 0) }
        guard total > capBytes else { return [] }
        var chosen: [String] = []
        for entry in kept.sorted(by: { ($0.lastPlayedAt, $0.keptAt) < ($1.lastPlayedAt, $1.keptAt) }) {
            guard total > capBytes else { break }
            guard let size = sizes[entry.videoId], size > 0, !protected.contains(entry.videoId) else { continue }
            chosen.append(entry.videoId)
            total -= size
        }
        return chosen
    }
}

/// Counts what is heard and liked, downloads what has earned it, and deletes the oldest of its own
/// when over its limit. Everything it touches is passed in, so the app wires the real library and
/// queue and a test wires fakes.
@MainActor
public final class AutoKeeper {
    public struct Hooks {
        public var rules: () -> AutoKeepRules
        /// Whether `song` could be downloaded at all: not a file already on the device.
        public var isEligible: (Song) -> Bool
        /// Whether the song is on the device (a download, kept or asked for).
        public var isSaved: (String) -> Bool
        /// Whether a download of it is queued or running.
        public var isInFlight: (String) -> Bool
        /// Whether a download may start now: online, not in offline mode, Wi-Fi if that is required.
        public var canDownloadNow: () -> Bool
        public var enqueue: (Song) -> Void
        /// The file's size on disk, nil if there is none.
        public var sizeOf: (String) -> Int64?
        public var remove: ([String]) -> Void
        /// Songs that must not be deleted right now (what is playing).
        public var protected: () -> Set<String>
        public var now: () -> Date

        public init(
            rules: @escaping () -> AutoKeepRules,
            isEligible: @escaping (Song) -> Bool,
            isSaved: @escaping (String) -> Bool,
            isInFlight: @escaping (String) -> Bool,
            canDownloadNow: @escaping () -> Bool,
            enqueue: @escaping (Song) -> Void,
            sizeOf: @escaping (String) -> Int64?,
            remove: @escaping ([String]) -> Void,
            protected: @escaping () -> Set<String> = { [] },
            now: @escaping () -> Date = Date.init
        ) {
            self.rules = rules
            self.isEligible = isEligible
            self.isSaved = isSaved
            self.isInFlight = isInFlight
            self.canDownloadNow = canDownloadNow
            self.enqueue = enqueue
            self.sizeOf = sizeOf
            self.remove = remove
            self.protected = protected
            self.now = now
        }
    }

    public private(set) var ledger = AutoKeepLedger()
    private let store: JSONFileStore?
    private let hooks: Hooks
    private static let fileName = "auto-keep.json"

    /// - Parameter store: where the ledger is kept; nil keeps it in memory.
    public init(store: JSONFileStore?, hooks: Hooks) {
        self.store = store
        self.hooks = hooks
        if let store, let loaded = try? store.load(AutoKeepLedger.self, from: Self.fileName) {
            ledger = loaded
        }
    }

    /// The songs kept, newest first.
    public var kept: [AutoKeepLedger.Kept] {
        ledger.kept.values.sorted { $0.keptAt > $1.keptAt }
    }

    /// What the kept songs take on disk right now.
    public func keptBytes() -> Int64 {
        ledger.kept.keys.reduce(Int64(0)) { $0 + (hooks.sizeOf($1) ?? 0) }
    }

    // MARK: Events

    /// `song` was listened to (the app calls this once a play has run past the half-minute mark).
    public func listened(_ song: Song) {
        let rules = hooks.rules()
        guard rules.isOn, hooks.isEligible(song) else { return }
        let now = hooks.now()
        if var entry = ledger.kept[song.videoId] {
            entry.lastPlayedAt = now
            ledger.kept[song.videoId] = entry
            persist()
            return
        }
        // Saved some other way (the user's own download): nothing to count or to delete.
        guard !hooks.isSaved(song.videoId) else { return }
        var tally = ledger.tallies[song.videoId] ?? AutoKeepLedger.Tally(count: 0, last: now)
        tally.count += 1
        tally.last = now
        ledger.tallies[song.videoId] = tally
        ledger.trimTallies()
        if AutoKeepPolicy.shouldKeep(plays: tally.count, liked: false, rules: rules) {
            keep(song)
        } else {
            persist()
        }
    }

    /// `song` was liked.
    public func liked(_ song: Song) {
        let rules = hooks.rules()
        guard rules.isOn, rules.keepsLikedAtOnce, hooks.isEligible(song),
              ledger.kept[song.videoId] == nil, !hooks.isSaved(song.videoId) else { return }
        keep(song)
    }

    private func keep(_ song: Song) {
        guard hooks.canDownloadNow(), !hooks.isInFlight(song.videoId) else {
            persist()
            return
        }
        let now = hooks.now()
        ledger.kept[song.videoId] = AutoKeepLedger.Kept(videoId: song.videoId, title: song.title, artist: song.artist, keptAt: now, lastPlayedAt: now)
        ledger.tallies[song.videoId] = nil
        persist()
        hooks.enqueue(song)
    }

    // MARK: Housekeeping

    /// Forgets kept songs whose download never produced a file (cancelled, failed), and deletes the
    /// oldest ones while the rest are over the limit. Safe to call as often as is convenient.
    @discardableResult
    public func settle() -> [String] {
        var changed = false
        for id in Array(ledger.kept.keys) where !hooks.isSaved(id) && !hooks.isInFlight(id) {
            ledger.kept[id] = nil
            changed = true
        }
        let rules = hooks.rules()
        var sizes: [String: Int64] = [:]
        for id in ledger.kept.keys { sizes[id] = hooks.sizeOf(id) }
        var protected = hooks.protected()
        for id in ledger.kept.keys where hooks.isInFlight(id) { protected.insert(id) }
        let doomed = AutoKeepPolicy.evictions(kept: Array(ledger.kept.values), sizes: sizes, capBytes: rules.capBytes, protected: protected)
        if !doomed.isEmpty {
            hooks.remove(doomed)
            for id in doomed { ledger.kept[id] = nil }
            changed = true
        }
        if changed { persist() }
        return doomed
    }

    /// Keeps `videoId` for good: it stays on the device but is no longer the keeper's to delete.
    public func release(_ videoId: String) {
        guard ledger.kept.removeValue(forKey: videoId) != nil else { return }
        persist()
    }

    /// Deletes `videoId`'s file and forgets it, and will not keep it again until it is heard anew.
    public func discard(_ videoId: String) {
        guard ledger.kept.removeValue(forKey: videoId) != nil else { return }
        hooks.remove([videoId])
        persist()
    }

    /// Deletes everything the keeper kept.
    public func discardAll() {
        let ids = Array(ledger.kept.keys)
        guard !ids.isEmpty else { return }
        ledger.kept.removeAll()
        hooks.remove(ids)
        persist()
    }

    private func persist() {
        guard let store else { return }
        do { try store.save(ledger, to: Self.fileName) } catch {
            DebugLog.e("Downloads", "could not save the auto-keep ledger", error: error)
        }
    }
}
