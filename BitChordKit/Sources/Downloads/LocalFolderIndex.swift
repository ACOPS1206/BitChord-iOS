import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// A music folder (or a ZIP of one) kept as a source: what is remembered about it is a small
// index of tags and one small cover per album. The audio is never copied; it is read from where it
// lives, and a track inside a ZIP or TAR is unpacked only when it is played (see LocalArchiveCache).

/// One track found in the folder or archive.
public struct LocalTrack: Codable, Hashable, Sendable, Identifiable {
    /// `local:` and a hash of ``path``: stable across launches, and the same whether the track came
    /// from a folder or an archive.
    public var id: String
    /// Relative to the folder, or the entry's name inside the archive.
    public var path: String
    public var title: String
    public var artist: String
    public var albumArtist: String
    public var album: String
    public var trackNumber: Int?
    public var discNumber: Int?
    public var durationMs: Int64
    public var size: Int64
    /// Seconds since 1970; with ``size`` it says whether a rescan needs to read the file again.
    public var modified: Int64
    /// The cover's file name in the index's art folder, shared by every track of an album.
    public var artKey: String?

    public init(id: String, path: String, title: String, artist: String, albumArtist: String, album: String,
                trackNumber: Int? = nil, discNumber: Int? = nil, durationMs: Int64 = 0, size: Int64 = 0,
                modified: Int64 = 0, artKey: String? = nil) {
        self.id = id
        self.path = path
        self.title = title
        self.artist = artist
        self.albumArtist = albumArtist
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.durationMs = durationMs
        self.size = size
        self.modified = modified
        self.artKey = artKey
    }

    public static let idPrefix = "local:file:"
    public static func isLocalID(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// The id a track at `path` is filed under.
    public static func id(forPath path: String) -> String { idPrefix + LocalNaming.hash(path) }
}

public struct LocalFolderIndex: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case folder, archive }

    public static let currentVersion = 1
    public var version = Self.currentVersion
    public var kind: Kind
    /// What the folder or archive is called.
    public var name: String
    public var tracks: [LocalTrack]
    /// Seconds since 1970.
    public var scannedAt: Int64

    public init(kind: Kind, name: String, tracks: [LocalTrack] = [], scannedAt: Int64 = 0) {
        self.kind = kind
        self.name = name
        self.tracks = tracks
        self.scannedAt = scannedAt
    }
}

public enum LocalNaming {
    /// A short stable hash for ids and file names.
    public static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// `Artist/Album/03 - Title.mp3` and its relatives read as artist, album, number and title. The
    /// folder is the only source for an archive (its tags are not read, so nothing is unpacked to index),
    /// and the fallback for a file whose tags are empty.
    public struct Guess: Equatable, Sendable {
        public var title: String
        public var artist: String?
        public var album: String?
        public var trackNumber: Int?
        public var discNumber: Int?
    }

    public static func guess(path: String) -> Guess {
        let parts = path.split(separator: "/").map(String.init)
        let file = parts.last ?? path
        var stem = (file as NSString).deletingPathExtension
        var track: Int?
        var disc: Int?
        // "1-03 Title", "2.05 - Title", "03. Title", "03 - Title", "03_Title", "03 Title"
        if let match = stem.range(of: #"^(?:(\d{1,2})[-.])?(\d{1,3})(?:\s*[-._]\s*|\s+)"#, options: .regularExpression) {
            let numbers = stem[match].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if numbers.count >= 2 { disc = numbers[0]; track = numbers[1] } else { track = numbers.first }
            let rest = String(stem[match.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { stem = rest }
        }
        var artist: String?
        var album: String?
        let folders = Array(parts.dropLast())
        if folders.count >= 2 {
            artist = folders[folders.count - 2]
            album = folders[folders.count - 1]
        } else if folders.count == 1 {
            album = folders[0]
        }
        // "Artist - Title" in the file name when there is no artist folder.
        if artist == nil, let dash = stem.range(of: " - ") {
            artist = String(stem[..<dash.lowerBound])
            stem = String(stem[dash.upperBound...])
        }
        return Guess(title: stem.isEmpty ? file : stem, artist: artist, album: album, trackNumber: track, discNumber: disc)
    }
}

/// Reads a folder into a ``LocalFolderIndex``.
public enum LocalFolderScanner {
    /// What a scan did, for the screen that asked.
    public struct Progress: Sendable { public var found: Int; public var read: Int }

    /// Walks `root` and returns its index. A file unchanged since `previous` (same path, size and
    /// date) keeps its entry without being opened again, so a rescan of a big library is the walk
    /// and nothing more. Covers go to `artDirectory`, one small JPEG per album.
    public static func scan(
        folder root: URL,
        name: String,
        previous: LocalFolderIndex?,
        artDirectory: URL,
        progress: (@Sendable (Progress) -> Void)? = nil
    ) async -> LocalFolderIndex {
        let known = Dictionary((previous?.tracks ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let files = audioFiles(in: root)
        var tracks: [LocalTrack] = []
        var read = 0
        try? FileManager.default.createDirectory(at: artDirectory, withIntermediateDirectories: true)
        var coverFor: [String: String?] = [:]   // album key → cover key, so an album's cover is made once
        for file in files {
            if Task.isCancelled { break }
            let path = relativePath(of: file.url, in: root)
            if let old = known[path], old.size == file.size, old.modified == file.modified,
               old.artKey.map({ FileManager.default.fileExists(atPath: artDirectory.appending(path: $0 + ".jpg").path(percentEncoded: false)) }) ?? true {
                tracks.append(old)
                if let key = old.artKey { coverFor[albumKey(old.albumArtist, old.album)] = key }
                continue
            }
            let tags = await EmbeddedTags.read(from: file.url)
            guard tags.isPlayable else { continue }
            let durationMs = Int64((tags.durationSeconds ?? 0) * 1_000)
            guard LocalMediaFilter.isEligibleLocalMusic(durationMs: durationMs, displayName: file.url.lastPathComponent, path: path) else { continue }
            let guess = LocalNaming.guess(path: path)
            let artist = nonBlank(tags.artist) ?? guess.artist ?? "Unknown Artist"
            let albumArtist = guess.artist ?? artist
            let album = nonBlank(tags.album) ?? guess.album ?? "Unknown Album"
            let albumID = albumKey(albumArtist, album)
            var artKey = coverFor[albumID] ?? nil
            if artKey == nil, coverFor[albumID] == nil {
                artKey = LocalCovers.write(tags.artwork ?? folderCover(near: file.url), key: albumID, to: artDirectory)
                coverFor[albumID] = .some(artKey)
            }
            tracks.append(LocalTrack(
                id: LocalTrack.id(forPath: path), path: path,
                title: nonBlank(tags.title) ?? guess.title, artist: artist, albumArtist: albumArtist, album: album,
                trackNumber: guess.trackNumber, discNumber: guess.discNumber,
                durationMs: durationMs, size: file.size, modified: file.modified, artKey: artKey
            ))
            read += 1
            progress?(Progress(found: files.count, read: read))
        }
        return LocalFolderIndex(kind: .folder, name: name, tracks: tracks, scannedAt: Int64(Date().timeIntervalSince1970))
    }

    /// The index of an archive's table of contents alone: nothing is unpacked, so tags are not read
    /// and every field comes from the paths (`Artist/Album/01 - Title.mp3`). A cover file in an
    /// album's folder (`cover.jpg`, `folder.jpg`, `front.jpg`…) is the one thing unpacked, and is small.
    public static func scan(
        archive: MusicArchive,
        name: String,
        artDirectory: URL
    ) -> LocalFolderIndex {
        try? FileManager.default.createDirectory(at: artDirectory, withIntermediateDirectories: true)
        let scratch = FileManager.default.temporaryDirectory.appending(path: "cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let covers = Dictionary(archive.entries.filter { !$0.isDirectory && isCoverFile($0.fileName) }
            .map { (($0.name as NSString).deletingLastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        var coverFor: [String: String?] = [:]
        var tracks: [LocalTrack] = []
        for entry in archive.entries where !entry.isDirectory && isMusicFile(entry.name) {
            let guess = LocalNaming.guess(path: entry.name)
            let artist = guess.artist ?? "Unknown Artist"
            let album = guess.album ?? "Unknown Album"
            let albumID = albumKey(artist, album)
            if coverFor[albumID] == nil {
                var key: String?
                if let cover = covers[(entry.name as NSString).deletingLastPathComponent] {
                    let file = scratch.appending(path: cover.fileName)
                    if (try? archive.extract(cover.name, to: file)) != nil, let data = try? Data(contentsOf: file) {
                        key = LocalCovers.write(data, key: albumID, to: artDirectory)
                    }
                }
                coverFor[albumID] = .some(key)
            }
            tracks.append(LocalTrack(
                id: LocalTrack.id(forPath: entry.name), path: entry.name, title: guess.title, artist: artist,
                albumArtist: artist, album: album, trackNumber: guess.trackNumber, discNumber: guess.discNumber,
                size: Int64(entry.size), artKey: coverFor[albumID] ?? nil
            ))
        }
        return LocalFolderIndex(kind: .archive, name: name, tracks: tracks, scannedAt: Int64(Date().timeIntervalSince1970))
    }

    // MARK: Helpers

    struct FoundFile { var url: URL; var size: Int64; var modified: Int64 }

    static func audioFiles(in root: URL) -> [FoundFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [FoundFile] = []
        for case let url as URL in walker where isMusicFile(url.lastPathComponent) {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            found.append(FoundFile(url: url, size: Int64(values.fileSize ?? 0),
                                   modified: Int64(values.contentModificationDate?.timeIntervalSince1970 ?? 0)))
        }
        return found.sorted { $0.url.path(percentEncoded: false) < $1.url.path(percentEncoded: false) }
    }

    static func isMusicFile(_ name: String) -> Bool {
        guard !name.hasPrefix("._"), !name.hasPrefix("."), !name.hasPrefix("__MACOSX/"), !name.contains("/__MACOSX/") else { return false }
        return LocalMediaFilter.playableExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func isCoverFile(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard !lower.hasPrefix("._"), ["jpg", "jpeg", "png"].contains((lower as NSString).pathExtension) else { return false }
        return ["cover", "folder", "front", "album", "albumart", "artwork"].contains((lower as NSString).deletingPathExtension)
    }

    static func relativePath(of url: URL, in root: URL) -> String {
        let base = root.standardizedFileURL.path(percentEncoded: false)
        let full = url.standardizedFileURL.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : url.lastPathComponent
    }

    static func albumKey(_ artist: String, _ album: String) -> String { LocalNaming.hash(artist.lowercased() + "\u{1}" + album.lowercased()) }

    private static func nonBlank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A cover file beside the track, for a folder whose files carry no picture of their own.
    private static func folderCover(near file: URL) -> Data? {
        let folder = file.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)),
              let cover = names.first(where: isCoverFile) else { return nil }
        return try? Data(contentsOf: folder.appending(path: cover))
    }
}

/// The one small cover kept per album.
public enum LocalCovers {
    /// Long side of the stored cover: enough for a grid card or a header, a few tens of kilobytes.
    public static let maxSide = 480

    /// Writes `data` as a JPEG of at most ``maxSide`` and returns the name it was kept under (the
    /// key; the file is `<key>.jpg`), or nil when there is no usable picture.
    @discardableResult
    public static func write(_ data: Data?, key: String, to directory: URL) -> String? {
        guard let data, let jpeg = thumbnailJPEG(from: data) else { return nil }
        do {
            try jpeg.write(to: directory.appending(path: key + ".jpg"), options: .atomic)
            return key
        } catch {
            return nil
        }
    }

    static func thumbnailJPEG(from data: Data, maxSide: Int = maxSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
