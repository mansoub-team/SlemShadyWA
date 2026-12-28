import Foundation
import GRDB

enum SearchQueries {
    /// Newest first, in message text and in the words read from pictures.
    /// `CROSS JOIN` makes SQLite start from the text indexes.
    static func run(
        _ db: Database, query: String, account: AccountID?, chatID: String? = nil, from: Date? = nil, to: Date? = nil,
        limit: Int
    ) throws -> [SearchHit] {
        guard limit > 0, let expression = SearchText.matchExpression(for: query) else { return [] }
        var filter = ""
        var arguments: StatementArguments = [expression, expression]
        if let account {
            filter = "AND message.account = ?"
            arguments += [account.rawValue]
        }
        if let chatID {
            filter += " AND message.chatID = ?"
            arguments += [chatID]
        }
        if let from {
            filter += " AND message.sentAt >= ?"
            arguments += [from.timeIntervalSinceReferenceDate]
        }
        if let to {
            filter += " AND message.sentAt < ?"
            arguments += [to.timeIntervalSinceReferenceDate]
        }
        arguments += [limit]
        let rows = try Row.fetchAll(db, sql: """
            SELECT message.* FROM (
                SELECT rowid AS hit FROM messageSearch WHERE messageSearch MATCH ?
                UNION SELECT rowid FROM mediaSearch WHERE mediaSearch MATCH ?
            ) CROSS JOIN message ON message.id = hit
            WHERE message.removalID IS NULL \(filter)
            ORDER BY message.sortAt DESC, message.id DESC LIMIT ?
            """, arguments: arguments)
        var names = NameDirectory(db: db)
        return try rows.compactMap { try hit(db, $0, &names) }
    }

    /// One message by its row; `nil` when there is none or the user deleted it here.
    static func message(_ db: Database, rowID: Int64) throws -> SearchHit? {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT * FROM message WHERE id = ? AND removalID IS NULL", arguments: [rowID]) else { return nil }
        var names = NameDirectory(db: db)
        return try hit(db, row, &names)
    }

    private static func hit(_ db: Database, _ row: Row, _ names: inout NameDirectory) throws -> SearchHit? {
        guard let owner = AccountID(rawValue: row["account"]) else { return nil }
        let message = try ArchiveQueries.archived(db, row: row, names: &names)
        let chat = try ArchiveQueries.chat(db, account: owner.rawValue, id: message.message.key.chatID, names: &names)
        return SearchHit(account: owner, chat: chat, message: message)
    }
}
