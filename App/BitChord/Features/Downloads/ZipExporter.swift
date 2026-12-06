import BitChordCore
import Downloads
import Foundation

/// Builds a zip of the downloaded songs for the share sheet (iOS only).
///
/// Songs saved as part of an album or playlist go in a folder of that name; the rest sit at the top.
/// The zip is made by the system (`NSFileCoordinator` with `.forUploading`), which streams it, so a
/// library of many gigabytes is never held in memory. It needs about the library's size in free
/// space for the archive itself — the staged files are hard links where the volume allows.
enum ZipExporter {
    struct Archive: Equatable {
        let url: URL
        let songCount: Int
        let bytes: Int64
    }

    enum Failure: Error, Equatable {
        case nothingToShare
        case couldNotZip
    }

    /// The songs to put in the archive and the folder each belongs in, read off the record.
    @MainActor
    static func entries(from library: DownloadLibrary) -> [ZipStaging.Entry] {
        var folderOf: [String: String] = [:]
        for collection in library.collections.values.sorted(by: { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) {
            for id in collection.videoIds where folderOf[id] == nil { folderOf[id] = collection.title }
        }
        return library.songs(includeImported: false).compactMap { song in
            library.savedFileURL(for: song.videoId).map { ZipStaging.Entry(song: song, file: $0, folder: folderOf[song.videoId]) }
        }
    }

    /// Writes `BitChord Music.zip` under a fresh temp folder and returns it. Runs off the main actor.
    static func makeArchive(_ entries: [ZipStaging.Entry], name: String = "BitChord Music") async throws -> Archive {
        guard !entries.isEmpty else { throw Failure.nothingToShare }
        return try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            clearOldArchives()
            let work = base.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            let staged = work.appending(path: name, directoryHint: .isDirectory)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staged) }
            let placed = try ZipStaging.stage(entries, in: staged)
            guard placed.staged > 0 else { throw Failure.nothingToShare }
            try Task.checkCancellation()

            var coordinationError: NSError?
            var result: Result<URL, Error> = .failure(Failure.couldNotZip)
            let destination = work.appending(path: "\(name).zip", directoryHint: .notDirectory)
            // `.forUploading` hands the closure a zip that exists only until it returns, so it is
            // moved out inside it.
            NSFileCoordinator().coordinate(readingItemAt: staged, options: .forUploading, error: &coordinationError) { zipped in
                do {
                    try fm.moveItem(at: zipped, to: destination)
                    result = .success(destination)
                } catch {
                    result = .failure(error)
                }
            }
            if let coordinationError { throw coordinationError }
            return Archive(url: try result.get(), songCount: placed.staged, bytes: placed.bytes)
        }.value
    }

    /// Where archives are made; emptied before each new one and by ``clearOldArchives()``.
    private static var base: URL {
        FileManager.default.temporaryDirectory.appending(path: "ZipExport", directoryHint: .isDirectory)
    }

    static func clearOldArchives() {
        try? FileManager.default.removeItem(at: base)
    }
}
