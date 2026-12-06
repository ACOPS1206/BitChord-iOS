import Compression
import Foundation

/// A read-only view of a ZIP file: its table of contents, and any one entry written out to disk.
///
/// Made for a library kept as a ZIP (see ``LocalFolderIndex``): only the central directory is read
/// to list what is in it, and an entry is inflated only when something asks for it, streamed in
/// 256 KB pieces, so a multi-gigabyte archive costs a few kilobytes of memory and no disk until a
/// track is played. Handles stored and deflated entries, ZIP64 sizes and offsets, and names marked
/// UTF-8 or not; refuses encrypted entries and other compression methods.
public struct ZipArchive: Sendable {
    public struct Entry: Hashable, Sendable {
        /// The path inside the archive, `/`-separated; a folder ends in `/`.
        public let name: String
        /// 0 stored, 8 deflated.
        public let method: UInt16
        public let compressedSize: UInt64
        public let size: UInt64
        public let headerOffset: UInt64

        public var isDirectory: Bool { name.hasSuffix("/") }
        public var fileName: String { (name as NSString).lastPathComponent }
    }

    public enum Failure: Error, Equatable {
        case notAZip
        case unsupported(String)
        case truncated
        case corrupt
    }

    public let url: URL
    /// Files and folders in the order the archive lists them; names that would climb out of a folder
    /// (`..`, a leading `/`) are left out.
    public let entries: [Entry]

    public init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        entries = try Self.readEntries(handle)
    }

    /// The entry called `name`, if the archive has one.
    public func entry(named name: String) -> Entry? { entries.first { $0.name == name } }

    // MARK: Reading the table of contents

    private static let eocdSignature: UInt32 = 0x0605_4B50
    private static let zip64LocatorSignature: UInt32 = 0x0706_4B50
    private static let zip64EndSignature: UInt32 = 0x0606_4B50
    private static let centralSignature: UInt32 = 0x0201_4B50
    private static let localSignature: UInt32 = 0x0403_4B50

    private static func readEntries(_ handle: FileHandle) throws -> [Entry] {
        let length = try handle.seekToEnd()
        guard length >= 22 else { throw Failure.notAZip }
        // The end-of-central-directory record is the last thing in the file, followed only by a
        // comment of up to 65535 bytes.
        let tailLength = min(length, 22 + 65_535 + 20)
        try handle.seek(toOffset: length - tailLength)
        guard let tail = try handle.read(upToCount: Int(tailLength)), tail.count == Int(tailLength) else { throw Failure.truncated }
        let bytes = [UInt8](tail)
        guard let eocd = (0...(bytes.count - 22)).reversed().first(where: { u32(bytes, $0) == eocdSignature }) else { throw Failure.notAZip }

        var count = UInt64(u16(bytes, eocd + 10))
        var directorySize = UInt64(u32(bytes, eocd + 12))
        var directoryOffset = UInt64(u32(bytes, eocd + 16))
        if count == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF {
            // ZIP64: a locator sits just before the end record and points at the real one.
            guard eocd >= 20, u32(bytes, eocd - 20) == zip64LocatorSignature else { throw Failure.unsupported("ZIP64 locator missing") }
            let recordOffset = u64(bytes, eocd - 20 + 8)
            try handle.seek(toOffset: recordOffset)
            guard let record = try handle.read(upToCount: 56), record.count == 56 else { throw Failure.truncated }
            let r = [UInt8](record)
            guard u32(r, 0) == zip64EndSignature else { throw Failure.corrupt }
            count = u64(r, 32)
            directorySize = u64(r, 40)
            directoryOffset = u64(r, 48)
        }
        if count == 0 { return [] }
        guard directoryOffset + directorySize <= length, directorySize <= 512 * 1024 * 1024 else { throw Failure.corrupt }

        try handle.seek(toOffset: directoryOffset)
        guard let directory = try handle.read(upToCount: Int(directorySize)), directory.count == Int(directorySize) else { throw Failure.truncated }
        let d = [UInt8](directory)

        var entries: [Entry] = []
        var position = 0
        for _ in 0..<count {
            guard position + 46 <= d.count, u32(d, position) == centralSignature else { throw Failure.corrupt }
            let flags = u16(d, position + 8)
            let method = u16(d, position + 10)
            var compressed = UInt64(u32(d, position + 20))
            var size = UInt64(u32(d, position + 24))
            let nameLength = Int(u16(d, position + 28))
            let extraLength = Int(u16(d, position + 30))
            let commentLength = Int(u16(d, position + 32))
            var offset = UInt64(u32(d, position + 42))
            let next = position + 46 + nameLength + extraLength + commentLength
            guard next <= d.count else { throw Failure.corrupt }

            let nameBytes = Data(d[(position + 46)..<(position + 46 + nameLength)])
            if size == 0xFFFF_FFFF || compressed == 0xFFFF_FFFF || offset == 0xFFFF_FFFF {
                var extra = position + 46 + nameLength
                let extraEnd = extra + extraLength
                while extra + 4 <= extraEnd {
                    let id = u16(d, extra), blockLength = Int(u16(d, extra + 2))
                    if id == 0x0001 {
                        var at = extra + 4
                        if size == 0xFFFF_FFFF, at + 8 <= extraEnd { size = u64(d, at); at += 8 }
                        if compressed == 0xFFFF_FFFF, at + 8 <= extraEnd { compressed = u64(d, at); at += 8 }
                        if offset == 0xFFFF_FFFF, at + 8 <= extraEnd { offset = u64(d, at) }
                        break
                    }
                    extra += 4 + blockLength
                }
            }
            position = next
            guard flags & 1 == 0 else { continue }   // encrypted: not listed, so never offered as music
            guard let name = decode(nameBytes, utf8Flagged: flags & 0x800 != 0), isSafe(name) else { continue }
            entries.append(Entry(name: name, method: method, compressedSize: compressed, size: size, headerOffset: offset))
        }
        return entries
    }

    /// UTF-8 where flagged or where the bytes are valid UTF-8 anyway (nearly every modern archiver
    /// writes it); otherwise Latin-1, the nearest thing to the old DOS code page that Foundation has.
    private static func decode(_ bytes: Data, utf8Flagged: Bool) -> String? {
        if let text = String(data: bytes, encoding: .utf8) { return text }
        return utf8Flagged ? nil : String(data: bytes, encoding: .isoLatin1)
    }

    /// A name that stays inside the folder it is unpacked into.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return !name.split(separator: "/", omittingEmptySubsequences: true).contains("..")
    }

    // MARK: Writing one entry out

    /// Writes `entry`'s contents to `destination` (replacing a file there), by way of a `.part`
    /// file that is renamed when it is complete, so a half-written track is never played.
    /// Blocking: call off the main actor.
    public func extract(_ entry: Entry, to destination: URL) throws {
        guard !entry.isDirectory else { throw Failure.corrupt }
        guard entry.method == 0 || entry.method == 8 else { throw Failure.unsupported("compression method \(entry.method)") }
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        try source.seek(toOffset: entry.headerOffset)
        guard let header = try source.read(upToCount: 30), header.count == 30 else { throw Failure.truncated }
        let h = [UInt8](header)
        guard Self.u32(h, 0) == Self.localSignature else { throw Failure.corrupt }
        let dataStart = entry.headerOffset + 30 + UInt64(Self.u16(h, 26)) + UInt64(Self.u16(h, 28))
        try source.seek(toOffset: dataStart)

        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = destination.appendingPathExtension("part")
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path(percentEncoded: false), contents: nil) else { throw Failure.corrupt }
        let sink = try FileHandle(forWritingTo: part)
        do {
            defer { try? sink.close() }
            let written = entry.method == 0 ? try Self.copy(entry, from: source, to: sink) : try Self.inflate(entry, from: source, to: sink)
            guard written == entry.size else { throw Failure.corrupt }
        } catch {
            try? fm.removeItem(at: part)
            throw error
        }
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: part, to: destination)
    }

    private static let chunk = 256 * 1024

    private static func copy(_ entry: Entry, from source: FileHandle, to sink: FileHandle) throws -> UInt64 {
        var remaining = entry.compressedSize
        while remaining > 0 {
            guard let data = try source.read(upToCount: Int(min(remaining, UInt64(chunk)))), !data.isEmpty else { throw Failure.truncated }
            try sink.write(contentsOf: data)
            remaining -= UInt64(data.count)
        }
        return entry.compressedSize
    }

    private static func inflate(_ entry: Entry, from source: FileHandle, to sink: FileHandle) throws -> UInt64 {
        let placeholder = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer {
            placeholder.deallocate()
            output.deallocate()
        }
        var stream = compression_stream(dst_ptr: placeholder, dst_size: 0, src_ptr: UnsafePointer(placeholder), src_size: 0, state: nil)
        // COMPRESSION_ZLIB is raw deflate, which is what a ZIP entry holds (no zlib header).
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw Failure.corrupt }
        defer { compression_stream_destroy(&stream) }

        var remaining = entry.compressedSize
        var total: UInt64 = 0
        var ended = false
        repeat {
            let want = Int(min(remaining, UInt64(chunk)))
            var input = Data()
            if want > 0 {
                guard let data = try source.read(upToCount: want), !data.isEmpty else { throw Failure.truncated }
                input = data
                remaining -= UInt64(data.count)
            }
            let flags: Int32 = remaining == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(placeholder)
                stream.src_size = input.count
                repeat {
                    stream.dst_ptr = output
                    stream.dst_size = chunk
                    let status = compression_stream_process(&stream, flags)
                    guard status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END else { throw Failure.corrupt }
                    let produced = chunk - stream.dst_size
                    if produced > 0 {
                        try sink.write(contentsOf: Data(bytes: output, count: produced))
                        total += UInt64(produced)
                    }
                    if status == COMPRESSION_STATUS_END { ended = true; break }
                } while stream.src_size > 0 || stream.dst_size == 0
            }
        } while !ended && (remaining > 0 || total < entry.size)
        return total
    }

    // MARK: Little-endian fields

    private static func u16(_ b: [UInt8], _ at: Int) -> UInt16 { UInt16(b[at]) | UInt16(b[at + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ at: Int) -> UInt32 { UInt32(u16(b, at)) | UInt32(u16(b, at + 2)) << 16 }
    private static func u64(_ b: [UInt8], _ at: Int) -> UInt64 { UInt64(u32(b, at)) | UInt64(u32(b, at + 4)) << 32 }
}
