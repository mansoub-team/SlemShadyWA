import Foundation

enum MessagePreview {
    private static let maximumLength = 200

    static func text(kind: MessageKind, text: String?, fileName: String?) -> String {
        if let text = text.nonEmpty {
            let line = text.prefix(maximumLength).split(whereSeparator: \.isNewline).joined(separator: " ")
            return line
        }
        return placeholder(kind: kind, fileName: fileName)
    }

    /// The plain words shown when a message has no text.
    static func placeholder(kind: MessageKind, fileName: String?) -> String {
        switch kind {
        case .image: "Photo"
        case .video: "Video"
        case .voice: "Voice message"
        case .audio: fileName.nonEmpty ?? "Audio"
        case .document: fileName.nonEmpty ?? "Document"
        case .sticker: "Sticker"
        case .gif: "GIF"
        case .contact: "Contact"
        case .location: "Location"
        case .poll: "Poll"
        case .link: "Link"
        case .call: "Call"
        case .system: "System message"
        case .deleted: "Deleted message"
        case .text: "Message"
        case .unknown: "Message that cannot be shown here"
        }
    }
}
