import AVFoundation
import Foundation
import Testing
import AskChatsCore
@testable import AskChats

@MainActor
struct SystemVoiceSoundTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func anOggOpusFileOpensWithItsRealLength() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tone.ogg")
        try VoiceAppTestSound.ogg.write(to: file)
        let sound = try SystemVoiceSound.open(file)
        #expect(abs(sound.duration - 1.0) < 0.02)
        sound.currentTime = 0.5
        #expect(abs(sound.currentTime - 0.5) < 0.05)
        sound.rate = 2
        #expect(sound.rate == 2)
        #expect(!sound.isPlaying)
    }

    @Test func anOggOpusFileReallyPlaysAndEndsByItself() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tone.ogg")
        try VoiceAppTestSound.ogg.write(to: file)
        let sound = try SystemVoiceSound.open(file)
        sound.volume = 0
        sound.rate = 2
        sound.currentTime = 0.9
        var finished = false
        sound.onFinish = { finished = true }
        #expect(sound.play() && sound.isPlaying)
        // The first sound of a process can take a while to start on a busy machine.
        for _ in 0..<80 where !finished { try await Task.sleep(for: .milliseconds(100)) }
        #expect(finished && !sound.isPlaying)
    }

    @Test func theCopyMadeForOlderSystemsPlaysAsAudio() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tone.ogg")
        try VoiceAppTestSound.ogg.write(to: file)
        let copy = try VoiceFile.playableCopy(ofOggOpusAt: file)
        let player = try AVAudioPlayer(data: copy, fileTypeHint: AVFileType.caf.rawValue)
        #expect(abs(player.duration - 1.0) < 0.02)
    }

    @Test func aFileThatIsNotSoundIsDamagedAndNothingIsPlayed() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("noise.ogg")
        try Data(repeating: 0x41, count: 5_000).write(to: file)
        #expect(throws: VoiceFileError.damaged) { try SystemVoiceSound.open(file) }
        #expect(throws: VoiceFileError.missing) { try SystemVoiceSound.open(folder.appendingPathComponent("none.ogg")) }
    }
}
