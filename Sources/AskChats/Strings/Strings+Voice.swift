import AskChatsCore

extension Strings {
    enum Voice {
        static let pause = "Pause"
        static let position = "Position"
        static let speed = "Playback speed"
        static let speedHelp = "Change how fast it plays"
        static let demoNote = "No sound in the demo"
        static let cannotPlay = "Cannot play this file"

        static func play(_ kind: MessageKind) -> String {
            kind == .audio ? "Play audio" : "Play voice message"
        }

        /// `1x`, `1.5x`, `2x`.
        static func speedValue(_ rate: Float) -> String {
            "\(rate.formatted(.number.locale(locale)))x"
        }

        /// What VoiceOver says for the progress line: `0:12 of 0:27`.
        static func progress(elapsed: Double, total: Double) -> String {
            "\(Formatting.duration(elapsed)) of \(Formatting.duration(total))"
        }
    }
}
