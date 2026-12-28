import Foundation
import GRDB

/// One row of the `message` table: the message plus what is known about when it was seen.
struct StoredMessage: Equatable {
    var message: Message
    /// When the current content was first seen.
    var versionAt: Date
    /// The latest time the source showed this message with its text.
    var confirmedAt: Date
    /// Set when the deletion mark was only inferred from missing text, to that observation's date.
    var vanishedAt: Date?

    init(message: Message, seenAt: Date) {
        self.message = message
        versionAt = seenAt
        confirmedAt = seenAt
    }
}

extension StoredMessage {
    static let columns = """
        account, chatID, stanzaID, senderID, senderName, isFromMe, sentAt, sortAt, kind, sourceType, text, \
        hasMedia, mimeType, fileName, byteCount, duration, archivedPath, quotedStanzaID, quotedText, \
        isForwarded, isStarred, isEdited, isDeletedAtSource, versionAt, confirmedAt, vanishedAt
        """

    static let columnCount = 26

    static let undatedSortKey = -Double.greatestFiniteMagnitude

    static func sortKey(_ date: Date?) -> Double { date?.timeIntervalSinceReferenceDate ?? undatedSortKey }

    init(row: Row) {
        let key = MessageKey(chatID: row["chatID"], stanzaID: row["stanzaID"])
        let hasMedia: Bool = row["hasMedia"]
        let media = hasMedia ? MediaInfo(
            mimeType: row["mimeType"], fileName: row["fileName"], byteCount: row["byteCount"],
            duration: row["duration"], archivedPath: row["archivedPath"]) : nil
        message = Message(
            key: key, senderID: row["senderID"], senderName: row["senderName"], isFromMe: row["isFromMe"],
            sentAt: Date(stored: row["sentAt"]), kind: MessageKind(rawValue: row["kind"]) ?? .unknown,
            sourceType: row["sourceType"], text: row["text"], media: media,
            quotedStanzaID: row["quotedStanzaID"], quotedText: row["quotedText"], isForwarded: row["isForwarded"],
            isStarred: row["isStarred"], isEdited: row["isEdited"], isDeletedAtSource: row["isDeletedAtSource"])
        versionAt = Date(timeIntervalSinceReferenceDate: row["versionAt"])
        confirmedAt = Date(timeIntervalSinceReferenceDate: row["confirmedAt"])
        vanishedAt = Date(stored: row["vanishedAt"])
    }

    /// Values in the order of `columns`.
    func arguments(account: AccountID) -> StatementArguments {
        let m = message
        let identity: [(any DatabaseValueConvertible)?] = [
            account.rawValue, m.key.chatID, m.key.stanzaID, m.senderID, m.senderName, m.isFromMe,
            m.sentAt?.timeIntervalSinceReferenceDate, Self.sortKey(m.sentAt), m.kind.rawValue, m.sourceType, m.text,
        ]
        let media: [(any DatabaseValueConvertible)?] = [
            m.media != nil, m.media?.mimeType, m.media?.fileName, m.media?.byteCount, m.media?.duration,
            m.media?.archivedPath,
        ]
        let rest: [(any DatabaseValueConvertible)?] = [
            m.quotedStanzaID, m.quotedText, m.isForwarded, m.isStarred, m.isEdited, m.isDeletedAtSource,
            versionAt.timeIntervalSinceReferenceDate, confirmedAt.timeIntervalSinceReferenceDate,
            vanishedAt?.timeIntervalSinceReferenceDate,
        ]
        return StatementArguments(identity + media + rest)
    }

    /// What the search index holds for this message.
    var searchBody: String {
        SearchText.indexed([message.text, message.media?.fileName].compactMap { $0 }.joined(separator: "\n"))
    }
}

extension Date {
    init?(stored: Double?) {
        guard let stored else { return nil }
        self.init(timeIntervalSinceReferenceDate: stored)
    }
}
