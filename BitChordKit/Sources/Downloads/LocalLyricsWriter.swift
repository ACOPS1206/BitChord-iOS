import Foundation

/// Puts lyrics files beside the music of the local source, so they travel with it: a `.lrc` next to
/// each song in a folder, and `.lrc` entries added to the end of a plain TAR. (A ZIP or a gzipped TAR
/// can't be added to without rewriting it, which could lose the archive if it were interrupted, so
/// they are left alone.) An `.lrc` that is already there is never replaced.
public enum LocalLyricsWriter {
    public enum Failure: Error, Equatable {
        /// The source is a ZIP or a gzipped TAR.
        case unsupportedArchive
        /// The folder or file can't be written to (read-only provider, no permission).
        case notWritable
    }

    /// What a pass did, for the screen that asked.
    public struct Summary: Equatable, Sendable {
        public var saved = 0
        public var alreadyThere = 0
        public var noLyrics = 0
        public var total: Int { saved + alreadyThere + noLyrics }
        public init(saved: Int = 0, alreadyThere: Int = 0, noLyrics: Int = 0) {
            self.saved = saved
            self.alreadyThere = alreadyThere
            self.noLyrics = noLyrics
        }
    }

    /// `Artist/Album/01 - Song.flac` → `Artist/Album/01 - Song.lrc`.
    public static func lrcPath(for path: String) -> String {
        (path as NSString).deletingPathExtension + ".lrc"
    }

    /// Whether lyrics files can be written for this kind of source: a folder, or a plain TAR.
    public static func supports(kind: LocalFolderIndex.Kind, archiveName: String?) -> Bool {
        switch kind {
        case .folder: return true
        case .archive:
            let lower = (archiveName ?? "").lowercased()
            return lower.hasSuffix(".tar")
        }
    }

    /// Writes each file next to its song under `root`, skipping one that exists. Returns how many
    /// were written.
    public static func write(_ files: [(path: String, lrc: String)], intoFolder root: URL) throws -> Int {
        var written = 0
        for file in files {
            let destination = root.appending(path: lrcPath(for: file.path))
            guard !FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) else { continue }
            do {
                try Data(file.lrc.utf8).write(to: destination, options: .atomic)
                written += 1
            } catch {
                throw Failure.notWritable
            }
        }
        return written
    }

    /// Adds each file to the end of the plain TAR at `url`. Returns how many were added.
    public static func write(_ files: [(path: String, lrc: String)], intoTar url: URL) throws -> Int {
        do {
            return try TarArchive.append(files.map { (name: lrcPath(for: $0.path), data: Data($0.lrc.utf8)) }, to: url)
        } catch TarArchive.Failure.cannotAppend {
            throw Failure.unsupportedArchive
        } catch {
            throw Failure.notWritable
        }
    }
}
