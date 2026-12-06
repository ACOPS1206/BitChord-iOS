import CryptoKit
import Foundation

/// The lyrics last found for each track, kept on disk so a track still has them with no
/// connection (the offline backup plays without one). Written whenever a lookup succeeds, read
/// only when one comes back empty: the network's answer always wins.
///
/// Two shelves. The *cache* is every lookup that worked, pruned to the newest `limit`. The
/// *saved* shelf is the lyrics somebody asked to keep (``pin(_:videoId:title:artist:)``): never
/// pruned, listed by ``pinned()``, and refreshed in place when a later lookup finds newer lines.
public final class LyricsDiskStore: Sendable {
    /// How many cached tracks are kept; the oldest go first. Saved lyrics are not counted.
    static let limit = 3_000

    private let directory: URL
    private let pinnedDirectory: URL

    /// - Parameter pinnedDirectory: where saved lyrics live. A folder beside `directory` by
    ///   default, never inside it, so pruning the cache can't see it.
    public init(directory: URL, pinnedDirectory: URL? = nil) {
        self.directory = directory
        self.pinnedDirectory = pinnedDirectory
            ?? directory.deletingLastPathComponent().appending(path: directory.lastPathComponent + "Saved", directoryHint: .isDirectory)
    }

    /// The cache is `Application Support/BitChord/Lyrics`, kept out of device backups: everything in
    /// it can be fetched again. The saved shelf is `Application Support/BitChord/LyricsSaved`.
    public static var standard: LyricsDiskStore {
        LyricsDiskStore(directory: URL.applicationSupportDirectory.appending(path: "BitChord", directoryHint: .isDirectory)
            .appending(path: "Lyrics", directoryHint: .isDirectory))
    }

    /// Bumped when the saved shape changes; a file of another version is treated as not saved.
    private static let version = 1

    /// The track's name and when it was saved are only written on the saved shelf, and are optional
    /// so the cache's older files still read.
    private struct Saved: Codable {
        var version: Int
        var source: String
        var lines: [LyricLine]
        var videoId: String?
        var title: String?
        var artist: String?
        var savedAt: Date?
    }

    /// A digest of the id: no two ids share a file, and no id can name a path outside the directory.
    private func file(for videoId: String, in folder: URL) -> URL? {
        guard !videoId.isEmpty else { return nil }
        let name = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".json")
    }

    private func file(for videoId: String) -> URL? { file(for: videoId, in: directory) }
    private func pinnedFile(for videoId: String) -> URL? { file(for: videoId, in: pinnedDirectory) }

    public func save(_ result: LyricsResult, for videoId: String) {
        // Saved on purpose: the new lines replace the old in place, keeping the name and date.
        if let pinnedFile = pinnedFile(for: videoId), let existing = readSaved(pinnedFile) {
            var updated = existing
            updated.source = result.source.rawValue
            updated.lines = result.lines
            if let data = try? JSONEncoder().encode(updated) { try? data.write(to: pinnedFile, options: .atomic) }
            return
        }
        guard let file = file(for: videoId),
              let data = try? JSONEncoder().encode(Saved(version: Self.version, source: result.source.rawValue, lines: result.lines)) else { return }
        makeFolder(directory, excludedFromBackup: true)
        try? data.write(to: file, options: .atomic)
        // ponytail: pruned on a random one in fifty saves, off the caller's thread; an index if
        // the listing ever shows up in a profile.
        if Int.random(in: 0..<50) == 0 { Task.detached(priority: .utility) { self.prune() } }
    }

    /// The saved lyrics if there are any, else the cached ones.
    public func load(_ videoId: String) -> LyricsResult? {
        for file in [pinnedFile(for: videoId), file(for: videoId)].compactMap({ $0 }) {
            if let saved = readSaved(file), let source = LyricsSource(rawValue: saved.source), !saved.lines.isEmpty {
                return LyricsResult(source: source, lines: saved.lines)
            }
        }
        return nil
    }

    private func readSaved(_ file: URL) -> Saved? {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == Self.version else { return nil }
        return saved
    }

    private func makeFolder(_ folder: URL, excludedFromBackup: Bool) {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard excludedFromBackup else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = folder
        try? folder.setResourceValues(values)
    }

    // MARK: Saved on purpose

    /// One track's lyrics somebody asked to keep.
    public struct PinnedLyrics: Hashable, Sendable, Identifiable {
        public let videoId: String
        public let title: String
        public let artist: String
        public let source: LyricsSource
        public let isWordSynced: Bool
        public let savedAt: Date
        /// The file's size on disk.
        public let bytes: Int
        public var id: String { videoId }
    }

    /// Keeps `result` for `videoId` until ``unpin(_:)``; it is no longer a cached entry, so
    /// pruning never takes it. Not excluded from device backups, unlike the cache: it was asked
    /// for, and it is a few kilobytes.
    @discardableResult
    public func pin(_ result: LyricsResult, videoId: String, title: String, artist: String, now: Date = Date()) -> Bool {
        guard !result.lines.isEmpty, let pinnedFile = pinnedFile(for: videoId),
              let data = try? JSONEncoder().encode(Saved(
                  version: Self.version, source: result.source.rawValue, lines: result.lines,
                  videoId: videoId, title: title, artist: artist, savedAt: now
              )) else { return false }
        makeFolder(pinnedDirectory, excludedFromBackup: false)
        do { try data.write(to: pinnedFile, options: .atomic) } catch { return false }
        if let cached = file(for: videoId) { try? FileManager.default.removeItem(at: cached) }
        return true
    }

    public func isPinned(_ videoId: String) -> Bool {
        pinnedFile(for: videoId).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Stops keeping the lyrics. They go with it: a track that is still wanted offline is looked up again.
    public func unpin(_ videoId: String) {
        if let pinnedFile = pinnedFile(for: videoId) { try? FileManager.default.removeItem(at: pinnedFile) }
    }

    public func unpinAll() {
        try? FileManager.default.removeItem(at: pinnedDirectory)
    }

    /// Everything saved, newest first.
    public func pinned() -> [PinnedLyrics] {
        let files = (try? FileManager.default.contentsOfDirectory(at: pinnedDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.compactMap { file -> PinnedLyrics? in
            guard file.pathExtension == "json", let saved = readSaved(file), let videoId = saved.videoId,
                  let source = LyricsSource(rawValue: saved.source) else { return nil }
            return PinnedLyrics(
                videoId: videoId, title: saved.title ?? "", artist: saved.artist ?? "", source: source,
                isWordSynced: saved.lines.contains(where: \.isWordSynced),
                savedAt: saved.savedAt ?? .distantPast,
                bytes: (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            )
        }
        .sorted { $0.savedAt > $1.savedAt }
    }

    func prune() {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }
        guard files.count > Self.limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.limit) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
