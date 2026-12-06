import BitChordCore
import Foundation
import Observation

/// The local music source: one folder, or one ZIP / TAR, chosen in Files, indexed, and read in place.
///
/// What it keeps on disk (Application Support, all excluded from backup because a rescan rebuilds it):
/// the choice (a bookmark to the original and its name), the index (tags, as JSON), one small cover
/// per album, and the cache of unpacked archive tracks. It never copies the music itself.
@MainActor
@Observable
public final class LocalSourceStore {
    public struct Config: Codable, Hashable, Sendable {
        public var kind: LocalFolderIndex.Kind
        public var name: String
        public var bookmark: Data
        public var cacheLimit: Int64
    }

    public enum Failure: Error, Equatable {
        case unreadable
        case nothingFound
    }

    public private(set) var config: Config?
    public private(set) var library: LocalMusicLibrary?
    public private(set) var isScanning = false
    public private(set) var scanProgress: LocalFolderScanner.Progress?
    /// Bumped whenever the index changes, so screens that show it reload.
    public private(set) var revision = 0
    /// How far a lyrics-file pass has got; nil when none is running.
    public private(set) var lyricsSave: LyricsSaveProgress?

    public struct LyricsSaveProgress: Equatable, Sendable {
        public var done: Int
        public var total: Int
    }

    private let directory: URL
    private let cache: LocalArchiveCache
    private var accessed: URL?
    /// The archive's table of contents, read when the first track is played (a gzipped TAR is
    /// inflated end to end to list it, which doesn't belong in a launch).
    private var archive: MusicArchive?
    private var archiveURL: URL?
    private var rootURL: URL?
    private var lyricsTask: Task<LocalLyricsWriter.Summary, Error>?

    public init(directory: URL) {
        self.directory = directory
        cache = LocalArchiveCache(directory: directory.appending(path: "Unpacked", directoryHint: .isDirectory))
        load()
    }

    public var isConfigured: Bool { config != nil && library != nil }
    public var name: String { config?.name ?? "" }

    private var configURL: URL { directory.appending(path: "source.json") }
    private var indexURL: URL { directory.appending(path: "index.json") }
    private var artDirectory: URL { directory.appending(path: "Covers", directoryHint: .isDirectory) }
    private var unpackDirectory: URL { directory.appending(path: "Unpacked", directoryHint: .isDirectory) }

    // MARK: Loading

    private func load() {
        guard let data = try? Data(contentsOf: configURL), let config = try? JSONDecoder().decode(Config.self, from: data),
              let url = resolve(config) else { return }
        self.config = config
        open(url, kind: config.kind)
        if let data = try? Data(contentsOf: indexURL), let index = try? JSONDecoder().decode(LocalFolderIndex.self, from: data),
           index.version == LocalFolderIndex.currentVersion {
            library = LocalMusicLibrary(index: index, root: config.kind == .folder ? url : nil, artDirectory: artDirectory, unpackDirectory: unpackDirectory)
        }
    }

    /// The original again, from the bookmark; a stale bookmark is renewed.
    private func resolve(_ config: Config) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: config.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = try? url.bookmarkData() {
                var renewed = config
                renewed.bookmark = fresh
                save(renewed)
            }
        }
        return url
    }

    /// Starts reading the original for as long as the source is in use: a file picked in Files can
    /// only be read inside this, and a track plays from it minutes after the scan.
    private func open(_ url: URL, kind: LocalFolderIndex.Kind) {
        close()
        if url.startAccessingSecurityScopedResource() { accessed = url }
        archiveURL = kind == .archive ? url : nil
        rootURL = url
    }

    private func close() {
        accessed?.stopAccessingSecurityScopedResource()
        accessed = nil
        archive = nil
        archiveURL = nil
        rootURL = nil
    }

    private func save(_ config: Config) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(config) { try? data.write(to: configURL, options: .atomic) }
    }

    private func excludeFromBackup() {
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    // MARK: Choosing and scanning

    /// Makes `url` (a folder, or a `.zip` / `.tar` / `.tar.gz` / `.tgz` file picked in Files) the
    /// source and indexes it. Throws when it can't be read or holds no music; the previous source is
    /// kept then.
    public func choose(_ url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
              let bookmark = try? url.bookmarkData() else { throw Failure.unreadable }
        let kind: LocalFolderIndex.Kind = isDirectory.boolValue ? .folder : .archive
        let name = isDirectory.boolValue ? url.lastPathComponent : (url.lastPathComponent as NSString).deletingPathExtension
        let fresh = Config(kind: kind, name: name, bookmark: bookmark, cacheLimit: config?.cacheLimit ?? LocalArchiveCache.defaultLimit)
        let previous = config?.bookmark == bookmark ? library?.index : nil
        guard let index = try await scan(url, kind: kind, name: name, previous: previous), !index.tracks.isEmpty else { throw Failure.nothingFound }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        excludeFromBackup()
        config = fresh
        save(fresh)
        open(url, kind: kind)
        adopt(index, root: kind == .folder ? url : nil)
        await cache.setLimit(fresh.cacheLimit)
        await cache.clear()
    }

    /// Reads the original again; unchanged files keep their entries without being opened.
    public func rescan() async {
        guard let config, let url = resolve(config), !isScanning else { return }
        guard let index = try? await scan(url, kind: config.kind, name: config.name, previous: library?.index), !index.tracks.isEmpty else { return }
        open(url, kind: config.kind)
        adopt(index, root: config.kind == .folder ? url : nil)
    }

    private func scan(_ url: URL, kind: LocalFolderIndex.Kind, name: String, previous: LocalFolderIndex?) async throws -> LocalFolderIndex? {
        isScanning = true
        scanProgress = nil
        defer { isScanning = false; scanProgress = nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let art = artDirectory
        switch kind {
        case .folder:
            return await LocalFolderScanner.scan(folder: url, name: name, previous: previous, artDirectory: art) { [weak self] progress in
                Task { @MainActor in self?.scanProgress = progress }
            }
        case .archive:
            return try await Task.detached(priority: .userInitiated) {
                let archive = try MusicArchive.open(url: url)
                return LocalFolderScanner.scan(archive: archive, name: name, artDirectory: art)
            }.value
        }
    }

    private func adopt(_ index: LocalFolderIndex, root: URL?) {
        if let data = try? JSONEncoder().encode(index) { try? data.write(to: indexURL, options: .atomic) }
        removeUnusedCovers(keeping: index)
        library = LocalMusicLibrary(index: index, root: root, artDirectory: artDirectory, unpackDirectory: unpackDirectory)
        revision += 1
    }

    /// A cover no album uses any more (the album left the folder) is deleted, so the art folder
    /// never outgrows the library.
    private func removeUnusedCovers(keeping index: LocalFolderIndex) {
        let used = Set(index.tracks.compactMap(\.artKey).map { $0 + ".jpg" })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: artDirectory.path(percentEncoded: false))) ?? []
        for name in names where !used.contains(name) {
            try? FileManager.default.removeItem(at: artDirectory.appending(path: name))
        }
    }

    /// Forgets the source and deletes everything kept for it. The music itself is not touched.
    public func remove() async {
        close()
        config = nil
        library = nil
        revision += 1
        await cache.clear()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Playing

    /// The file `videoId` plays from: the original for a folder, the unpacked copy for an archive.
    /// Nil when the id isn't this source's.
    public func playableURL(forVideoId videoId: String) async throws -> URL? {
        guard LocalTrack.isLocalID(videoId), let library, let track = library.track(forID: videoId) else { return nil }
        if library.index.kind == .folder { return library.fileURL(of: track) }
        let archive = try await openArchive()
        return try await cache.file(for: track, in: archive)
    }

    private func openArchive() async throws -> MusicArchive {
        if let archive { return archive }
        guard let url = archiveURL else { throw Failure.unreadable }
        let opened = try await Task.detached(priority: .userInitiated) { try MusicArchive.open(url: url) }.value
        archive = opened
        return opened
    }

    /// Whether `videoId` is one of this source's tracks.
    public func contains(videoId: String) -> Bool { library?.track(forID: videoId) != nil }

    // MARK: Lyrics files

    /// Whether lyrics files can be written beside this source's music: for a folder and a plain TAR.
    public var canSaveLyricsFiles: Bool {
        guard let config else { return false }
        return LocalLyricsWriter.supports(kind: config.kind, archiveName: archiveURL?.lastPathComponent)
    }

    /// Looks up lyrics for the tracks (`ids`, or every track) and writes them beside the music: a
    /// `.lrc` next to each song of a folder, or `.lrc` entries added to the end of a plain TAR. A song
    /// that already has an `.lrc` is left alone and not looked up. Writes in batches, so a stopped or
    /// failed pass keeps what it has done. Throws ``LocalLyricsWriter/Failure`` when the source can't
    /// be written to.
    public func saveLyricsFiles(
        for ids: [String]? = nil,
        lyrics: @escaping DownloadLyricsProvider
    ) async throws -> LocalLyricsWriter.Summary {
        guard lyricsTask == nil, let library, let kind = config?.kind, let root = rootURL else { return .init() }
        guard canSaveLyricsFiles else { throw LocalLyricsWriter.Failure.unsupportedArchive }
        let wanted = ids.map(Set.init)
        let tracks = library.index.tracks.filter { wanted?.contains($0.id) ?? true }
        let task = Task { @MainActor () -> LocalLyricsWriter.Summary in
            var summary = LocalLyricsWriter.Summary()
            var existing: Set<String> = []
            if kind == .archive, case .tar(let tar) = try await self.openArchive() {
                existing = Set(tar.entries.map(\.name))
            }
            let todo = tracks.filter { track in
                let lrc = LocalLyricsWriter.lrcPath(for: track.path)
                let there = kind == .folder
                    ? FileManager.default.fileExists(atPath: root.appending(path: lrc).path(percentEncoded: false))
                    : existing.contains(lrc)
                if there { summary.alreadyThere += 1 }
                return !there
            }
            self.lyricsSave = LyricsSaveProgress(done: 0, total: todo.count)
            var batch: [(path: String, lrc: String)] = []
            @MainActor func flush() async throws {
                guard !batch.isEmpty else { return }
                let files = batch
                batch = []
                let written = try await Task.detached(priority: .utility) { () -> Int in
                    if kind == .folder { return try LocalLyricsWriter.write(files, intoFolder: root) }
                    return try LocalLyricsWriter.write(files, intoTar: root)
                }.value
                summary.saved += written
                if kind == .archive { self.archive = nil }   // the table of contents has grown
            }
            do {
                for (offset, track) in todo.enumerated() {
                    try Task.checkCancellation()
                    if let found = try? await lyrics(library.song(track)), !found.plain.isEmpty {
                        batch.append((path: track.path, lrc: found.plain))
                    } else {
                        summary.noLyrics += 1
                    }
                    self.lyricsSave = LyricsSaveProgress(done: offset + 1, total: todo.count)
                    if batch.count >= 25 { try await flush() }
                }
            } catch {
                // Stopped: what was found so far is still written.
                try? await flush()
                throw error
            }
            try await flush()
            return summary
        }
        lyricsTask = task
        defer {
            lyricsTask = nil
            lyricsSave = nil
        }
        return try await task.value
    }

    /// Stops a running lyrics-file pass; what was already written stays.
    public func cancelLyricsSave() { lyricsTask?.cancel() }

    // MARK: Storage

    /// What the index and covers take on disk (the music itself isn't counted: it is the original).
    public func indexSize() -> Int64 {
        var total: Int64 = 0
        for url in [configURL, indexURL] { total += DownloadStore.fileSize(url) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: artDirectory.path(percentEncoded: false))) ?? []
        for name in names { total += DownloadStore.fileSize(artDirectory.appending(path: name)) }
        return total
    }

    public func cacheUsage() async -> Int64 { await cache.usage() }
    public func clearCache() async { await cache.clear() }

    public var cacheLimit: Int64 { config?.cacheLimit ?? LocalArchiveCache.defaultLimit }

    public func setCacheLimit(_ bytes: Int64) async {
        guard var config else { return }
        config.cacheLimit = bytes
        self.config = config
        save(config)
        await cache.setLimit(bytes)
    }
}
