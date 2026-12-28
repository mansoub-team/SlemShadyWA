import Foundation
import GRDB

enum MediaQueries {
    /// A file that failed this often is not asked for again; WhatsApp deletes old files from its servers.
    static let attemptLimit = 5
    private static let day = 86_400.0

    /// Newest first, so recent files are saved before they expire.
    /// A failed file waits 1, 4, 9, then 16 days: in the Mac app it may be there once the user has opened it.
    static func wanted(_ db: Database, account: AccountID, kinds: Set<MessageKind>, limit: Int, now: Date) throws -> [MediaRequest] {
        guard !kinds.isEmpty else { return [] }
        let marks = databaseQuestionMarks(count: kinds.count)
        var arguments: StatementArguments = [account.rawValue]
        arguments += StatementArguments(kinds.map(\.rawValue).sorted())
        arguments += [attemptLimit, now.timeIntervalSinceReferenceDate, day, max(limit, 0)]
        let rows = try Row.fetchAll(db, sql: """
            SELECT message.id, \(StoredMessage.columns) FROM message
            LEFT JOIN mediaAttempt ON mediaAttempt.messageID = message.id
            WHERE account = ? AND kind IN (\(marks)) AND hasMedia AND archivedPath IS NULL AND removalID IS NULL
                AND (mediaAttempt.messageID IS NULL OR (mediaAttempt.attempts < ?
                    AND ? - mediaAttempt.lastAt >= ? * mediaAttempt.attempts * mediaAttempt.attempts))
            ORDER BY sortAt DESC, message.id DESC LIMIT ?
            """, arguments: arguments)
        return rows.compactMap { row in
            let message = StoredMessage(row: row).message
            guard let media = message.media else { return nil }
            return MediaRequest(
                id: row["id"], key: message.key, isFromMe: message.isFromMe, senderID: message.senderID,
                kind: message.kind, media: media, sentAt: message.sentAt)
        }
    }

    static func saved(_ db: Database, id: Int64, path: String) throws {
        try db.execute(sql: "UPDATE message SET archivedPath = ? WHERE id = ? AND removalID IS NULL", arguments: [path, id])
        try db.execute(sql: "DELETE FROM mediaAttempt WHERE messageID = ?", arguments: [id])
    }

    static func failed(_ db: Database, id: Int64, reason: String, at date: Date) throws {
        try db.execute(sql: """
            INSERT INTO mediaAttempt (messageID, attempts, lastAt, reason) VALUES (?, 1, ?, ?)
            ON CONFLICT (messageID) DO UPDATE SET attempts = attempts + 1, lastAt = excluded.lastAt, reason = excluded.reason
            """, arguments: [id, date.timeIntervalSinceReferenceDate, reason])
    }

    private static let unreadPictures = """
        FROM message LEFT JOIN mediaText ON mediaText.messageID = message.id
        WHERE kind = 'image' AND archivedPath IS NOT NULL AND removalID IS NULL AND mediaText.messageID IS NULL
        """

    static func unreadCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) \(unreadPictures)") ?? 0
    }

    static func unread(_ db: Database, limit: Int) throws -> [PictureToRead] {
        try Row.fetchAll(db, sql: """
            SELECT message.id, archivedPath \(unreadPictures)
            ORDER BY sortAt DESC, message.id DESC LIMIT ?
            """, arguments: [max(limit, 0)]).map { PictureToRead(id: $0["id"], path: $0["archivedPath"]) }
    }

    /// An empty text is stored too: it means the picture was read and has no words.
    static func saveText(_ db: Database, id: Int64, text: String, at date: Date) throws {
        try db.execute(
            sql: "INSERT OR REPLACE INTO mediaText (messageID, text, readAt) VALUES (?, ?, ?)",
            arguments: [id, text, date.timeIntervalSinceReferenceDate])
        try db.execute(sql: "DELETE FROM mediaSearch WHERE rowid = ?", arguments: [id])
        let body = SearchText.indexed(text)
        guard !body.isEmpty else { return }
        try db.execute(sql: "INSERT INTO mediaSearch (rowid, body) VALUES (?, ?)", arguments: [id, body])
    }
}
