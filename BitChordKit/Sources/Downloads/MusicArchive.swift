import Foundation

/// A ZIP or TAR (plain or gzipped) holding music, behind one interface, so the source treats the
/// two alike: list the table of contents, unpack one entry.
public enum MusicArchive: Sendable {
    case zip(ZipArchive)
    case tar(TarArchive)

    public struct Entry: Hashable, Sendable {
        public let name: String
        public let size: UInt64
        public let isDirectory: Bool
        public var fileName: String { (name as NSString).lastPathComponent }
    }

    public enum Failure: Error, Equatable {
        case unsupported
        case missing
    }

    /// File name endings taken as an archive.
    public static let extensions = ["zip", "tar", "tgz", "tar.gz"]

    public static func isArchiveName(_ name: String) -> Bool {
        let lower = name.lowercased()
        return extensions.contains { lower.hasSuffix("." + $0) }
    }

    /// Opens `url` by what is in it rather than by what it is called: a ZIP starts `PK`, a gzip
    /// `1F 8B`, and a plain TAR carries its own header checksum.
    public static func open(url: URL) throws -> MusicArchive {
        let handle = try FileHandle(forReadingFrom: url)
        let magic = (try? handle.read(upToCount: 4)) ?? Data()
        try? handle.close()
        if magic.starts(with: [0x50, 0x4B]) { return .zip(try ZipArchive(url: url)) }
        return .tar(try TarArchive(url: url))
    }

    public var entries: [Entry] {
        switch self {
        case .zip(let archive): archive.entries.map { Entry(name: $0.name, size: $0.size, isDirectory: $0.isDirectory) }
        case .tar(let archive): archive.entries.map { Entry(name: $0.name, size: $0.size, isDirectory: $0.isDirectory) }
        }
    }

    /// Writes the entry called `name` to `destination`. Blocking: call off the main actor.
    public func extract(_ name: String, to destination: URL) throws {
        switch self {
        case .zip(let archive):
            guard let entry = archive.entry(named: name) else { throw Failure.missing }
            try archive.extract(entry, to: destination)
        case .tar(let archive):
            guard let entry = archive.entry(named: name) else { throw Failure.missing }
            try archive.extract(entry, to: destination)
        }
    }
}
