import AskChatsCore
import Foundation
import Testing
@testable import AskChats

/// A sound that makes no noise and records what the player asked of it.
@MainActor
final class FakeVoiceSound: VoiceSound {
    let name: String
    var duration: TimeInterval
    var currentTime: TimeInterval = 0
    var isPlaying = false
    var rate: Float = 1
    var onFinish: (() -> Void)?
    var playResult = true
    private(set) var stops = 0

    init(name: String, duration: TimeInterval) {
        self.name = name
        self.duration = duration
    }

    func play() -> Bool {
        isPlaying = playResult
        return playResult
    }

    func pause() { isPlaying = false }

    func stop() {
        isPlaying = false
        stops += 1
    }

    /// The sound reaches its end by itself.
    func finish() {
        isPlaying = false
        currentTime = duration
        onFinish?()
    }
}

/// A media folder in a temporary place, with a few files, and a player that opens fake sounds.
@MainActor
final class VoiceBench {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)", isDirectory: true)
    let account = AccountID(rawValue: "201000000001")!
    private(set) var sounds: [String: FakeVoiceSound] = [:]
    var failures: Set<String> = []
    var durations: [String: TimeInterval] = [:]
    /// New sounds refuse to start, as a player does when the sound device is gone.
    var soundsRefuseToPlay = false
    private(set) var player: VoicePlayer!

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bench = Unmanaged.passUnretained(self)
        player = VoicePlayer(media: MediaFolder(root: root)) { url in
            try bench.takeUnretainedValue().open(url)
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func open(_ url: URL) throws -> any VoiceSound {
        let name = url.lastPathComponent
        if failures.contains(name) { throw VoiceFileError.damaged }
        let sound = FakeVoiceSound(name: name, duration: durations[name] ?? 10)
        sound.playResult = !soundsRefuseToPlay
        sounds[name] = sound
        return sound
    }

    /// A saved voice message: the file exists in the folder.
    func clip(_ number: Int, kind: MessageKind = .voice, duration: Double? = 10) throws -> VoiceClip {
        let data = Data("clip \(number)".utf8)
        let path = try MediaFolder(root: root).save(data, account: account, fileExtension: "ogg")
        return try #require(VoiceClip(message(number, kind: kind, duration: duration, path: path), hasMediaFolder: true))
    }

    func fileName(of clip: VoiceClip) -> String { (clip.path as NSString).lastPathComponent }

    func sound(of clip: VoiceClip) -> FakeVoiceSound? { sounds[fileName(of: clip)] }

    func message(_ number: Int, kind: MessageKind = .voice, duration: Double? = 10, path: String? = nil) -> Message {
        Message(
            key: MessageKey(chatID: "chat", stanzaID: "m\(number)"), senderID: "A", senderName: "A", isFromMe: false,
            sentAt: nil, kind: kind, sourceType: kind.rawValue,
            media: MediaInfo(mimeType: "audio/ogg", duration: duration, archivedPath: path))
    }
}
