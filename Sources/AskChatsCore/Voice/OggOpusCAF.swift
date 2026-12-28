import Foundation

/// Rewraps the Opus packets of an Ogg file as a CAF file, which every Mac since 10.13 can decode.
/// The sound is not decoded or encoded again: the same packets, a different container.
public enum OggOpusCAF {
    /// Opus always decodes at 48 kHz, whatever rate the recording had.
    private static let sampleRate = 48_000.0

    public static func looksLikeOggOpus(_ data: Data) -> Bool {
        data.withUnsafeBytes { OggOpusReader.looksLikeOggOpus($0) }
    }

    public static func convert(_ ogg: Data) throws -> Data {
        let stream = try ogg.withUnsafeBytes { try OggOpusReader.read($0) }
        let total = stream.samples.reduce(0, +)
        let priming = min(stream.head.preSkip, total)
        // The last page says where the sound really ends; the rest of the last packet is padding.
        let end = stream.lastGranule.map { Int(clamping: $0) } ?? total
        let valid = max(0, min(end, total) - priming)
        let remainder = total - priming - valid
        let isFixed = Set(stream.samples).count == 1

        var table = ByteWriter()
        table.append(Int64(stream.sizes.count))
        table.append(Int64(valid))
        table.append(Int32(priming))
        table.append(Int32(remainder))
        for (size, samples) in zip(stream.sizes, stream.samples) {
            table.appendVariable(size)
            if !isFixed { table.appendVariable(samples) }
        }

        var description = ByteWriter()
        description.append(sampleRate)
        description.append(fourCC: "opus")
        description.append(UInt32(0))
        description.append(UInt32(0))
        description.append(UInt32(isFixed ? stream.samples[0] : 0))
        description.append(UInt32(stream.head.channels))
        description.append(UInt32(0))

        var layout = ByteWriter()
        layout.append(UInt32(stream.head.channels == 1 ? 100 << 16 | 1 : 101 << 16 | 2))
        layout.append(UInt32(0))
        layout.append(UInt32(0))

        var file = ByteWriter()
        file.append(fourCC: "caff")
        file.append(UInt16(1))
        file.append(UInt16(0))
        file.chunk("desc", description.data)
        file.chunk("chan", layout.data)
        file.chunk("pakt", table.data)
        // Four bytes of edit count come first in the sound chunk.
        file.chunk("data", Data(count: 4) + stream.audio)
        return file.data
    }
}

/// Big-endian writing, as CAF wants it.
private struct ByteWriter {
    var data = Data()

    mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    mutating func append(_ value: Double) { append(value.bitPattern) }

    mutating func append(fourCC: String) { data.append(contentsOf: Array(fourCC.utf8)) }

    /// Seven bits per byte, the high bit set on every byte but the last.
    mutating func appendVariable(_ value: Int) {
        var groups = [UInt8(value & 0x7F)]
        var rest = value >> 7
        while rest > 0 {
            groups.append(UInt8(rest & 0x7F) | 0x80)
            rest >>= 7
        }
        data.append(contentsOf: groups.reversed())
    }

    mutating func chunk(_ type: String, _ body: Data) {
        append(fourCC: type)
        append(Int64(body.count))
        data.append(body)
    }
}
