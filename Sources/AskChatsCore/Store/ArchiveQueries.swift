import Foundation
import GRDB

/// Read queries. Each runs inside the caller's read.
enum ArchiveQueries {
    static func accounts(_ db: Database) throws -> [AccountSummary] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, label, lastBackupAt, caughtUpAt, mode,
                (SELECT COUNT(DISTINCT chatID) FROM message WHERE account = account.id AND removalID IS NULL) AS chatCount,
                (SELECT COUNT(*) FROM message WHERE account = account.id AND removalID IS NULL) AS messageCount
            FROM account ORDER BY id
            """)
        return rows.compactMap { row in
            guard let id = AccountID(rawValue: row["id"]) else { return nil }
            return AccountSummary(
                id: id, label: row["label"], chatCount: row["chatCount"], messageCount: row["messageCount"],
                lastBackupAt: Date(stored: row["lastBackupAt"]), mode: SyncMode(rawValue: row["mode"]) ?? .ask,
                caughtUpAt: Date(stored: row["caughtUpAt"]))
        }
    }

    static func chats(_ db: Database, account: AccountID, nameFilter: String) throws -> [ChatSummary] {
        let rows = try Row.fetchAll(db, sql: """
            WITH counts AS (
                SELECT chatID, COUNT(*) AS total FROM message WHERE account = :account AND removalID IS NULL GROUP BY chatID)
            SELECT chat.id, chat.kind, chat.name, chat.isArchived, counts.total,
                last.kind AS lastKind, last.text, last.fileName, last.sentAt
            FROM counts
            JOIN chat ON chat.account = :account AND chat.id = counts.chatID
            JOIN message AS last ON last.id = (
                SELECT id FROM message WHERE account = :account AND chatID = counts.chatID AND removalID IS NULL
                ORDER BY sortAt DESC, id DESC LIMIT 1)
            ORDER BY last.sortAt DESC, last.id DESC
            """, arguments: ["account": account.rawValue])
        var names = NameDirectory(db: db)
        let wanted = SearchText.normalize(nameFilter.trimmingCharacters(in: .whitespacesAndNewlines))
        return try rows.compactMap { row in
            let id: String = row["id"]
            let name = try names.chatName(account: account.rawValue, id: id, stored: row["name"])
            guard wanted.isEmpty || SearchText.normalize(name).contains(wanted) else { return nil }
            let chat = Chat(id: id, kind: ChatKind(rawValue: row["kind"]) ?? .other, name: name, isArchived: row["isArchived"])
            let kind = MessageKind(rawValue: row["lastKind"]) ?? .unknown
            return ChatSummary(
                chat: chat, messageCount: row["total"], lastMessageAt: Date(stored: row["sentAt"]),
                lastMessagePreview: MessagePreview.text(kind: kind, text: row["text"], fileName: row["fileName"]))
        }
    }

    static func chat(_ db: Database, account: String, id: String, names: inout NameDirectory) throws -> Chat {
        let statement = try db.cachedStatement(sql: "SELECT kind, name, isArchived FROM chat WHERE account = ? AND id = ?")
        let row = try Row.fetchOne(statement, arguments: [account, id])
        let name = try names.chatName(account: account, id: id, stored: row?["name"] ?? "")
        let kind = (row?["kind"] as String?).flatMap(ChatKind.init(rawValue:)) ?? .guessed(from: id)
        return Chat(id: id, kind: kind, name: name, isArchived: row?["isArchived"] ?? false)
    }

    /// Loads reactions for a batch of messages in one chat in a single query, avoiding N+1 queries on every page.
    static func archivedBatch(
        _ db: Database, account: String, chatID: String, rows: [Row], names: inout NameDirectory
    ) throws -> [ArchivedMessage] {
        guard !rows.isEmpty else { return [] }
        let items: [(rowID: Int64, message: Message)] = try rows.map { row in
            var message = StoredMessage(row: row).message
            if message.senderName == nil, let sender = message.senderID {
                message.senderName = try names.senderName(account: account, id: sender)
            }
            return (row["id"], message)
        }
        let stanzaIDs = Array(Set(items.map(\.message.key.stanzaID)))
        var reactionsByStanza: [String: [Reaction]] = [:]
        // SQLite variable limit is generous, chunk at 500 to stay well under any limit.
        for start in stride(from: 0, to: stanzaIDs.count, by: 500) {
            let chunk = Array(stanzaIDs[start..<min(start + 500, stanzaIDs.count)])
            let marks = databaseQuestionMarks(count: chunk.count)
            var args: StatementArguments = [account, chatID]
            args += StatementArguments(chunk)
            let reactionRows = try Row.fetchAll(db, sql: """
                SELECT stanzaID, senderID, senderName, emoji, sentAt, isVote FROM reaction
                WHERE account = ? AND chatID = ? AND stanzaID IN (\(marks)) AND emoji <> ''
                ORDER BY sentAt, senderID
                """, arguments: args)
            for reaction in reactionRows {
                let stanzaID: String = reaction["stanzaID"]
                let sender: String = reaction["senderID"]
                var name: String? = reaction["senderName"]
                if name == nil { name = try names.senderName(account: account, id: sender) }
                reactionsByStanza[stanzaID, default: []].append(Reaction(
                    message: MessageKey(chatID: chatID, stanzaID: stanzaID), senderID: sender, senderName: name,
                    emoji: reaction["emoji"], sentAt: Date(stored: reaction["sentAt"]), isVote: reaction["isVote"]))
            }
        }
        return items.map { ArchivedMessage(rowID: $0.rowID, message: $0.message, reactions: reactionsByStanza[$0.message.key.stanzaID] ?? []) }
    }

    /// Adds reactions and fills in sender names the source did not give.
    static func archived(_ db: Database, row: Row, names: inout NameDirectory) throws -> ArchivedMessage {
        let account: String = row["account"]
        var message = StoredMessage(row: row).message
        if message.senderName == nil, let sender = message.senderID {
            message.senderName = try names.senderName(account: account, id: sender)
        }
        let statement = try db.cachedStatement(sql: """
            SELECT senderID, senderName, emoji, sentAt, isVote FROM reaction
            WHERE account = ? AND chatID = ? AND stanzaID = ? AND emoji <> '' ORDER BY sentAt, senderID
            """)
        let rows = try Row.fetchAll(statement, arguments: [account, message.key.chatID, message.key.stanzaID])
        let reactions = try rows.map { reaction in
            let sender: String = reaction["senderID"]
            var name: String? = reaction["senderName"]
            if name == nil { name = try names.senderName(account: account, id: sender) }
            return Reaction(
                message: message.key, senderID: sender, senderName: name, emoji: reaction["emoji"],
                sentAt: Date(stored: reaction["sentAt"]), isVote: reaction["isVote"])
        }
        return ArchivedMessage(rowID: row["id"], message: message, reactions: reactions)
    }
}
