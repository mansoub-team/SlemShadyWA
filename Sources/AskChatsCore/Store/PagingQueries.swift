import Foundation
import GRDB

/// Pages are ordered by (sortAt, id), so equal and missing dates still have one fixed order.
struct PageQuery {
    let account: AccountID
    let chatID: String

    enum Range {
        case newest
        case before(ArchivedMessage)
        case from(ArchivedMessage)
    }

    /// Returned in reading order.
    func fetch(_ db: Database, _ range: Range, limit: Int) throws -> [ArchivedMessage] {
        var condition = "account = ? AND chatID = ? AND removalID IS NULL"
        var arguments: StatementArguments = [account.rawValue, chatID]
        var direction = "DESC"
        switch range {
        case .newest:
            break
        case .before(let cursor):
            condition += " AND (sortAt, id) < (?, ?)"
            arguments += [StoredMessage.sortKey(cursor.message.sentAt), cursor.rowID]
        case .from(let cursor):
            condition += " AND (sortAt, id) >= (?, ?)"
            arguments += [StoredMessage.sortKey(cursor.message.sentAt), cursor.rowID]
            direction = "ASC"
        }
        arguments += [max(limit, 0)]
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, \(StoredMessage.columns) FROM message WHERE \(condition)
            ORDER BY sortAt \(direction), id \(direction) LIMIT ?
            """, arguments: arguments)
        var names = NameDirectory(db: db)
        let messages = try ArchiveQueries.archivedBatch(db, account: account.rawValue, chatID: chatID, rows: rows, names: &names)
        return direction == "ASC" ? messages : messages.reversed()
    }

    func around(_ db: Database, _ hit: ArchivedMessage, limit: Int) throws -> [ArchivedMessage] {
        let limit = max(limit, 0)
        var newer = try fetch(db, .from(hit), limit: limit - limit / 2)
        let older = try fetch(db, .before(hit), limit: limit - newer.count)
        if older.count + newer.count < limit {
            newer = try fetch(db, .from(hit), limit: limit - older.count)
        }
        return older + newer
    }
}
