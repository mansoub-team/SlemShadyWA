import Foundation
import GRDB

/// Writes one batch for one account. Runs inside the caller's transaction.
struct MergeWriter {
    let db: Database
    let account: AccountID

    func apply(_ batch: VersionedBatch) throws -> MergeResult {
        try ensureAccount()
        for contact in batch.contacts { try upsert(contact) }
        // A number learnt now, or earlier, moves what was archived under the private ID before anything is merged.
        try joinPhoneChats()
        let batch = try underPhones(batch)
        for chat in batch.chats { try upsert(chat) }
        let result = try applyMessages(batch.messages)
        for edit in batch.edits { try restore(edit) }
        for reaction in batch.reactions { try upsert(reaction) }
        return result
    }

    func ensureAccount() throws {
        try db.cachedStatement(sql: "INSERT OR IGNORE INTO account (id) VALUES (?)")
            .execute(arguments: [account.rawValue])
    }

    private func applyMessages(_ messages: [Seen<Message>]) throws -> MergeResult {
        var result = MergeResult()
        var knownChats: Set<String> = []
        let unique = MessageMerger.deduplicated(messages.map { (message: $0.value, seenAt: $0.seenAt) })
        for (message, seenAt) in unique {
            if knownChats.insert(message.key.chatID).inserted { try ensureChat(message.key.chatID) }
            if let (rowID, existing, isRemoved) = try find(message.key) {
                // What the user deleted here stays deleted, even though WhatsApp still has it.
                if isRemoved { continue }
                result = result + (try update(rowID, existing: existing, incoming: message, seenAt: seenAt))
            } else {
                try insert(message, seenAt: seenAt)
                result.added += 1
            }
        }
        return result
    }

    private func find(_ key: MessageKey) throws -> (Int64, StoredMessage, isRemoved: Bool)? {
        let statement = try db.cachedStatement(
            sql: "SELECT id, removalID, \(StoredMessage.columns) FROM message WHERE account = ? AND chatID = ? AND stanzaID = ?")
        guard let row = try Row.fetchOne(statement, arguments: [account.rawValue, key.chatID, key.stanzaID]) else {
            return nil
        }
        return (row["id"], StoredMessage(row: row), row["removalID"] as Int64? != nil)
    }

    private func insert(_ message: Message, seenAt: Date) throws {
        var message = message
        if message.kind == .deleted { message.isDeletedAtSource = true }
        let stored = StoredMessage(message: message, seenAt: seenAt)
        let marks = databaseQuestionMarks(count: StoredMessage.columnCount)
        try db.cachedStatement(sql: """
            INSERT INTO message (id, \(StoredMessage.columns))
            VALUES (max(coalesce((SELECT max(id) FROM message), 0), (SELECT id FROM messageMark)) + 1, \(marks))
            """)
            .execute(arguments: stored.arguments(account: account))
        try index(db.lastInsertedRowID, body: stored.searchBody)
    }

    private func update(_ rowID: Int64, existing: StoredMessage, incoming: Message, seenAt: Date) throws -> MergeResult {
        let outcome = MessageMerger.merge(existing: existing, incoming: incoming, seenAt: seenAt)
        var addedHistory = false
        if let previous = outcome.previousText {
            let isOlder = seenAt < existing.versionAt
            addedHistory = try addEdit(rowID, text: previous.text, at: previous.replacedAt, unlessKnown: isOlder)
            if !isOlder { try noteChange(rowID, isDeletion: false) }
        }
        if outcome.merged != existing {
            let marks = databaseQuestionMarks(count: StoredMessage.columnCount)
            var arguments = outcome.merged.arguments(account: account)
            arguments += [rowID]
            try db.cachedStatement(sql: "UPDATE message SET (\(StoredMessage.columns)) = (\(marks)) WHERE id = ?")
                .execute(arguments: arguments)
            if outcome.merged.searchBody != existing.searchBody { try index(rowID, body: outcome.merged.searchBody) }
        }
        if outcome.newlyDeleted {
            try noteChange(rowID, isDeletion: true)
            return MergeResult(keptAfterDeletion: 1)
        }
        // Takes back the count from the earlier batch, so the run's total stays right.
        if outcome.restored {
            try db.cachedStatement(sql: "DELETE FROM change WHERE messageID = ? AND isDeletion").execute(arguments: [rowID])
            return MergeResult(keptAfterDeletion: -1)
        }
        let changed = addedHistory || outcome.merged.message != existing.message
        return MergeResult(updated: changed ? 1 : 0)
    }

    private func noteChange(_ rowID: Int64, isDeletion: Bool) throws {
        try db.cachedStatement(sql: "INSERT INTO change (messageID, isDeletion) VALUES (?, ?)")
            .execute(arguments: [rowID, isDeletion])
    }

    func index(_ rowID: Int64, body: String) throws {
        try db.cachedStatement(sql: "DELETE FROM messageSearch WHERE rowid = ?").execute(arguments: [rowID])
        guard !body.isEmpty else { return }
        try db.cachedStatement(sql: "INSERT INTO messageSearch (rowid, body) VALUES (?, ?)")
            .execute(arguments: [rowID, body])
    }

    /// Returns whether a history entry was written.
    func addEdit(_ rowID: Int64, text: String, at date: Date, unlessKnown: Bool) throws -> Bool {
        if unlessKnown {
            let known = try db.cachedStatement(sql: "SELECT 1 FROM edit WHERE messageID = ? AND text = ?")
            if try Row.fetchOne(known, arguments: [rowID, text]) != nil { return false }
        }
        try db.cachedStatement(sql: "INSERT INTO edit (messageID, text, replacedAt) VALUES (?, ?, ?)")
            .execute(arguments: [rowID, text, date.timeIntervalSinceReferenceDate])
        return true
    }

    /// An imported history entry. Skipped when this exact one is already there.
    private func restore(_ edit: ReplacedText) throws {
        guard let (rowID, _, isRemoved) = try find(edit.key), !isRemoved else { return }
        let at = edit.replacedAt.timeIntervalSinceReferenceDate
        let known = try db.cachedStatement(sql: "SELECT 1 FROM edit WHERE messageID = ? AND text = ? AND replacedAt = ?")
        guard try Row.fetchOne(known, arguments: [rowID, edit.text, at]) == nil else { return }
        _ = try addEdit(rowID, text: edit.text, at: edit.replacedAt, unlessKnown: false)
    }
}
