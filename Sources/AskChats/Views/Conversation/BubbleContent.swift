import AskChatsCore
import SwiftUI

/// The body of a bubble: text, media details, or a note about what cannot be shown.
struct BubbleContent: View {
    let message: Message
    @Environment(\.voicePlayer) private var voicePlayer

    private var text: String? {
        guard let text = message.text, !text.isEmpty else { return nil }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            content
        }
    }

    @ViewBuilder private var content: some View {
        if message.kind.isMedia {
            if let voicePlayer, let clip = VoiceClip(message, hasMediaFolder: voicePlayer.canPlay) {
                VoiceMessageView(clip: clip, player: voicePlayer)
            } else {
                AttachmentView(symbol: symbol, title: mediaTitle, detail: mediaDetail)
            }
            caption
        } else {
            switch message.kind {
            case .deleted: note(deletedNote, symbol: "trash.slash")
            case .unknown: note(Strings.Chat.unsupported(message.sourceType), symbol: "questionmark.square.dashed")
            case .call: note(text ?? Strings.Chat.kindName(.call), symbol: "phone")
            case .location, .contact, .poll:
                AttachmentView(symbol: symbol, title: Strings.Chat.kindName(message.kind), detail: nil)
                caption
            default: caption
            }
        }
    }

    @ViewBuilder private var caption: some View {
        if let text {
            if MessageText.isShortEmojiOnly(text) {
                Text(text).font(.system(size: Theme.Size.emojiFont))
                    .textSelection(.enabled)
            } else {
                DirectionalText(text, linksEnabled: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func note(_ value: String, symbol: String) -> some View {
        Label(value, systemImage: symbol)
            .font(.callout.italic())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var deletedNote: String {
        text ?? Strings.Chat.deletedUnseen
    }

    private var symbol: String {
        switch message.kind {
        case .image: "photo"
        case .video: "video"
        case .voice: "mic"
        case .audio: "waveform"
        case .document: "doc.text"
        case .sticker: "face.smiling"
        case .gif: "play.rectangle"
        case .contact: "person.crop.circle"
        case .location: "mappin.and.ellipse"
        case .poll: "chart.bar"
        default: "paperclip"
        }
    }

    private var mediaTitle: String {
        message.media?.fileName ?? Strings.Chat.kindName(message.kind)
    }

    /// Type, duration, size and whether the file itself is here.
    private var mediaDetail: String {
        var parts: [String] = []
        if message.media?.fileName != nil { parts.append(Strings.Chat.kindName(message.kind)) }
        if let seconds = message.media?.duration { parts.append(Formatting.duration(seconds)) }
        if let bytes = message.media?.byteCount { parts.append(Formatting.bytes(bytes)) }
        parts.append(message.media?.archivedPath == nil ? Strings.Chat.notDownloaded : Strings.Chat.savedInArchive)
        return parts.joined(separator: " · ")
    }
}

struct AttachmentView: View {
    let symbol: String
    let title: String
    let detail: String?

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(Theme.Colors.quoteFill, in: RoundedRectangle(cornerRadius: Theme.Radius.small))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(title).font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
