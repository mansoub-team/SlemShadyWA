import AskChatsCore

/// One voice or audio message that can be played.
struct VoiceClip: Hashable, Sendable {
    let id: MessageKey
    let kind: MessageKind
    /// Path inside the media folder. Empty when the archive has no media folder, as in the demo.
    let path: String
    /// What the message says about its length, before the file has been opened.
    let duration: Double?

    /// `nil` for anything but a voice or audio message, and for one whose file is not saved yet.
    /// Without a media folder every such message gets a player, which then says there is no sound.
    init?(_ message: Message, hasMediaFolder: Bool) {
        guard message.kind == .voice || message.kind == .audio else { return nil }
        guard let path = message.media?.archivedPath ?? (hasMediaFolder ? nil : "") else { return nil }
        id = message.key
        kind = message.kind
        self.path = path
        duration = message.media?.duration
    }
}

/// Which message follows the one that just ended.
enum VoiceQueue {
    /// The next message in reading order, when it is a saved voice or audio message too.
    static func next(after id: MessageKey, in rows: [TimelineRow]) -> VoiceClip? {
        guard let index = rows.firstIndex(where: { $0.message?.key == id }) else { return nil }
        for row in rows[(index + 1)...] {
            switch row {
            case .day: continue
            case .message(let archived, _): return VoiceClip(archived.message, hasMediaFolder: true)
            }
        }
        return nil
    }
}

private extension TimelineRow {
    var message: Message? {
        if case .message(let archived, _) = self { archived.message } else { nil }
    }
}
