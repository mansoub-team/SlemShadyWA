import Foundation
import zlib

/// Reads a zip file made by strangers. Nothing is written under a name the zip chose.
struct ExportZip: Sendable {
    struct Entry: Sendable {
        var path: String
        var size: Int
        fileprivate var compressedSize: Int
        fileprivate var method: Int
        fileprivate var checksum: UInt32
        fileprivate var headerOffset: Int
    }

    private let data: Data
    /// Files only, in the zip's order.
    let entries: [Entry]

    init(url: URL, limits: ExportLimits) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        self.data = data
        entries = try Self.directory(data, limits: limits)
    }

    /// Reads one entry directly into memory, checking size and CRC32 without touching the disk.
    func readData(_ entry: Entry) throws -> Data {
        let start = try Self.dataStart(data, entry)
        let source = data[start..<start + entry.compressedSize]
        var result = Data()
        result.reserveCapacity(entry.size)
        var checksum = crc32(0, nil, 0)
        func append(_ chunk: Data) throws {
            guard result.count + chunk.count <= entry.size else { throw PhoneExportError.damaged }
            checksum = chunk.withUnsafeBytes { crc32(checksum, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
            result.append(chunk)
        }
        switch entry.method {
        case 0: try Self.chunks(source) { try append($0) }
        case 8: try Self.inflate(source, append)
        default: throw PhoneExportError.damaged
        }
        guard result.count == entry.size, UInt32(truncatingIfNeeded: checksum) == entry.checksum else {
            throw PhoneExportError.damaged
        }
        return result
    }

    /// Writes one entry to a new file, never more than the size the zip declared for it.
    func extract(_ entry: Entry, to destination: URL) throws {
        let start = try Self.dataStart(data, entry)
        let source = data[start..<start + entry.compressedSize]
        guard FileManager.default.createFile(
            atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var written = 0
        var checksum = crc32(0, nil, 0)
        func write(_ chunk: Data) throws {
            written += chunk.count
            guard written <= entry.size else { throw PhoneExportError.damaged }
            checksum = chunk.withUnsafeBytes { crc32(checksum, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
            try output.write(contentsOf: chunk)
        }
        switch entry.method {
        case 0: try Self.chunks(source) { try write($0) }
        case 8: try Self.inflate(source, write)
        default: throw PhoneExportError.damaged
        }
        guard written == entry.size, UInt32(truncatingIfNeeded: checksum) == entry.checksum else {
            throw PhoneExportError.damaged
        }
    }

    private static let chunkSize = 1 << 20

    private static func chunks(_ source: Data, _ body: (Data) throws -> Void) throws {
        var start = source.startIndex
        while start < source.endIndex {
            let end = min(start + chunkSize, source.endIndex)
            try body(source[start..<end])
            start = end
        }
    }

    private static func inflate(_ source: Data, _ body: (Data) throws -> Void) throws {
        var stream = z_stream()
        // A negative window size means raw deflate, as zip files hold it.
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PhoneExportError.damaged
        }
        defer { inflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: chunkSize)
        var status = Z_OK
        try chunks(source) { chunk in
            var input = [UInt8](chunk)
            try input.withUnsafeMutableBufferPointer { input in
                stream.next_in = input.baseAddress
                stream.avail_in = uInt(input.count)
                repeat {
                    guard status != Z_STREAM_END else { return }
                    let produced = try output.withUnsafeMutableBufferPointer { output in
                        stream.next_out = output.baseAddress
                        stream.avail_out = uInt(output.count)
                        status = zlib.inflate(&stream, Z_NO_FLUSH)
                        // `Z_BUF_ERROR` only means more input is needed.
                        guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                            throw PhoneExportError.damaged
                        }
                        return output.count - Int(stream.avail_out)
                    }
                    try body(Data(output[..<produced]))
                } while stream.avail_in > 0 || stream.avail_out == 0
            }
        }
        guard status == Z_STREAM_END else { throw PhoneExportError.damaged }
    }

    // MARK: The list of files

    private static func directory(_ data: Data, limits: ExportLimits) throws -> [Entry] {
        let bytes = ZipBytes(data: data)
        let end = try bytes.endRecord()
        var count = try bytes.number(end + 10, 2)
        var offset = try bytes.number(end + 16, 4)
        if count == 0xFFFF || offset == 0xFFFF_FFFF, end >= 20, try bytes.number(end - 20, 4) == 0x0706_4b50 {
            let large = try bytes.number(end - 12, 8)
            guard try bytes.number(large, 4) == 0x0606_4b50 else { throw PhoneExportError.damaged }
            count = try bytes.number(large + 32, 8)
            offset = try bytes.number(large + 48, 8)
        }
        guard count <= limits.files else { throw PhoneExportError.tooLarge }

        var entries: [Entry] = []
        var total = 0
        for _ in 0..<count {
            guard try bytes.number(offset, 4) == 0x0201_4b50 else { throw PhoneExportError.damaged }
            let host = try bytes.number(offset + 5, 1)
            let flags = try bytes.number(offset + 8, 2)
            let nameLength = try bytes.number(offset + 28, 2)
            let extraLength = try bytes.number(offset + 30, 2)
            let commentLength = try bytes.number(offset + 32, 2)
            let attributes = try bytes.number(offset + 38, 4)
            let raw = try bytes.slice(offset + 46, nameLength)
            var size = try bytes.number(offset + 24, 4)
            var compressed = try bytes.number(offset + 20, 4)
            var header = try bytes.number(offset + 42, 4)
            try bytes.large(extraAt: offset + 46 + nameLength, length: extraLength,
                            size: &size, compressed: &compressed, header: &header)
            // iPhone writes UTF-8 names without saying so.
            guard let path = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) else {
                throw PhoneExportError.damaged
            }
            try check(path, host: host, mode: attributes >> 16)
            let method = try bytes.number(offset + 10, 2)
            let checksum = UInt32(truncatingIfNeeded: try bytes.number(offset + 16, 4))
            offset += 46 + nameLength + extraLength + commentLength
            if path.hasSuffix("/") { continue }
            guard flags & 1 == 0 else { throw PhoneExportError.damaged }
            guard size >= 0, size <= limits.bytes - total else { throw PhoneExportError.tooLarge }
            total += size
            entries.append(Entry(
                path: path, size: size, compressedSize: compressed, method: method, checksum: checksum,
                headerOffset: header))
        }
        return entries
    }

    /// Refuses paths that leave the folder, and anything that is not a plain file or folder.
    private static func check(_ path: String, host: Int, mode: Int) throws {
        let parts = path.unicodeScalars.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
        let leaves = path.unicodeScalars.first == "/" || path.unicodeScalars.first == "\\"
            || path.unicodeScalars.contains("\0") || parts.contains { String($0) == ".." }
        // Hosts 3 (Unix) and 19 (macOS) store the file type.
        let type = mode & 0o170000
        let isLink = (host == 3 || host == 19) && type != 0 && type != 0o100000 && type != 0o040000
        guard !leaves, !isLink else { throw PhoneExportError.unsafeArchive }
    }

    private static func dataStart(_ data: Data, _ entry: Entry) throws -> Int {
        let bytes = ZipBytes(data: data)
        let offset = entry.headerOffset
        guard try bytes.number(offset, 4) == 0x0403_4b50 else { throw PhoneExportError.damaged }
        let start = offset + 30 + (try bytes.number(offset + 26, 2)) + (try bytes.number(offset + 28, 2))
        guard entry.compressedSize >= 0, start <= data.count, entry.compressedSize <= data.count - start else {
            throw PhoneExportError.damaged
        }
        return start
    }
}

/// Bounds-checked little-endian reads.
private struct ZipBytes {
    let data: Data

    func slice(_ offset: Int, _ length: Int) throws -> Data {
        guard offset >= 0, length >= 0, offset <= data.count, length <= data.count - offset else {
            throw PhoneExportError.damaged
        }
        let start = data.startIndex + offset
        return data[start..<start + length]
    }

    func number(_ offset: Int, _ length: Int) throws -> Int {
        let value = try slice(offset, length).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard let number = Int(exactly: value) else { throw PhoneExportError.damaged }
        return number
    }

    /// The record at the very end, before an optional comment.
    func endRecord() throws -> Int {
        var offset = data.count - 22
        while offset >= 0, offset >= data.count - 22 - 0xFFFF {
            if try number(offset, 4) == 0x0605_4b50 { return offset }
            offset -= 1
        }
        throw PhoneExportError.damaged
    }

    /// Sizes and offsets too big for 32 bits are kept in an extra field, in this order.
    func large(extraAt start: Int, length: Int, size: inout Int, compressed: inout Int, header: inout Int) throws {
        var offset = start
        while offset + 4 <= start + length {
            let id = try number(offset, 2), count = try number(offset + 2, 2)
            if id == 1 {
                var next = offset + 4
                for value in [\Sizes.size, \Sizes.compressed, \Sizes.header] {
                    var sizes = Sizes(size: size, compressed: compressed, header: header)
                    guard sizes[keyPath: value] == 0xFFFF_FFFF else { continue }
                    sizes[keyPath: value] = try number(next, 8)
                    (size, compressed, header) = (sizes.size, sizes.compressed, sizes.header)
                    next += 8
                }
                return
            }
            offset += 4 + count
        }
    }

    private struct Sizes {
        var size, compressed, header: Int
    }
}
