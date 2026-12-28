import Foundation

/// Writes small Ogg Opus files by hand. The packets are not real sound: enough for the container.
/// The page checksum is left empty, as the reader does not check it.
struct VoiceOggBuilder {
    var serial: UInt32 = 7
    var channels: UInt8 = 1
    var mappingFamily: UInt8 = 0
    var preSkip: UInt16 = 312
    private(set) var data = Data()
    private var sequence: UInt32 = 0

    init(channels: UInt8 = 1, mappingFamily: UInt8 = 0, preSkip: UInt16 = 312, serial: UInt32 = 7) {
        self.channels = channels; self.mappingFamily = mappingFamily; self.preSkip = preSkip; self.serial = serial
        var head = Array("OpusHead".utf8) + [1, channels, UInt8(preSkip & 0xFF), UInt8(preSkip >> 8)]
        head += [0x80, 0x3E, 0, 0, 0, 0, mappingFamily]
        page([head], flags: 0x02, granule: 0)
        page([Array("OpusTags".utf8) + [0, 0, 0, 0, 0, 0, 0, 0]], flags: 0, granule: 0)
    }

    /// One packet that starts with `toc`, `size` bytes long.
    static func packet(toc: UInt8, size: Int, second: UInt8 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0x5A, count: max(size, 1))
        bytes[0] = toc
        if bytes.count > 1 { bytes[1] = second }
        return bytes
    }

    /// Adds a page that holds whole packets.
    mutating func page(_ packets: [[UInt8]], flags: UInt8 = 0, granule: Int64 = -1) {
        var table: [UInt8] = []
        var body = Data()
        for packet in packets {
            var left = packet.count
            while left >= 255 { table.append(255); left -= 255 }
            table.append(UInt8(left))
            body.append(contentsOf: packet)
        }
        write(table: table, body: body, flags: flags, granule: granule)
    }

    /// Adds a page that holds a piece of a packet that goes on in the next page.
    mutating func piece(_ bytes: [UInt8], continued: Bool = false, granule: Int64 = -1) {
        precondition(bytes.count % 255 == 0 && !bytes.isEmpty && bytes.count / 255 <= 255)
        let table = [UInt8](repeating: 255, count: bytes.count / 255)
        write(table: table, body: Data(bytes), flags: continued ? 0x01 : 0, granule: granule)
    }

    mutating func write(table: [UInt8], body: Data, flags: UInt8, granule: Int64) {
        data.append(contentsOf: Array("OggS".utf8))
        data.append(0)
        data.append(flags)
        withUnsafeBytes(of: granule.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: serial.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sequence.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: [0, 0, 0, 0])
        data.append(UInt8(table.count))
        data.append(contentsOf: table)
        data.append(body)
        sequence += 1
    }
}
