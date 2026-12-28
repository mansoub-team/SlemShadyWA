import Foundation
import GRDB

/// Moves one chat into another that turned out to be the same person. A message held by both is kept
/// once, with what either copy had, and stays deleted when the user deleted either copy.
struct ChatJoin {
    let writer: MergeWriter
    let from: String
    let to: String

    private var db: Database { writer.db }
    private var account: String { writer.account.rawValue }

    private struct Copy {
        var rowID: Int64
        var removalID: Int64?
        var stored: StoredMessage
    }

    /// The removals whose messages changed, and those made to erase a copy of an erased message.
    private struct Removals {
        var touched: Set<Int64> = []
        var replacements: [Int64: Int64] = [:]
    }

    func run() throws {
        try moveChat()
        try db.execute(
            sql: "UPDATE message SET senderID = ? WHERE account = ? AND chatID = ? AND senderID = ?",
            arguments: [to, account, from, from])
        var removals = Removals()
        let twins = try Row.fetchAll(db, sql: """
            SELECT a.id AS one, b.id AS other FROM message AS a
            JOIN message AS b ON b.account = a.account AND b.chatID = ? AND b.stanzaID = a.stanzaID
            WHERE a.account = ? AND a.chatID = ?
            """, arguments: [to, account, from])
        for twin in twins { try fold(twin["one"], twin["other"], &removals) }
        for table in ["message", "removal"] {
            try db.execute(
                sql: "UPDATE \(table) SET chatID = ? WHERE account = ? AND chatID = ?", arguments: [to, account, from])
        }
        try moveReactions()
        try recount(removals.touched)
        try db.execute(sql: "DELETE FROM chat WHERE account = ? AND id = ?", arguments: [account, from])
    }

    private func moveChat() throws {
        try writer.ensureChat(to)
        guard let row = try Row.fetchOne(
            db, sql: "SELECT kind, name, isArchived, seenAt FROM chat WHERE account = ? AND id = ?",
            arguments: [account, from]) else { return }
        let seenAt: Double = row["seenAt"]
        // A placeholder has nothing to hand over.
        guard seenAt != StoredMessage.undatedSortKey else { return }
        let name: String = row["name"]
        let chat = Chat(
            id: to, kind: ChatKind(rawValue: row["kind"]) ?? .other,
            name: name == WhatsAppID.user(from) ? "" : name, isArchived: row["isArchived"])
        try writer.upsert(Seen(value: chat, seenAt: Date(timeIntervalSinceReferenceDate: seenAt)))
    }

    private func copy(_ rowID: Int64) throws -> Copy? {
        let row = try Row.fetchOne(
            db, sql: "SELECT id, removalID, \(StoredMessage.columns) FROM message WHERE id = ?", arguments: [rowID])
        return row.map { Copy(rowID: $0["id"], removalID: $0["removalID"], stored: StoredMessage(row: $0)) }
    }

    /// The richer row stays; the other one's history and bookkeeping go over to it.
    private func fold(_ one: Int64, _ other: Int64, _ removals: inout Removals) throws {
        guard var kept = try copy(one), var gone = try copy(other) else { return }
        if MessageMerger.richness(gone.stored.message) > MessageMerger.richness(kept.stored.message) {
            swap(&kept, &gone)
        }
        let joined = MessageMerger.joined(kept.stored, gone.stored)
        var merged = joined.merged
        merged.message.key.chatID = to
        let hasFile = merged.message.media?.archivedPath != nil
        let (removalID, isErased) = try mark([kept.removalID, gone.removalID].compactMap { $0 }, hasFile: hasFile, &removals)

        let ids: StatementArguments = [kept.rowID, gone.rowID]
        for table in ["edit", "change"] {
            try db.execute(sql: "UPDATE \(table) SET messageID = ? WHERE messageID = ?", arguments: ids)
        }
        // If the kept row has an empty OCR entry while the gone row has real OCR text, let the real text win.
        try db.execute(sql: """
            DELETE FROM mediaText WHERE messageID = ? AND text = ''
                AND EXISTS (SELECT 1 FROM mediaText WHERE messageID = ? AND text <> '')
            """, arguments: ids)
        for table in ["mediaText", "mediaAttempt"] {
            try db.execute(sql: "UPDATE OR IGNORE \(table) SET messageID = ? WHERE messageID = ?", arguments: ids)
        }
        try PhoneExportSQL.moveSearchRow(db, "mediaSearch", from: gone.rowID, to: kept.rowID)
        for table in ["messageSearch", "mediaSearch"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE rowid = ?", arguments: [gone.rowID])
        }
        try db.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [gone.rowID])

        let marks = databaseQuestionMarks(count: StoredMessage.columnCount)
        var arguments = merged.arguments(account: writer.account)
        arguments += [removalID, kept.rowID]
        try db.execute(
            sql: "UPDATE message SET (\(StoredMessage.columns)) = (\(marks)), removalID = ? WHERE id = ?",
            arguments: arguments)
        if let replaced = joined.replaced {
            _ = try writer.addEdit(kept.rowID, text: replaced.text, at: replaced.at, unlessKnown: true)
        }
        if merged.message.media?.archivedPath != nil {
            try db.execute(sql: "DELETE FROM mediaAttempt WHERE messageID = ?", arguments: [kept.rowID])
        }
        try writer.index(kept.rowID, body: merged.searchBody)
        if isErased {
            try db.execute(
                sql: "DELETE FROM reaction WHERE account = ? AND chatID IN (?, ?) AND stanzaID = ?",
                arguments: [account, from, to, merged.message.key.stanzaID])
            if !hasFile {
                for table in ["messageSearch", "mediaSearch"] {
                    try db.execute(sql: "DELETE FROM \(table) WHERE rowid = ?", arguments: [kept.rowID])
                }
                for table in ["edit", "change", "mediaText", "mediaAttempt"] {
                    try db.execute(sql: "DELETE FROM \(table) WHERE messageID = ?", arguments: [kept.rowID])
                }
                try db.execute(sql: """
                    UPDATE message SET senderID = NULL, senderName = NULL, text = NULL, hasMedia = 0, mimeType = NULL,
                        fileName = NULL, byteCount = NULL, duration = NULL, archivedPath = NULL, quotedStanzaID = NULL,
                        quotedText = NULL WHERE id = ?
                    """, arguments: [kept.rowID])
            }
        }
    }

    /// The removal the joined message belongs to. When one copy was already erased and no file needs unlinking,
    /// keep it in the erased removal directly so it cannot be restored.
    private func mark(_ ids: [Int64], hasFile: Bool, _ removals: inout Removals) throws -> (Int64?, isErased: Bool) {
        removals.touched.formUnion(ids)
        let erased = try ids.first { id in
            try Row.fetchOne(db, sql: "SELECT 1 FROM removal WHERE id = ? AND erasedAt IS NOT NULL", arguments: [id]) != nil
        }
        guard let erased else { return (ids.max(), false) }
        if !hasFile { return (erased, true) }
        if let made = removals.replacements[erased] { return (made, true) }
        try db.execute(sql: """
            INSERT INTO removal (account, chatID, before, removedAt, messages)
            SELECT account, chatID, before, removedAt, 0 FROM removal WHERE id = ?
            """, arguments: [erased])
        let made = db.lastInsertedRowID
        removals.replacements[erased] = made
        removals.touched.insert(made)
        return (made, true)
    }

    /// Erased removals keep their count; the others count what they still hold.
    private func recount(_ ids: Set<Int64>) throws {
        for id in ids {
            try db.execute(sql: """
                UPDATE removal SET messages = (SELECT COUNT(*) FROM message WHERE removalID = ?)
                WHERE id = ? AND erasedAt IS NULL
                """, arguments: [id, id])
            try db.execute(sql: "DELETE FROM removal WHERE id = ? AND erasedAt IS NULL AND messages = 0", arguments: [id])
        }
    }

    /// One reaction and one vote per sender and message: where both chats have one, the later sighting wins.
    private func moveReactions() throws {
        try db.execute(sql: """
            INSERT INTO reaction (account, chatID, stanzaID, senderID, isVote, senderName, emoji, sentAt, seenAt)
            SELECT account, :to, stanzaID, CASE senderID WHEN :from THEN :to ELSE senderID END, isVote,
                senderName, emoji, sentAt, seenAt
            FROM reaction WHERE account = :account AND chatID = :from
            ON CONFLICT (account, chatID, stanzaID, senderID, isVote) DO UPDATE SET
                senderName = COALESCE(excluded.senderName, senderName), emoji = excluded.emoji,
                sentAt = excluded.sentAt, seenAt = excluded.seenAt
            WHERE excluded.seenAt > reaction.seenAt
            """, arguments: ["account": account, "from": from, "to": to])
        try db.execute(sql: "DELETE FROM reaction WHERE account = ? AND chatID = ?", arguments: [account, from])
    }
}
