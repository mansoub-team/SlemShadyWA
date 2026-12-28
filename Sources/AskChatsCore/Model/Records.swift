import Foundation

/// A WhatsApp account, identified by its phone number (digits only, with country code).
public struct AccountID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard (8...15).contains(rawValue.count), rawValue.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.rawValue = rawValue
    }

    /// Accepts forms such as `201000000001:12@c.us` or `201000000001@s.whatsapp.net`.
    public init?(jid: String) {
        let user = jid.prefix { $0 != "@" && $0 != ":" && $0 != "." }
        self.init(rawValue: String(user))
    }

    /// Safe for logs: only the last four digits.
    public var masked: String { "…" + rawValue.suffix(4) }
}

public enum ChatKind: String, Codable, Sendable { case person, group, channel, broadcast, other }

public enum MessageKind: String, Codable, Sendable, CaseIterable {
    case text, image, video, voice, audio, document, sticker, gif
    case contact, location, poll, link, call, system, deleted, unknown

    public var isMedia: Bool {
        switch self {
        case .image, .video, .voice, .audio, .document, .sticker, .gif: true
        default: false
        }
    }
}

public struct Contact: Hashable, Codable, Sendable {
    public var id: String
    public var phone: String?
    public var name: String?

    public init(id: String, phone: String? = nil, name: String? = nil) {
        self.id = id; self.phone = phone; self.name = name
    }
}

public struct Chat: Hashable, Codable, Sendable {
    public var id: String
    public var kind: ChatKind
    public var name: String
    public var isArchived: Bool

    public init(id: String, kind: ChatKind, name: String, isArchived: Bool = false) {
        self.id = id; self.kind = kind; self.name = name; self.isArchived = isArchived
    }
}

public struct MediaInfo: Hashable, Codable, Sendable {
    public var mimeType: String?
    public var fileName: String?
    public var byteCount: Int64?
    public var duration: Double?
    /// Path inside the archive's media folder. `nil` means only the details were saved, not the file.
    public var archivedPath: String?

    public init(mimeType: String? = nil, fileName: String? = nil, byteCount: Int64? = nil, duration: Double? = nil, archivedPath: String? = nil) {
        self.mimeType = mimeType; self.fileName = fileName; self.byteCount = byteCount
        self.duration = duration; self.archivedPath = archivedPath
    }
}

/// Identifies one message inside one account.
public struct MessageKey: Hashable, Codable, Sendable {
    public var chatID: String
    public var stanzaID: String
    public init(chatID: String, stanzaID: String) { self.chatID = chatID; self.stanzaID = stanzaID }
}

public struct Message: Hashable, Codable, Sendable, Identifiable {
    public var key: MessageKey
    public var senderID: String?
    public var senderName: String?
    public var isFromMe: Bool
    public var sentAt: Date?
    public var kind: MessageKind
    /// The type name used by the source, kept so nothing is lost when `kind` is `.unknown`.
    public var sourceType: String
    public var text: String?
    public var media: MediaInfo?
    public var quotedStanzaID: String?
    public var quotedText: String?
    public var isForwarded: Bool
    public var isStarred: Bool
    public var isEdited: Bool
    /// The message was deleted in WhatsApp. If it was archived earlier, its old content stays in the archive.
    public var isDeletedAtSource: Bool

    public var id: MessageKey { key }

    public init(
        key: MessageKey, senderID: String? = nil, senderName: String? = nil, isFromMe: Bool, sentAt: Date?,
        kind: MessageKind, sourceType: String, text: String? = nil, media: MediaInfo? = nil,
        quotedStanzaID: String? = nil, quotedText: String? = nil, isForwarded: Bool = false,
        isStarred: Bool = false, isEdited: Bool = false, isDeletedAtSource: Bool = false
    ) {
        self.key = key; self.senderID = senderID; self.senderName = senderName; self.isFromMe = isFromMe
        self.sentAt = sentAt; self.kind = kind; self.sourceType = sourceType; self.text = text; self.media = media
        self.quotedStanzaID = quotedStanzaID; self.quotedText = quotedText; self.isForwarded = isForwarded
        self.isStarred = isStarred; self.isEdited = isEdited; self.isDeletedAtSource = isDeletedAtSource
    }
}

/// An emoji somebody put on a message, or their vote in a poll.
public struct Reaction: Hashable, Codable, Sendable {
    public var message: MessageKey
    public var senderID: String
    /// `nil` for the number's own.
    public var senderName: String?
    /// Empty means the reaction was removed. For a vote: a tick and the options chosen.
    public var emoji: String
    public var sentAt: Date?
    public var isVote: Bool

    public init(
        message: MessageKey, senderID: String, senderName: String? = nil, emoji: String, sentAt: Date? = nil,
        isVote: Bool = false
    ) {
        self.message = message; self.senderID = senderID; self.senderName = senderName
        self.emoji = emoji; self.sentAt = sentAt; self.isVote = isVote
    }

    /// Exports from before votes were kept do not have `isVote`.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        message = try values.decode(MessageKey.self, forKey: .message)
        senderID = try values.decode(String.self, forKey: .senderID)
        senderName = try values.decodeIfPresent(String.self, forKey: .senderName)
        emoji = try values.decode(String.self, forKey: .emoji)
        sentAt = try values.decodeIfPresent(Date.self, forKey: .sentAt)
        isVote = try values.decodeIfPresent(Bool.self, forKey: .isVote) ?? false
    }
}

public struct PullBatch: Sendable, Codable, Equatable {
    public var contacts: [Contact]
    public var chats: [Chat]
    public var messages: [Message]
    public var reactions: [Reaction]

    public init(contacts: [Contact] = [], chats: [Chat] = [], messages: [Message] = [], reactions: [Reaction] = []) {
        self.contacts = contacts; self.chats = chats; self.messages = messages; self.reactions = reactions
    }
}
