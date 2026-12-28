import Foundation
import GRDB

extension MergeWriter {
    /// A placeholder is older than anything, so the first real record always wins.
    func ensureChat(_ id: String) throws {
        try db.cachedStatement(sql: """
            INSERT OR IGNORE INTO chat (account, id, kind, name, isArchived, seenAt) VALUES (?, ?, ?, '', 0, ?)
            """)
            .execute(arguments: [account.rawValue, id, ChatKind.guessed(from: id).rawValue, StoredMessage.undatedSortKey])
    }

    func upsert(_ item: Seen<Chat>) throws {
        let chat = item.value
        try ensureChat(chat.id)
        let select = try db.cachedStatement(sql: "SELECT kind, name, isArchived, seenAt FROM chat WHERE account = ? AND id = ?")
        guard let row = try Row.fetchOne(select, arguments: [account.rawValue, chat.id]) else { return }
        let oldKind = ChatKind(rawValue: row["kind"]) ?? .other
        let oldName: String = row["name"]
        let oldArchived: Bool = row["isArchived"]
        let oldSeenAt: Double = row["seenAt"]
        let seenAt = item.seenAt.timeIntervalSinceReferenceDate
        let isOlder = seenAt < oldSeenAt
        let kind = chat.kind != .other && (!isOlder || oldKind == .other) ? chat.kind : oldKind
        let name = NameRank.pick(existing: oldName, incoming: chat.name, id: chat.id, incomingIsOlder: isOlder) ?? ""
        let archived = isOlder ? oldArchived : chat.isArchived
        let isPlaceholder = oldSeenAt == StoredMessage.undatedSortKey
        guard isPlaceholder || kind != oldKind || name != oldName || archived != oldArchived else { return }
        try db.cachedStatement(sql: "UPDATE chat SET kind = ?, name = ?, isArchived = ?, seenAt = ? WHERE account = ? AND id = ?")
            .execute(arguments: [kind.rawValue, name, archived, max(seenAt, oldSeenAt), account.rawValue, chat.id])
    }

    func upsert(_ item: Seen<Contact>) throws {
        let contact = item.value
        let seenAt = item.seenAt.timeIntervalSinceReferenceDate
        let select = try db.cachedStatement(sql: "SELECT phone, name, seenAt FROM contact WHERE account = ? AND id = ?")
        let row = try Row.fetchOne(select, arguments: [account.rawValue, contact.id])
        let oldPhone: String? = row?["phone"]
        let oldName: String? = row?["name"]
        let oldSeenAt: Double = row?["seenAt"] ?? seenAt
        let isOlder = seenAt < oldSeenAt
        let phone = isOlder ? oldPhone ?? contact.phone.nonEmpty : contact.phone.nonEmpty ?? oldPhone
        let name = NameRank.pick(existing: oldName, incoming: contact.name, id: contact.id, incomingIsOlder: isOlder)
        guard row == nil || phone != oldPhone || name != oldName else { return }
        try db.cachedStatement(sql: "INSERT OR REPLACE INTO contact (account, id, phone, name, seenAt) VALUES (?, ?, ?, ?, ?)")
            .execute(arguments: [account.rawValue, contact.id, phone, name, max(seenAt, oldSeenAt)])
    }

    /// One reaction and one vote per sender and message. A removal is kept as an empty emoji so an older copy cannot bring it back.
    func upsert(_ item: Seen<Reaction>) throws {
        let reaction = item.value
        // WhatsApp still has the reactions to what the user deleted here.
        let removed = try db.cachedStatement(sql: """
            SELECT 1 FROM message WHERE account = ? AND chatID = ? AND stanzaID = ? AND removalID IS NOT NULL
            """)
        let message: StatementArguments = [account.rawValue, reaction.message.chatID, reaction.message.stanzaID]
        guard try Row.fetchOne(removed, arguments: message) == nil else { return }
        let key: StatementArguments = [account.rawValue, reaction.message.chatID, reaction.message.stanzaID, reaction.senderID, reaction.isVote]
        let select = try db.cachedStatement(sql: """
            SELECT senderName, emoji, sentAt, seenAt FROM reaction
            WHERE account = ? AND chatID = ? AND stanzaID = ? AND senderID = ? AND isVote = ?
            """)
        let row = try Row.fetchOne(select, arguments: key)
        let seenAt = item.seenAt.timeIntervalSinceReferenceDate
        let sentAt = reaction.sentAt?.timeIntervalSinceReferenceDate
        if let row {
            if seenAt < row["seenAt"] as Double { return }
            if let sentAt, let oldSentAt = row["sentAt"] as Double?, sentAt < oldSentAt { return }
            let sameName = reaction.senderName.nonEmpty == nil || reaction.senderName == row["senderName"] as String?
            if reaction.emoji == row["emoji"] as String, sameName { return }
        }
        let senderName = reaction.senderName.nonEmpty ?? (row?["senderName"] as String?)
        var arguments = key
        arguments += [senderName, reaction.emoji, sentAt, seenAt]
        try db.cachedStatement(sql: """
            INSERT OR REPLACE INTO reaction (account, chatID, stanzaID, senderID, isVote, senderName, emoji, sentAt, seenAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
            .execute(arguments: arguments)
    }
}
