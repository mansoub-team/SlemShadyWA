import AVFoundation
import AskChatsCore

/// What the player needs from a sound, so that tests can use a stand-in that makes no noise.
@MainActor
protocol VoiceSound: AnyObject {
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get set }
    var isPlaying: Bool { get }
    var rate: Float { get set }
    /// Called once when the sound reaches its end by itself.
    var onFinish: (() -> Void)? { get set }
    func play() -> Bool
    func pause()
    func stop()
}

/// A sound played by `AVAudioPlayer`.
@MainActor
final class SystemVoiceSound: NSObject, VoiceSound, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    var onFinish: (() -> Void)?

    var duration: TimeInterval { player.duration }
    var currentTime: TimeInterval {
        get { player.currentTime }
        set { player.currentTime = newValue }
    }
    var isPlaying: Bool { player.isPlaying }
    var rate: Float {
        get { player.rate }
        set { player.rate = newValue }
    }
    /// 0 to 1. Only tests change it, to play without a sound.
    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    private init(_ player: AVAudioPlayer) {
        self.player = player
        super.init()
        player.delegate = self
    }

    /// Opens the file as it is. When the system cannot get it ready to play (some Macs read the length of
    /// an Ogg Opus file but cannot play it), the same packets in a CAF file are used instead.
    /// The messages of the errors say nothing about what is inside the file.
    static func open(_ url: URL) throws -> SystemVoiceSound {
        try VoiceFile.check(url)
        if let player = try? AVAudioPlayer(contentsOf: url), isReady(player) { return SystemVoiceSound(player) }
        do {
            let copy = try VoiceFile.playableCopy(ofOggOpusAt: url)
            let player = try AVAudioPlayer(data: copy, fileTypeHint: AVFileType.caf.rawValue)
            guard isReady(player) else { throw VoiceFileError.damaged }
            return SystemVoiceSound(player)
        } catch let error as VoiceFileError where error != .notOpus {
            throw error
        } catch {
            throw VoiceFileError.damaged
        }
    }

    /// Speed has to be allowed before the player is prepared.
    private static func isReady(_ player: AVAudioPlayer) -> Bool {
        player.enableRate = true
        return player.prepareToPlay()
    }

    func play() -> Bool { player.play() }
    func pause() { player.pause() }
    func stop() { player.stop() }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in self?.onFinish?() }
    }
}
