import Foundation
import GRDB

/// Deleting from the archive in two steps: hide now, erase after `Removal.keptFor`.
///
/// Erased messages leave an empty row with their identity, so the next backup does not bring them back.
enum RemovalQueries {
    static func preview(_ db: Database, _ request: RemovalRequest) throws -> RemovalPreview {
        let (condition, arguments) = scope(request)
        let row = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS messages, COUNT(DISTINCT chatID) AS chats, MIN(sentAt) AS oldest, MAX(sentAt) AS newest,
                MAX(id) AS through
            FROM message WHERE \(condition)
            """, arguments: arguments)
        return RemovalPreview(
            chats: row?["chats"] ?? 0, messages: row?["messages"] ?? 0,
            oldest: Date(stored: row?["oldest"]), newest: Date(stored: row?["newest"]), through: row?["through"])
    }

    static func remove(_ db: Database, _ request: RemovalRequest, at date: Date) throws -> Removal? {
        let (condition, arguments) = scope(request)
        try db.execute(
            sql: "INSERT INTO removal (account, chatID, before, removedAt, messages) VALUES (?, ?, ?, ?, 0)",
            arguments: [request.account.rawValue, request.chatID, request.before?.timeIntervalSinceReferenceDate,
                        date.timeIntervalSinceReferenceDate])
        let id = db.lastInsertedRowID
        try db.execute(sql: "UPDATE message SET removalID = ? WHERE \(condition)", arguments: [id] + arguments)
        let count = db.changesCount
        guard count > 0 else {
            try db.execute(sql: "DELETE FROM removal WHERE id = ?", arguments: [id])
            return nil
        }
        try db.execute(sql: "UPDATE removal SET messages = ? WHERE id = ?", arguments: [count, id])
        return Removal(id: id, request: request, messages: count, removedAt: date)
    }

    static func restore(_ db: Database, id: Int64) throws {
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM removal WHERE id = ? AND erasedAt IS NULL", arguments: [id]) != nil else {
            throw StoreError.unknownRemoval(id)
        }
        try db.execute(sql: "UPDATE message SET removalID = NULL WHERE removalID = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM removal WHERE id = ?", arguments: [id])
    }

    static func list(_ db: Database) throws -> [Removal] {
        try Row.fetchAll(db, sql: "SELECT * FROM removal WHERE erasedAt IS NULL ORDER BY removedAt DESC, id DESC").compactMap { row in
            guard let account = AccountID(rawValue: row["account"]) else { return nil }
            let request = RemovalRequest(account: account, chatID: row["chatID"], before: Date(stored: row["before"]))
            return Removal(
                id: row["id"], request: request, messages: row["messages"],
                removedAt: Date(timeIntervalSinceReferenceDate: row["removedAt"]))
        }
    }

    /// Erases what was removed before `date`. Returns the media paths no remaining message uses.
    static func erase(_ db: Database, removedBefore date: Date, now: Date) throws -> [String] {
        let ids = try Int64.fetchAll(
            db, sql: "SELECT id FROM removal WHERE erasedAt IS NULL AND removedAt < ?",
            arguments: [date.timeIntervalSinceReferenceDate])
        var freed: Set<String> = []
        for id in ids {
            let these = "(SELECT id FROM message WHERE removalID = \(id))"
            freed.formUnion(try String.fetchAll(
                db, sql: "SELECT DISTINCT archivedPath FROM message WHERE removalID = ? AND archivedPath IS NOT NULL", arguments: [id]))
            for table in ["messageSearch", "mediaSearch"] { try db.execute(sql: "DELETE FROM \(table) WHERE rowid IN \(these)") }
            for table in ["edit", "change", "mediaText", "mediaAttempt"] { try db.execute(sql: "DELETE FROM \(table) WHERE messageID IN \(these)") }
            try db.execute(sql: """
                DELETE FROM reaction WHERE (account, chatID, stanzaID) IN
                    (SELECT account, chatID, stanzaID FROM message WHERE removalID = \(id))
                """)
            try db.execute(sql: """
                UPDATE message SET senderID = NULL, senderName = NULL, text = NULL, hasMedia = 0, mimeType = NULL,
                    fileName = NULL, byteCount = NULL, duration = NULL, archivedPath = NULL, quotedStanzaID = NULL,
                    quotedText = NULL WHERE removalID = ?
                """, arguments: [id])
            try db.execute(
                sql: "UPDATE removal SET erasedAt = ? WHERE id = ?", arguments: [now.timeIntervalSinceReferenceDate, id])
        }
        return try freed.filter {
            try Row.fetchOne(db, sql: "SELECT 1 FROM message WHERE archivedPath = ? LIMIT 1", arguments: [$0]) == nil
        }
    }

    private static func scope(_ request: RemovalRequest) -> (String, StatementArguments) {
        var condition = "account = ? AND removalID IS NULL"
        var arguments: StatementArguments = [request.account.rawValue]
        if let chatID = request.chatID {
            condition += " AND chatID = ?"
            arguments += [chatID]
        }
        if let before = request.before {
            condition += " AND sentAt < ?"
            arguments += [before.timeIntervalSinceReferenceDate]
        }
        if let through = request.through {
            condition += " AND id <= ?"
            arguments += [through]
        }
        return (condition, arguments)
    }
}
