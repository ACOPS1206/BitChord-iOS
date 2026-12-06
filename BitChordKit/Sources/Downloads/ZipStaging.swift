import BitChordCore
import Foundation

/// Lays saved songs out in a scratch folder, named the way a person would want to find them, so the
/// system can zip the folder for sharing (iOS only).
///
/// The zip itself is the system's job (`NSFileCoordinator` with `.forUploading` writes one for any
/// folder, streaming, with no library to bundle); this is the half that decides what goes in it.
/// Files are hard-linked where the volume allows, so a library of many gigabytes is not copied just
/// to be zipped; where it does not, the file is copied.
public enum ZipStaging {
    /// One saved song and where in the archive it belongs.
    public struct Entry: Sendable {
        public let song: Song
        public let file: URL
        /// A folder of its own inside the archive (an album or playlist), or nil for the top level.
        public let folder: String?
        /// The song's lyrics as LRC, written beside it as `Artist - Title.lrc`; nil for none.
        public let lyrics: String?

        public init(song: Song, file: URL, folder: String? = nil, lyrics: String? = nil) {
            self.song = song
            self.file = file
            self.folder = folder
            self.lyrics = lyrics
        }
    }

    public struct Result: Equatable, Sendable {
        /// Files placed in the folder.
        public var staged: Int
        /// Files that could not be linked or copied (gone, unreadable).
        public var skipped: Int
        /// Bytes placed, from the sizes the files reported.
        public var bytes: Int64
        /// `.lrc` files written beside their songs.
        public var lyricFiles: Int = 0
    }

    /// Places every entry under `root` as `[Folder/]Artist - Title.ext`. Two songs that would share a
    /// name — the same title twice, or names that differ only in case, which a case-insensitive
    /// volume treats as one — get ` (2)`, ` (3)` after the name rather than overwriting each other.
    @discardableResult
    public static func stage(_ entries: [Entry], in root: URL, fileManager fm: FileManager = .default) throws -> Result {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var taken = Set<String>()
        var result = Result(staged: 0, skipped: 0, bytes: 0)
        for entry in entries {
            let folder = entry.folder.map(DownloadStore.sanitise).flatMap { $0.isEmpty ? nil : $0 }
            let directory = folder.map { root.appending(path: $0, directoryHint: .isDirectory) } ?? root
            let ext = entry.file.pathExtension.isEmpty ? "m4a" : entry.file.pathExtension
            let name = uniqueName(DownloadStore.fileName(for: entry.song, extension: ext), folder: folder ?? "", taken: &taken)
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appending(path: name, directoryHint: .notDirectory)
                do {
                    try fm.linkItem(at: entry.file, to: destination)
                } catch {
                    try fm.copyItem(at: entry.file, to: destination)
                }
                result.staged += 1
                if let lyrics = entry.lyrics, !lyrics.isEmpty {
                    let lrc = destination.deletingPathExtension().appendingPathExtension("lrc")
                    if (try? lyrics.write(to: lrc, atomically: true, encoding: .utf8)) != nil { result.lyricFiles += 1 }
                }
                let size = (try? entry.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                result.bytes += Int64(size)
            } catch {
                result.skipped += 1
            }
        }
        return result
    }

    static func uniqueName(_ name: String, folder: String, taken: inout Set<String>) -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = name
        var n = 1
        while !taken.insert("\(folder.lowercased())/\(candidate.lowercased())").inserted {
            n += 1
            candidate = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
        }
        return candidate
    }
}
