import Foundation
import GRDB

/// Streams the stored records of one account, for export.
enum RecordQueries {
    private static func forEach(_ db: Database, _ sql: String, _ account: AccountID, _ body: (Row) throws -> Void) throws {
        let cursor = try Row.fetchCursor(db, sql: sql, arguments: [account.rawValue])
        while let row = try cursor.next() { try body(row) }
    }

    static func contacts(_ db: Database, _ account: AccountID, _ body: (Seen<Contact>) throws -> Void) throws {
        try forEach(db, "SELECT * FROM contact WHERE account = ? ORDER BY id", account) { row in
            let contact = Contact(id: row["id"], phone: row["phone"], name: row["name"])
            try body(Seen(value: contact, seenAt: Date(timeIntervalSinceReferenceDate: row["seenAt"])))
        }
    }

    static func chats(_ db: Database, _ account: AccountID, _ body: (Seen<Chat>) throws -> Void) throws {
        try forEach(db, "SELECT * FROM chat WHERE account = ? ORDER BY id", account) { row in
            let chat = Chat(
                id: row["id"], kind: ChatKind(rawValue: row["kind"]) ?? .other, name: row["name"],
                isArchived: row["isArchived"])
            try body(Seen(value: chat, seenAt: Date(timeIntervalSinceReferenceDate: row["seenAt"])))
        }
    }

    /// In the order they were archived, so equal dates keep their order after an import.
    static func messages(_ db: Database, _ account: AccountID, _ body: (Seen<Message>) throws -> Void) throws {
        try forEach(db, "SELECT \(StoredMessage.columns) FROM message WHERE account = ? AND removalID IS NULL ORDER BY id", account) { row in
            let stored = StoredMessage(row: row)
            try body(Seen(value: stored.message, seenAt: stored.versionAt))
        }
    }

    static func edits(_ db: Database, _ account: AccountID, _ body: (ReplacedText) throws -> Void) throws {
        let sql = """
            SELECT message.chatID, message.stanzaID, edit.text, edit.replacedAt
            FROM edit JOIN message ON message.id = edit.messageID
            WHERE message.account = ? AND message.removalID IS NULL ORDER BY edit.id
            """
        try forEach(db, sql, account) { row in
            let key = MessageKey(chatID: row["chatID"], stanzaID: row["stanzaID"])
            let replacedAt = Date(timeIntervalSinceReferenceDate: row["replacedAt"])
            try body(ReplacedText(key: key, text: row["text"], replacedAt: replacedAt))
        }
    }

    /// Removed reactions are included, so an import knows they were removed.
    static func reactions(_ db: Database, _ account: AccountID, _ body: (Seen<Reaction>) throws -> Void) throws {
        let sql = """
            SELECT * FROM reaction WHERE account = ? AND NOT EXISTS (
                SELECT 1 FROM message WHERE message.account = reaction.account AND message.chatID = reaction.chatID
                    AND message.stanzaID = reaction.stanzaID AND removalID IS NOT NULL)
            """
        try forEach(db, sql, account) { row in
            let key = MessageKey(chatID: row["chatID"], stanzaID: row["stanzaID"])
            let reaction = Reaction(
                message: key, senderID: row["senderID"], senderName: row["senderName"], emoji: row["emoji"],
                sentAt: Date(stored: row["sentAt"]), isVote: row["isVote"])
            try body(Seen(value: reaction, seenAt: Date(timeIntervalSinceReferenceDate: row["seenAt"])))
        }
    }

    static func account(_ db: Database, _ account: AccountID) throws -> (label: String?, lastBackupAt: Date?) {
        let row = try Row.fetchOne(db, sql: "SELECT label, lastBackupAt FROM account WHERE id = ?", arguments: [account.rawValue])
        return (row?["label"], Date(stored: row?["lastBackupAt"]))
    }

    /// Keeps a label already set here, and the later of the two backup dates.
    static func restoreAccount(_ db: Database, _ account: AccountID, label: String?, lastBackupAt: Date?) throws {
        try MergeWriter(db: db, account: account).ensureAccount()
        let date = lastBackupAt?.timeIntervalSinceReferenceDate
        try db.execute(
            sql: """
                UPDATE account SET label = COALESCE(label, ?),
                    lastBackupAt = NULLIF(MAX(COALESCE(lastBackupAt, -1e18), COALESCE(?, -1e18)), -1e18)
                WHERE id = ?
                """,
            arguments: [label, date, account.rawValue])
    }
}
