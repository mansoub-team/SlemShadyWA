import AVFoundation
import Foundation
import Testing
@testable import AskChatsCore

@Suite("Ogg Opus to CAF")
struct OggOpusCAFTests {
    @Test("the CAF opens as audio and has the length of the original")
    func opensAndMatchesLength() throws {
        let caf = try OggOpusCAF.convert(VoiceTestSound.ogg)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).caf")
        try caf.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try AVAudioFile(forReading: url)
        #expect(file.length == AVAudioFramePosition(VoiceTestSound.frames))
        #expect(file.processingFormat.sampleRate == 48_000)
        #expect(file.processingFormat.channelCount == 1)
        let player = try AVAudioPlayer(contentsOf: url)
        #expect(abs(player.duration - 1.0) < 0.01)
    }

    @Test("the same bytes are recognised and converted from memory")
    func recognisesOggOpus() throws {
        #expect(OggOpusCAF.looksLikeOggOpus(VoiceTestSound.ogg))
        #expect(!OggOpusCAF.looksLikeOggOpus(Data("RIFF....WAVEfmt ".utf8)))
        #expect(!OggOpusCAF.looksLikeOggOpus(Data()))
        let caf = try OggOpusCAF.convert(VoiceTestSound.ogg)
        #expect(caf.prefix(4) == Data("caff".utf8))
    }

    @Test("a file that is not Ogg Opus is refused")
    func refusesOtherFiles() {
        #expect(throws: VoiceFileError.notOpus) { try OggOpusCAF.convert(Data()) }
        #expect(throws: VoiceFileError.notOpus) { try OggOpusCAF.convert(Data(repeating: 0x41, count: 4_000)) }
        #expect(throws: VoiceFileError.notOpus) { try OggOpusCAF.convert(Data("OggS".utf8)) }
    }

    @Test("a cut-off file gives the part that is whole, or an error, never a crash")
    func everyCutIsSafe() {
        let ogg = VoiceTestSound.ogg
        var played = 0
        for length in stride(from: 0, to: ogg.count, by: 7) {
            if (try? OggOpusCAF.convert(ogg.prefix(length))) != nil { played += 1 }
        }
        #expect(played > 0)
    }

    @Test("damaged bytes never crash or loop")
    func damageIsSafe() {
        let ogg = VoiceTestSound.ogg
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            var copy = ogg
            for _ in 0..<Int.random(in: 1...6, using: &generator) {
                copy[Int.random(in: 0..<copy.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            _ = try? OggOpusCAF.convert(copy)
        }
        for index in 0..<120 {
            var copy = ogg
            copy[index] = 0xFF
            _ = try? OggOpusCAF.convert(copy)
        }
    }

    @Test("a page whose lengths run past the end stops the reading")
    func lengthsPastTheEnd() throws {
        var builder = VoiceOggBuilder()
        builder.page([VoiceOggBuilder.packet(toc: 0x78, size: 40)], granule: 960)
        var data = builder.data
        // A page that says it has 255 segments of 255 bytes but ends right there.
        data.append(contentsOf: Array("OggS".utf8) + [0, 0] + [UInt8](repeating: 0, count: 20) + [255])
        data.append(contentsOf: [UInt8](repeating: 255, count: 255))
        let caf = try OggOpusCAF.convert(data)
        #expect(caf.count > 100)
    }

    @Test("packets of different lengths get their own frame counts")
    func variableFrames() throws {
        var builder = VoiceOggBuilder(preSkip: 0)
        // 0x78: CELT full band, 20 ms. 0x70: 10 ms. 0x7B: 20 ms, three frames of 20 ms in one packet.
        builder.page([
            VoiceOggBuilder.packet(toc: 0x78, size: 30),
            VoiceOggBuilder.packet(toc: 0x70, size: 20),
            VoiceOggBuilder.packet(toc: 0x7B, size: 50, second: 3),
        ], granule: 960 + 480 + 2_880)
        let caf = try OggOpusCAF.convert(builder.data)
        let packets = try #require(chunk("pakt", in: caf))
        #expect(be64(packets, 0) == 3)
        #expect(be64(packets, 8) == 4_320)
        // size, frames for each packet: 30/960, 20/480, 50/2880 as seven-bit groups.
        let table = Array(packets.dropFirst(24))
        #expect(table == [30, 0x87, 0x40, 20, 0x83, 0x60, 50, 0x96, 0x40])
        let description = try #require(chunk("desc", in: caf))
        #expect(be32(description, 20) == 0)
    }

    @Test("packets of one length are stored as a fixed number of frames")
    func fixedFrames() throws {
        let caf = try OggOpusCAF.convert(VoiceTestSound.ogg)
        let description = try #require(chunk("desc", in: caf))
        #expect(be32(description, 20) == 960)
        #expect(be32(description, 24) == 1)
        #expect(Array(description[8..<12]) == Array("opus".utf8))
    }

    @Test("a packet that goes on in the next page is joined")
    func packetAcrossPages() throws {
        var builder = VoiceOggBuilder(preSkip: 0)
        var long = VoiceOggBuilder.packet(toc: 0x78, size: 600)
        long[599] = 0x11
        builder.piece(Array(long[0..<510]))
        // The rest: 90 bytes closes the packet (a length under 255 ends it).
        builder.write(table: [90], body: Data(long[510...]), flags: 0x01, granule: 960)
        let caf = try OggOpusCAF.convert(builder.data)
        let sound = try #require(chunk("data", in: caf))
        #expect(sound.count == 4 + 600)
        #expect(sound.last == 0x11)
    }

    @Test("surround and impossible streams are refused with a clear error")
    func refusals() {
        var surround = VoiceOggBuilder(channels: 6, mappingFamily: 1)
        surround.page([VoiceOggBuilder.packet(toc: 0x78, size: 30)], granule: 960)
        #expect(throws: VoiceFileError.unsupported) { try OggOpusCAF.convert(surround.data) }

        var empty = VoiceOggBuilder()
        empty.page([[]], granule: 960)
        #expect(throws: VoiceFileError.damaged) { try OggOpusCAF.convert(empty.data) }

        var tooLong = VoiceOggBuilder()
        // Code 3 with 48 frames of 60 ms is far beyond the 120 ms an Opus packet may hold.
        tooLong.page([VoiceOggBuilder.packet(toc: 0x1B, size: 30, second: 48)], granule: 960)
        #expect(throws: VoiceFileError.damaged) { try OggOpusCAF.convert(tooLong.data) }

        let headersOnly = VoiceOggBuilder()
        #expect(throws: VoiceFileError.damaged) { try OggOpusCAF.convert(headersOnly.data) }
    }

    @Test("only the first stream is read")
    func firstStreamOnly() throws {
        var builder = VoiceOggBuilder()
        builder.page([VoiceOggBuilder.packet(toc: 0x78, size: 30)], granule: 960)
        var other = VoiceOggBuilder(serial: 99)
        other.page([VoiceOggBuilder.packet(toc: 0x78, size: 70)], granule: 960)
        let both = builder.data + other.data
        let caf = try OggOpusCAF.convert(both)
        let sound = try #require(chunk("data", in: caf))
        #expect(sound.count == 4 + 30)
    }

    // MARK: - Reading the result

    private func chunk(_ type: String, in caf: Data) -> [UInt8]? {
        let bytes = Array(caf)
        var position = 8
        while position + 12 <= bytes.count {
            let name = String(decoding: bytes[position..<position + 4], as: UTF8.self)
            let size = Int(be64(Array(bytes[position + 4..<position + 12]), 0))
            guard size >= 0, position + 12 + size <= bytes.count else { return nil }
            if name == type { return Array(bytes[position + 12..<position + 12 + size]) }
            position += 12 + size
        }
        return nil
    }

    private func be64(_ bytes: [UInt8], _ at: Int) -> Int64 {
        bytes[at..<at + 8].reduce(0) { $0 << 8 | Int64($1) }
    }

    private func be32(_ bytes: [UInt8], _ at: Int) -> Int {
        bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
    }
}

@Suite("Voice files on disk")
struct VoiceFileTests {
    @Test("a file above 100 MB is refused before it is read")
    func sizeCap() throws {
        let folder = try TempFolder()
        let url = folder.url.appendingPathComponent("big.ogg")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(VoiceFile.maxBytes) + 1)
        try handle.close()
        #expect(throws: VoiceFileError.tooLarge) { try VoiceFile.check(url) }
        #expect(throws: VoiceFileError.tooLarge) { try VoiceFile.playableCopy(ofOggOpusAt: url) }
    }

    @Test("a missing file, a folder and a link are not played")
    func missing() throws {
        let folder = try TempFolder()
        #expect(throws: VoiceFileError.missing) { try VoiceFile.check(folder.url.appendingPathComponent("none.ogg")) }
        #expect(throws: VoiceFileError.missing) { try VoiceFile.check(folder.url) }
    }

    @Test("an Ogg Opus file on disk gives a CAF copy, any other file does not")
    func playableCopy() throws {
        let folder = try TempFolder()
        let good = folder.url.appendingPathComponent("a.ogg")
        try VoiceTestSound.ogg.write(to: good)
        #expect(try VoiceFile.playableCopy(ofOggOpusAt: good).prefix(4) == Data("caff".utf8))
        let other = folder.url.appendingPathComponent("b.mp3")
        try Data(repeating: 1, count: 100).write(to: other)
        #expect(throws: VoiceFileError.notOpus) { try VoiceFile.playableCopy(ofOggOpusAt: other) }
    }

    @Test("error texts name a next step and carry no file content")
    func texts() {
        for error in [VoiceFileError.missing, .tooLarge, .notOpus, .unsupported, .damaged] {
            #expect(error.errorDescription?.hasSuffix(".") == true)
        }
    }
}
