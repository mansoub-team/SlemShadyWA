import Foundation

/// The identification header of an Ogg Opus stream (RFC 7845), reduced to what a player needs.
struct OpusHead: Equatable {
    var channels: Int
    /// Samples at 48 kHz to drop from the start.
    var preSkip: Int

    /// Plain mono and stereo only. Surround layouts need a channel mapping table this app does not read.
    init(parsing packet: [UInt8]) throws {
        guard packet.count >= 19, packet.starts(with: Array("OpusHead".utf8)) else { throw VoiceFileError.notOpus }
        guard packet[8] >> 4 == 0 else { throw VoiceFileError.unsupported }
        let channels = Int(packet[9])
        guard channels >= 1 else { throw VoiceFileError.damaged }
        guard channels <= 2, packet[18] == 0 else { throw VoiceFileError.unsupported }
        self.channels = channels
        preSkip = Int(packet[10]) | Int(packet[11]) << 8
    }
}

/// How long an Opus packet is, read from its first bytes (RFC 6716, section 3.1).
enum OpusPacket {
    /// Longest a single packet may be: 120 ms at 48 kHz.
    static let longestSamples = 5_760

    /// Samples per frame at 48 kHz for each of the 32 configurations.
    private static let frameSamples: [Int] = [
        480, 960, 1_920, 2_880, 480, 960, 1_920, 2_880, 480, 960, 1_920, 2_880,
        480, 960, 480, 960,
        120, 240, 480, 960, 120, 240, 480, 960, 120, 240, 480, 960, 120, 240, 480, 960,
    ]

    /// Samples at 48 kHz the packet decodes to. Throws for an empty or impossible packet.
    static func samples(_ packet: ArraySlice<UInt8>) throws -> Int {
        guard let toc = packet.first else { throw VoiceFileError.damaged }
        let frames: Int
        switch toc & 3 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default:
            guard packet.count >= 2 else { throw VoiceFileError.damaged }
            frames = Int(packet[packet.startIndex + 1] & 0x3F)
        }
        let total = frames * frameSamples[Int(toc >> 3)]
        guard frames >= 1, total <= longestSamples else { throw VoiceFileError.damaged }
        return total
    }
}

/// The audio packets of one Ogg Opus stream, joined in one buffer.
struct OpusStream {
    var head: OpusHead
    var audio = Data()
    var sizes: [Int] = []
    var samples: [Int] = []
    /// Position of the last page that gave one, in samples at 48 kHz, counted from the start of the stream.
    var lastGranule: Int64?
}
