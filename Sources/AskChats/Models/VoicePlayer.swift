import AskChatsCore
import Foundation
import Observation

/// Plays one voice message at a time for one open chat.
///
/// The rows of a conversation are recycled while the user scrolls, so everything that must survive
/// that (which clip is playing, where it is, how fast) lives here and not in the row views.
@MainActor @Observable
final class VoicePlayer {
    typealias Opener = @MainActor (URL) throws -> any VoiceSound

    static let rates: [Float] = [1, 1.5, 2]

    struct Failure: Equatable {
        let id: MessageKey
        let message: String
    }

    /// `nil` when the archive has no media folder (the demo): the controls show but there is no sound.
    let media: MediaFolder?
    /// The clip that is playing or paused. Any other clip is at its start.
    private(set) var activeID: MessageKey?
    private(set) var isPlaying = false
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var rate: Float = VoicePlayer.rates[0]
    private(set) var failure: Failure?
    /// Tells which clip follows the one that just ended. Set by the conversation that owns this player.
    @ObservationIgnored var nextClip: (@MainActor (MessageKey) -> VoiceClip?)?

    @ObservationIgnored private var sound: (any VoiceSound)?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let open: Opener

    init(media: MediaFolder?, open: @escaping Opener = { try SystemVoiceSound.open($0) }) {
        self.media = media
        self.open = open
    }

    var canPlay: Bool { media != nil }

    // MARK: - Controls

    /// Play, or pause when it is the clip that is playing. Another clip stops the first.
    func toggle(_ clip: VoiceClip) {
        guard canPlay else { return }
        guard activeID == clip.id, let sound else { return start(clip) }
        if isPlaying {
            pause()
        } else {
            if position >= duration - 0.05 { sound.currentTime = 0; position = 0 }
            play(sound)
        }
    }

    /// Moves to a place in the clip, `0` the start and `1` the end. An idle clip becomes the paused one.
    func seek(_ clip: VoiceClip, fraction: Double) {
        guard canPlay else { return }
        if activeID != clip.id, !load(clip) { return }
        guard let sound else { return }
        let target = duration * min(max(fraction, 0), 1)
        sound.currentTime = target
        position = target
    }

    /// Moves by a number of seconds, for VoiceOver and the keyboard.
    func skip(_ clip: VoiceClip, by seconds: TimeInterval) {
        let total = activeID == clip.id ? duration : clip.duration ?? 0
        guard total > 0 else { return }
        let current = activeID == clip.id ? position : 0
        seek(clip, fraction: (current + seconds) / total)
    }

    /// 1x, 1.5x, 2x, and round again. It stays for the next clip, as in WhatsApp.
    func cycleRate() {
        let index = Self.rates.firstIndex(of: rate) ?? 0
        rate = Self.rates[(index + 1) % Self.rates.count]
        sound?.rate = rate
    }

    /// Stops and forgets the position. For leaving the chat, closing the window or deleting the chat.
    func stop() {
        ticker?.cancel()
        ticker = nil
        sound?.onFinish = nil
        sound?.stop()
        sound = nil
        activeID = nil
        isPlaying = false
        position = 0
        duration = 0
        failure = nil
    }

    // MARK: - Inside

    private func start(_ clip: VoiceClip) {
        guard load(clip), let sound else { return }
        play(sound)
    }

    private func play(_ sound: any VoiceSound) {
        guard let id = activeID else { return }
        guard sound.play() else { return fail(id, VoiceFileError.damaged) }
        isPlaying = true
        startTicker()
    }

    private func pause() {
        sound?.pause()
        ticker?.cancel()
        ticker = nil
        isPlaying = false
        position = sound?.currentTime ?? position
    }

    /// Opens the clip's file, paused at its start. Whatever was active is stopped first.
    @discardableResult
    private func load(_ clip: VoiceClip) -> Bool {
        stop()
        guard let url = media?.url(for: clip.path) else {
            fail(clip.id, VoiceFileError.missing)
            return false
        }
        do {
            let opened = try open(url)
            opened.rate = rate
            opened.onFinish = { [weak self] in self?.finished(clip.id) }
            sound = opened
            activeID = clip.id
            duration = opened.duration
            return true
        } catch {
            fail(clip.id, error)
            return false
        }
    }

    private func fail(_ id: MessageKey, _ error: any Error) {
        stop()
        let text = (error as? any LocalizedError)?.errorDescription ?? VoiceFileError.damaged.errorDescription
        failure = Failure(id: id, message: text ?? Strings.Voice.cannotPlay)
    }

    /// The sound reached its end: go on with the next saved voice message, or rest at the start.
    private func finished(_ id: MessageKey) {
        // A pause comes from the user: a late report from the old sound must not start anything.
        guard activeID == id, isPlaying else { return }
        let next = nextClip?(id)
        stop()
        if let next { start(next) }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard let sound, isPlaying, let id = activeID else { return }
        position = sound.currentTime
        // The delegate normally reports the end; this covers a player that stopped without saying so.
        if !sound.isPlaying { finished(id) }
    }
}
