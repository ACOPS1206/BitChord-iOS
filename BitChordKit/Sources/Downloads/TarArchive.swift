import Compression
import Foundation

/// A read-only view of a TAR file, plain or gzipped (`.tar`, `.tar.gz`, `.tgz`).
///
/// A plain TAR is read in place: each entry's header says where its bytes are, so listing the
/// archive reads one 512-byte header per entry and unpacking a track reads only that track. A
/// gzipped one cannot be entered in the middle, so listing it inflates the whole file once (streamed,
/// nothing kept) and unpacking a track inflates up to it again: fine for an album, slow for a library
/// of many gigabytes, which is better kept as a plain TAR or a ZIP.
///
/// Handles ustar, GNU long names and PAX headers (the long and non-ASCII names).
public struct TarArchive: Sendable {
    public struct Entry: Hashable, Sendable {
        public let name: String
        public let size: UInt64
        /// Where the entry's bytes start, counted in the (inflated) TAR stream.
        let dataOffset: UInt64
        public let isDirectory: Bool
        public var fileName: String { (name as NSString).lastPathComponent }
    }

    public enum Failure: Error, Equatable {
        case notATar
        case truncated
        case corrupt
        /// A gzipped TAR can't be added to in place.
        case cannotAppend
    }

    public let url: URL
    public let isGzipped: Bool
    public let entries: [Entry]
    /// Where the end-of-archive marker starts (or the end of the data, if there is none): the place
    /// new entries go.
    let endOffset: UInt64

    public init(url: URL) throws {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let magic = try handle.read(upToCount: 2) ?? Data()
        try handle.seek(toOffset: 0)
        let gzipped = magic.count == 2 && magic[0] == 0x1F && magic[1] == 0x8B
        isGzipped = gzipped
        var source = try Self.makeSource(gzipped: gzipped, handle: handle)
        let listed = try Self.list(&source)
        entries = listed.0
        endOffset = listed.1
    }

    public func entry(named name: String) -> Entry? { entries.first { $0.name == name } }

    private static func makeSource(gzipped: Bool, handle: FileHandle) throws -> TarSource {
        if gzipped { return try GzipSource(handle: handle) }
        return FileSource(handle: handle)
    }

    // MARK: Listing

    private static func list(_ source: inout TarSource) throws -> ([Entry], UInt64) {
        var entries: [Entry] = []
        var position: UInt64 = 0
        var longName: String?
        var pax: [String: String] = [:]
        var sawHeader = false
        while true {
            let block = try source.read(512)
            if block.count == 0 { break }
            guard block.count == 512 else { throw Failure.truncated }
            position += 512
            if block.allSatisfy({ $0 == 0 }) { position -= 512; break }   // the end-of-archive marker
            let h = [UInt8](block)
            guard checksumMatches(h) else { throw sawHeader ? Failure.corrupt : Failure.notATar }
            sawHeader = true

            var size = parseNumber(h, 124, 12)
            let type = h[156]
            let padded = (size + 511) / 512 * 512
            switch type {
            case UInt8(ascii: "L"):   // GNU long name: the data is the next entry's name
                let data = try source.read(Int(min(size, 1 << 20)))
                try source.skip(padded - UInt64(data.count))
                position += padded
                longName = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
                continue
            case UInt8(ascii: "x"):   // PAX: key=value records for the next entry
                let data = try source.read(Int(min(size, 1 << 20)))
                try source.skip(padded - UInt64(data.count))
                position += padded
                pax = parsePax(data)
                continue
            case UInt8(ascii: "g"), UInt8(ascii: "K"):   // global PAX, GNU long link: nothing we use
                try source.skip(padded)
                position += padded
                continue
            default:
                break
            }
            if let override = pax["size"], let value = UInt64(override) { size = value }
            var name = longName ?? pax["path"] ?? headerName(h)
            longName = nil
            pax = [:]
            let isDirectory = type == UInt8(ascii: "5") || name.hasSuffix("/")
            let isFile = type == 0 || type == UInt8(ascii: "0") || type == UInt8(ascii: "7")
            if isDirectory && !name.hasSuffix("/") { name += "/" }
            let dataPadded = (size + 511) / 512 * 512
            if (isFile || isDirectory), isSafe(name) {
                entries.append(Entry(name: name, size: isDirectory ? 0 : size, dataOffset: position, isDirectory: isDirectory))
            }
            try source.skip(isDirectory ? 0 : dataPadded)
            position += isDirectory ? 0 : dataPadded
        }
        guard sawHeader else { throw Failure.notATar }
        return (entries, position)
    }

    static func isSafe(_ name: String) -> Bool { ZipArchive.isSafe(name) }

    private static func headerName(_ h: [UInt8]) -> String {
        let name = String(decoding: h[0..<100].prefix { $0 != 0 }, as: UTF8.self)
        // ustar keeps the front of a long path in a prefix field.
        guard h[257..<262].elementsEqual("ustar".utf8) else { return name }
        let prefix = String(decoding: h[345..<500].prefix { $0 != 0 }, as: UTF8.self)
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    /// Octal text, or base-256 when the top bit of the first byte is set (sizes over 8 GiB).
    private static func parseNumber(_ h: [UInt8], _ at: Int, _ length: Int) -> UInt64 {
        if h[at] & 0x80 != 0 {
            var value: UInt64 = UInt64(h[at] & 0x7F)
            for byte in h[(at + 1)..<(at + length)] { value = value << 8 | UInt64(byte) }
            return value
        }
        var value: UInt64 = 0
        var started = false
        for byte in h[at..<(at + length)] {
            if byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "7") {
                value = value << 3 | UInt64(byte - UInt8(ascii: "0"))
                started = true
            } else if started || (byte != 0 && byte != UInt8(ascii: " ")) {
                break
            }
        }
        return value
    }

    /// The header's checksum is the sum of its bytes with the checksum field read as spaces.
    private static func checksumMatches(_ h: [UInt8]) -> Bool {
        var sum: UInt64 = 0
        for (index, byte) in h.enumerated() { sum += (148..<156).contains(index) ? 32 : UInt64(byte) }
        return sum == parseNumber(h, 148, 8)
    }

    /// `<length> <key>=<value>\n` records.
    private static func parsePax(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        var rest = data[...]
        while let space = rest.firstIndex(of: UInt8(ascii: " ")) {
            guard let length = Int(String(decoding: rest[rest.startIndex..<space], as: UTF8.self)), length > 0,
                  rest.startIndex + length <= rest.endIndex else { break }
            let record = rest[(space + 1)..<(rest.startIndex + length - 1)]   // without the trailing newline
            if let equals = record.firstIndex(of: UInt8(ascii: "=")) {
                result[String(decoding: record[record.startIndex..<equals], as: UTF8.self)] = String(decoding: record[(equals + 1)...], as: UTF8.self)
            }
            rest = rest[(rest.startIndex + length)...]
        }
        return result
    }

    // MARK: Writing one entry out

    /// Writes `entry`'s bytes to `destination` (replacing a file there), by way of a `.part` file.
    /// Blocking: call off the main actor.
    public func extract(_ entry: Entry, to destination: URL) throws {
        guard !entry.isDirectory else { throw Failure.corrupt }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var source = try Self.makeSource(gzipped: isGzipped, handle: handle)
        try source.skip(entry.dataOffset)

        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = destination.appendingPathExtension("part")
        try? fm.removeItem(at: part)
        guard fm.createFile(atPath: part.path(percentEncoded: false), contents: nil) else { throw Failure.corrupt }
        let sink = try FileHandle(forWritingTo: part)
        do {
            defer { try? sink.close() }
            var remaining = entry.size
            while remaining > 0 {
                let data = try source.read(Int(min(remaining, 256 * 1024)))
                guard !data.isEmpty else { throw Failure.truncated }
                try sink.write(contentsOf: data)
                remaining -= UInt64(data.count)
            }
        } catch {
            try? fm.removeItem(at: part)
            throw error
        }
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: part, to: destination)
    }
}

// MARK: - Byte sources

/// A forward-only reader of the TAR stream.
private protocol TarSource {
    /// Up to `count` bytes; fewer only at the end of the stream.
    mutating func read(_ count: Int) throws -> Data
    mutating func skip(_ count: UInt64) throws
}

/// The file itself: skipping is a seek.
private struct FileSource: TarSource {
    let handle: FileHandle

    mutating func read(_ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        return try handle.read(upToCount: count) ?? Data()
    }

    mutating func skip(_ count: UInt64) throws {
        guard count > 0 else { return }
        try handle.seek(toOffset: try handle.offset() + count)
    }
}

/// The inflated bytes of a `.gz`, produced as they are asked for.
private final class GzipSource: TarSource {
    private let handle: FileHandle
    private var stream: compression_stream
    private let placeholder: UnsafeMutablePointer<UInt8>
    private let output: UnsafeMutablePointer<UInt8>
    private var pending = Data()
    private var ended = false
    private static let chunk = 64 * 1024

    init(handle: FileHandle) throws {
        self.handle = handle
        let placeholder = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        self.placeholder = placeholder
        output = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunk)
        stream = compression_stream(dst_ptr: placeholder, dst_size: 0, src_ptr: UnsafePointer(placeholder), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            // `deinit` still runs here and releases the buffers; destroying a stream that never
            // started is harmless.
            throw TarArchive.Failure.corrupt
        }
        try skipHeader()
    }

    deinit {
        compression_stream_destroy(&stream)
        placeholder.deallocate()
        output.deallocate()
    }

    /// The gzip header (RFC 1952), up to where the deflate data starts.
    private func skipHeader() throws {
        guard let fixed = try handle.read(upToCount: 10), fixed.count == 10, fixed[0] == 0x1F, fixed[1] == 0x8B, fixed[2] == 8 else {
            throw TarArchive.Failure.notATar
        }
        let flags = fixed[3]
        if flags & 4 != 0 {
            guard let length = try handle.read(upToCount: 2), length.count == 2 else { throw TarArchive.Failure.truncated }
            let extra = UInt64(length[0]) | UInt64(length[1]) << 8
            try handle.seek(toOffset: try handle.offset() + extra)
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {   // a zero-terminated name, then a comment
            while let byte = try handle.read(upToCount: 1), byte.count == 1, byte[0] != 0 {}
        }
        if flags & 2 != 0 { try handle.seek(toOffset: try handle.offset() + 2) }
    }

    /// Inflates one more piece of the file into ``pending``; false at the end.
    private func refill() throws -> Bool {
        if ended { return false }
        guard let input = try handle.read(upToCount: Self.chunk), !input.isEmpty else {
            ended = true
            return false
        }
        // The last bytes of the file are the gzip trailer, which the deflate stream's own end marker
        // is reached before: END comes first and the rest is ignored.
        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(placeholder)
            stream.src_size = input.count
            repeat {
                stream.dst_ptr = output
                stream.dst_size = Self.chunk
                let status = compression_stream_process(&stream, 0)
                guard status == COMPRESSION_STATUS_OK || status == COMPRESSION_STATUS_END else { throw TarArchive.Failure.corrupt }
                let produced = Self.chunk - stream.dst_size
                if produced > 0 { pending.append(output, count: produced) }
                if status == COMPRESSION_STATUS_END { ended = true; break }
            } while stream.src_size > 0 || stream.dst_size == 0
        }
        return true
    }

    func read(_ count: Int) throws -> Data {
        while pending.count < count, try refill() {}
        let taken = pending.prefix(count)
        pending = Data(pending.dropFirst(taken.count))
        return Data(taken)
    }

    func skip(_ count: UInt64) throws {
        var remaining = count
        while remaining > 0 {
            let data = try read(Int(min(remaining, UInt64(Self.chunk))))
            if data.isEmpty { throw TarArchive.Failure.truncated }
            remaining -= UInt64(data.count)
        }
    }
}

// MARK: - Adding files

extension TarArchive {
    /// Adds `files` (a name inside the archive and its bytes) to the end of the plain TAR at `url`,
    /// skipping a name the archive already has, and returns how many were added. Everything is built
    /// first and written in one go over the old end-of-archive marker, then the marker is written
    /// again, so the archive holds either the old content or the old content and all the new files
    /// (barring the device losing power mid-write). Refuses a gzipped TAR. Blocking.
    @discardableResult
    public static func append(_ files: [(name: String, data: Data)], to url: URL) throws -> Int {
        let archive = try TarArchive(url: url)
        guard !archive.isGzipped else { throw Failure.cannotAppend }
        let existing = Set(archive.entries.map(\.name))
        var block = Data()
        var added = 0
        var seen = Set<String>()
        for file in files where !existing.contains(file.name) && isSafe(file.name) && seen.insert(file.name).inserted {
            block.append(entry(name: file.name, data: file.data))
            added += 1
        }
        guard added > 0 else { return 0 }
        block.append(Data(count: 1024))
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: archive.endOffset)
        try handle.write(contentsOf: block)
        // The old marker (and any blocking padding after it) is past the new end.
        try handle.truncate(atOffset: archive.endOffset + UInt64(block.count))
        try handle.synchronize()
        return added
    }

    /// One file's header(s) and padded data. A long or non-ASCII name goes in a PAX header, which
    /// every TAR reader (this one, GNU tar, bsdtar) understands.
    static func entry(name: String, data: Data, modified: Date = Date()) -> Data {
        var out = Data()
        let bytes = Array(name.utf8)
        let plain = bytes.count <= 100 && bytes.allSatisfy { $0 < 0x80 }
        let mtime = Int(modified.timeIntervalSince1970)
        if !plain {
            var record = " path=\(name)\n"
            var length = record.utf8.count + 1
            while "\(length)".utf8.count + record.utf8.count != length { length = "\(length)".utf8.count + record.utf8.count }
            record = "\(length)" + record
            let payload = Data(record.utf8)
            out.append(header(name: "PaxHeader/entry", size: payload.count, mtime: mtime, type: UInt8(ascii: "x")))
            out.append(payload)
            out.append(Data(count: (512 - payload.count % 512) % 512))
        }
        let shortName = plain ? name : "entry" + ((name as NSString).pathExtension.isEmpty ? "" : "." + (name as NSString).pathExtension.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
        out.append(header(name: shortName, size: data.count, mtime: mtime, type: UInt8(ascii: "0")))
        out.append(data)
        out.append(Data(count: (512 - data.count % 512) % 512))
        return out
    }

    private static func header(name: String, size: Int, mtime: Int, type: UInt8) -> Data {
        var h = [UInt8](repeating: 0, count: 512)
        func put(_ text: String, at offset: Int, max: Int) {
            for (index, byte) in text.utf8.prefix(max).enumerated() { h[offset + index] = byte }
        }
        func octal(_ value: Int, width: Int) -> String {
            let digits = String(value, radix: 8)
            return String(repeating: "0", count: max(width - 1 - digits.count, 0)) + digits
        }
        put(name, at: 0, max: 100)
        put(octal(0o644, width: 8), at: 100, max: 7)
        put(octal(0, width: 8), at: 108, max: 7)
        put(octal(0, width: 8), at: 116, max: 7)
        put(octal(size, width: 12), at: 124, max: 11)
        put(octal(mtime, width: 12), at: 136, max: 11)
        for index in 148..<156 { h[index] = 32 }
        h[156] = type
        put("ustar", at: 257, max: 5)
        put("00", at: 263, max: 2)
        let sum = h.reduce(0) { $0 + Int($1) }
        put(octal(sum, width: 7), at: 148, max: 6)
        h[154] = 0
        h[155] = 32
        return Data(h)
    }
}
