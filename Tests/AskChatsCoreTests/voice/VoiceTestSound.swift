import Foundation

/// An invented one-second sound (two tones, mono, 16 kHz, Opus in Ogg, 1.6 KB). Nothing in it comes from a chat.
enum VoiceTestSound {
    /// What the file holds: one second at 48 kHz.
    static let frames = 48_000

    static var ogg: Data {
        Data(base64Encoded: base64.filter { !$0.isWhitespace })!
    }

    private static let base64 = """
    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
    """
}
