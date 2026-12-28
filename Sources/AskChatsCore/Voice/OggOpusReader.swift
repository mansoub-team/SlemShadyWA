import Foundation

/// Reads the packets out of an Ogg Opus file. The file comes from a stranger, so every length is checked
/// before it is used, every loop moves forward by at least one page, and a cut-off file gives what is whole.
enum OggOpusReader {
    /// Far above any real recording (more than eleven hours of 20 ms packets).
    static let maxPackets = 2_000_000

    private static let pageHeaderSize = 27
    private static let magic = Array("OggS".utf8)

    static func looksLikeOggOpus(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard bytes.count >= pageHeaderSize + 1 + 8, bytes.prefix(4).elementsEqual(magic),
              bytes[5] & 0x02 != 0 else { return false }
        let first = pageHeaderSize + Int(bytes[26])
        return first + 8 <= bytes.count && bytes[first..<first + 8].elementsEqual(Array("OpusHead".utf8))
    }

    static func read(_ bytes: UnsafeRawBufferPointer) throws -> OpusStream {
        guard looksLikeOggOpus(bytes) else { throw VoiceFileError.notOpus }
        var stream: OpusStream?
        var serial: UInt32?
        var packetNumber = 0
        var partial = [UInt8]()
        var position = 0

        pages: while position + pageHeaderSize <= bytes.count {
            guard bytes[position..<position + 4].elementsEqual(magic), bytes[position + 4] == 0 else { break }
            let flags = bytes[position + 5]
            let pageSerial = bytes.loadUnaligned(fromByteOffset: position + 14, as: UInt32.self).littleEndian
            let segmentCount = Int(bytes[position + 26])
            let bodyStart = position + pageHeaderSize + segmentCount
            guard bodyStart <= bytes.count else { break }
            var bodyEnd = bodyStart
            for index in 0..<segmentCount { bodyEnd += Int(bytes[position + pageHeaderSize + index]) }
            guard bodyEnd <= bytes.count else { break }
            defer { position = bodyEnd }

            // Only the first stream is played; anything chained or multiplexed after it is skipped.
            if serial == nil { serial = pageSerial }
            guard pageSerial == serial else { continue }

            var cursor = bodyStart
            for index in 0..<segmentCount {
                let length = Int(bytes[position + pageHeaderSize + index])
                partial.append(contentsOf: bytes[cursor..<cursor + length])
                cursor += length
                guard length < 255 else { continue }
                try finish(packet: partial, number: packetNumber, into: &stream)
                packetNumber += 1
                partial.removeAll(keepingCapacity: true)
                guard (stream?.sizes.count ?? 0) <= maxPackets else { throw VoiceFileError.tooLarge }
            }
            let granule = bytes.loadUnaligned(fromByteOffset: position + 6, as: Int64.self).littleEndian
            if granule >= 0 { stream?.lastGranule = granule }
            if flags & 0x04 != 0 { break pages }
        }

        guard let stream else { throw VoiceFileError.notOpus }
        guard !stream.sizes.isEmpty else { throw VoiceFileError.damaged }
        return stream
    }

    /// Packet 0 is the header, packet 1 the tags, the rest is sound.
    private static func finish(packet: [UInt8], number: Int, into stream: inout OpusStream?) throws {
        switch number {
        case 0: stream = OpusStream(head: try OpusHead(parsing: packet))
        case 1: break
        default:
            guard stream != nil else { return }
            let samples = try OpusPacket.samples(packet[...])
            stream?.audio.append(contentsOf: packet)
            stream?.sizes.append(packet.count)
            stream?.samples.append(samples)
        }
    }
}
