import Foundation

/// Where a track of a ZIP or TAR is unpacked to when it is played: one file per track, the least
/// recently played ones removed once the folder is over its limit, so the archive's contents never
/// pile up beside the archive itself. A folder source doesn't use it (its files play in place).
///
/// Kept in Application Support and excluded from backup: everything in it can be unpacked again.
public actor LocalArchiveCache {
    public static let defaultLimit: Int64 = 1 << 30

    private let directory: URL
    public private(set) var limit: Int64
    private var inFlight: [String: Task<URL, Error>] = [:]

    public init(directory: URL, limit: Int64 = LocalArchiveCache.defaultLimit) {
        self.directory = directory
        self.limit = limit
    }

    public func setLimit(_ bytes: Int64) {
        limit = max(bytes, 0)
        trim(keeping: nil)
    }

    /// The unpacked file for `track`, unpacking it first if there isn't one. Concurrent calls for the
    /// same track share one unpack.
    public func file(for track: LocalTrack, in archive: MusicArchive) async throws -> URL {
        let destination = Self.destination(for: track, in: directory)
        if Self.isComplete(destination, size: track.size) {
            touch(destination)
            return destination
        }
        if let running = inFlight[track.id] { return try await running.value }
        let directory = directory
        let task = Task.detached(priority: .userInitiated) { () -> URL in
            var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            try archive.extract(track.path, to: destination)
            return destination
        }
        inFlight[track.id] = task
        defer { inFlight[track.id] = nil }
        let url = try await task.value
        trim(keeping: url)
        return url
    }

    /// What the unpacked files take, in bytes.
    public func usage() -> Int64 {
        files().reduce(0) { $0 + $1.size }
    }

    public func clear() {
        for task in inFlight.values { task.cancel() }
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Internals

    static func destination(for track: LocalTrack, in directory: URL) -> URL {
        let ext = (track.path as NSString).pathExtension.lowercased()
        let name = LocalNaming.hash(track.id) + (ext.isEmpty ? "" : "." + ext)
        return directory.appending(path: name)
    }

    private static func isComplete(_ url: URL, size: Int64) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              let actual = (attributes[.size] as? NSNumber)?.int64Value else { return false }
        return size <= 0 || actual == size
    }

    /// Marks the file as just played, which is what orders them for removal.
    private func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path(percentEncoded: false))
    }

    private struct CachedFile { var url: URL; var size: Int64; var used: Date }

    private func files() -> [CachedFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.filter { $0.pathExtension != "part" }.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return CachedFile(url: url, size: Int64(values.fileSize ?? 0), used: values.contentModificationDate ?? .distantPast)
        }
    }

    /// Removes the least recently played files until the folder fits, never the one just unpacked
    /// (a track bigger than the limit must still play) and never one still being unpacked.
    private func trim(keeping keep: URL?) {
        var all = files().sorted { $0.used < $1.used }
        var total = all.reduce(0) { $0 + $1.size }
        while total > limit, let oldest = all.first {
            all.removeFirst()
            if oldest.url == keep { continue }
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }
}
