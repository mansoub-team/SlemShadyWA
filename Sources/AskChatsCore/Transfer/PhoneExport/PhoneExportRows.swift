import Foundation
import GRDB

/// How imported messages are marked, so later syncs can recognise them.
enum ImportedMessage {
    static let stanzaPrefix = "export-"
    /// The first ID after every `export-…` one, for index range scans.
    static let stanzaEnd = "export."
    static let chatSuffix = "@askchats"

    /// The source type keeps how precise the time is and whether a file was only mentioned.
    static func sourceType(isToTheMinute: Bool, isOmitted: Bool) -> String {
        "export" + (isToTheMinute ? "-minute" : "-second") + (isOmitted ? "-omitted" : "")
    }

    static func isImported(chatID: String) -> Bool { chatID.hasSuffix(chatSuffix) }
}

/// An archived message, as far as matching needs it.
struct ExportRow {
    var rowID: Int64
    var stanzaID: String
    var probe: ExportProbe
    var hasMedia: Bool
    var archivedPath: String?
    var sourceType: String
    var senderName: String?
    var isEdited: Bool

    var isImported: Bool { stanzaID.hasPrefix(ImportedMessage.stanzaPrefix) }
    var isOmitted: Bool { isImported && sourceType.hasSuffix("-omitted") }

    static let columns = """
        id, stanzaID, sortAt, isFromMe, kind, sourceType, text, hasMedia, byteCount, fileName, archivedPath, \
        isDeletedAtSource, removalID, senderName, isEdited
        """

    init(row: Row) {
        rowID = row["id"]
        senderName = row["senderName"]
        isEdited = row["isEdited"]
        stanzaID = row["stanzaID"]
        hasMedia = row["hasMedia"]
        archivedPath = row["archivedPath"]
        let sourceType: String = row["sourceType"]
        self.sourceType = sourceType
        let kind = MessageKind(rawValue: row["kind"]) ?? .unknown
        var words: String? = row["text"]
        let isImported = stanzaID.hasPrefix(ImportedMessage.stanzaPrefix)
        // The notice that a file was left out is not part of the message's words.
        let isAnyMedia = isImported && sourceType.hasSuffix("-omitted") && kind == .text
        if isAnyMedia { words = words.map { $0.split(separator: "\n").dropFirst().joined(separator: "\n") } }
        probe = ExportProbe(
            time: row["sortAt"], isToTheMinute: isImported && sourceType.contains("-minute"), isFromMe: row["isFromMe"],
            kind: kind, text: ExportText.comparable(words), isAnyMedia: isAnyMedia,
            isDeleted: kind == .deleted || row["isDeletedAtSource"] as Bool, byteCount: row["byteCount"],
            documentName: kind == .document ? (row["fileName"] as String?).map(ExportText.nameKey) : nil,
            fileHash: archivedPath.map { ($0 as NSString).deletingPathExtension },
            isRemoved: row["removalID"] as Int64? != nil)
    }
}

extension ArchiveStore {
    /// Every message of one chat, deleted ones included, so that nothing the user removed comes back.
    func phoneExportRows(account: AccountID, chatID: String) throws -> [ExportRow] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT \(ExportRow.columns) FROM message WHERE account = ? AND chatID = ? ORDER BY sortAt, id
                """, arguments: [account.rawValue, chatID]).map(ExportRow.init(row:))
        }
    }

    /// Applies many media fills in one transaction so large imports do not commit per file.
    func phoneExportApplyFills(_ fills: [(rowID: Int64, message: Message, path: String, replaces: Bool)]) throws -> Int {
        guard !fills.isEmpty else { return 0 }
        return try database.write { db in
            var updated = 0
            for fill in fills {
                if fill.replaces {
                    var text = fill.message.text
                    if text == nil,
                       let old = try String.fetchOne(db, sql: "SELECT text FROM message WHERE id = ? AND removalID IS NULL", arguments: [fill.rowID]) {
                        let caption = old.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
                        if !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = caption }
                    }
                    try db.execute(sql: """
                        UPDATE message SET kind = ?, sourceType = ?, text = ?, hasMedia = 1, mimeType = ?, fileName = ?,
                            byteCount = ?, archivedPath = ? WHERE id = ? AND removalID IS NULL
                        """, arguments: [
                            fill.message.kind.rawValue, fill.message.sourceType, text, fill.message.media?.mimeType,
                            fill.message.media?.fileName, fill.message.media?.byteCount, fill.path, fill.rowID,
                        ])
                    try db.execute(sql: "DELETE FROM mediaAttempt WHERE messageID = ?", arguments: [fill.rowID])
                    try PhoneExportSQL.index(db, rowID: fill.rowID)
                    updated += 1
                } else {
                    try db.execute(sql: "UPDATE message SET archivedPath = ? WHERE id = ? AND removalID IS NULL", arguments: [fill.path, fill.rowID])
                    try db.execute(sql: "DELETE FROM mediaAttempt WHERE messageID = ?", arguments: [fill.rowID])
                }
            }
            return updated
        }
    }

    /// Gives an imported "file left out" message the file a later export brought, keeping any existing caption.
    func phoneExportFill(_ rowID: Int64, with message: Message) throws {
        try database.write { db in
            var text = message.text
            if text == nil,
               let old = try String.fetchOne(db, sql: "SELECT text FROM message WHERE id = ? AND removalID IS NULL", arguments: [rowID]) {
                let caption = old.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().joined(separator: "\n")
                if !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = caption }
            }
            try db.execute(sql: """
                UPDATE message SET kind = ?, sourceType = ?, text = ?, hasMedia = 1, mimeType = ?, fileName = ?,
                    byteCount = ?, archivedPath = ? WHERE id = ? AND removalID IS NULL
                """, arguments: [
                    message.kind.rawValue, message.sourceType, text, message.media?.mimeType,
                    message.media?.fileName, message.media?.byteCount, message.media?.archivedPath, rowID,
                ])
            try db.execute(sql: "DELETE FROM mediaAttempt WHERE messageID = ?", arguments: [rowID])
            try PhoneExportSQL.index(db, rowID: rowID)
        }
    }

    /// Imported messages without a file are not asked for: the export is all there is.
    func phoneExportStopFetching(account: AccountID, chatID: String) throws {
        try database.write { db in
            try db.execute(sql: """
                INSERT OR IGNORE INTO mediaAttempt (messageID, attempts, lastAt, reason)
                SELECT id, ?, ?, 'not in the export' FROM message
                WHERE account = ? AND chatID = ? AND stanzaID >= ? AND stanzaID < ?
                    AND hasMedia AND archivedPath IS NULL AND removalID IS NULL
                """, arguments: [
                    MediaQueries.attemptLimit, Date().timeIntervalSinceReferenceDate, account.rawValue, chatID,
                    ImportedMessage.stanzaPrefix, ImportedMessage.stanzaEnd,
                ])
        }
    }
}

enum PhoneExportSQL {
    static func index(_ db: Database, rowID: Int64) throws {
        guard let row = try Row.fetchOne(db, sql: "SELECT text, fileName FROM message WHERE id = ?", arguments: [rowID])
        else { return }
        let words = [row["text"] as String?, row["fileName"] as String?].compactMap { $0 }.joined(separator: "\n")
        try db.execute(sql: "DELETE FROM messageSearch WHERE rowid = ?", arguments: [rowID])
        let body = SearchText.indexed(words)
        guard !body.isEmpty else { return }
        try db.execute(sql: "INSERT INTO messageSearch (rowid, body) VALUES (?, ?)", arguments: [rowID, body])
    }

    /// Removes an imported copy after handing everything it has to the message that stays.
    static func fold(_ db: Database, copy: Int64, into kept: Int64) throws {
        try db.execute(sql: """
            UPDATE message SET (hasMedia, archivedPath, mimeType, fileName, byteCount) =
                (SELECT 1, c.archivedPath, COALESCE(message.mimeType, c.mimeType),
                        COALESCE(message.fileName, c.fileName), COALESCE(message.byteCount, c.byteCount)
                 FROM message AS c WHERE c.id = :copy)
            WHERE id = :kept AND archivedPath IS NULL
                AND EXISTS (SELECT 1 FROM message WHERE id = :copy AND archivedPath IS NOT NULL)
            """, arguments: ["copy": copy, "kept": kept])
        if db.changesCount > 0 { try db.execute(sql: "DELETE FROM mediaAttempt WHERE messageID = ?", arguments: [kept]) }
        // Words the other source did not record, as for some notes, places, and synced deleted stubs.
        try db.execute(sql: """
            UPDATE message SET text = (SELECT text FROM message WHERE id = :copy)
            WHERE id = :kept AND text IS NULL AND kind IN ('system', 'contact', 'location', 'call', 'deleted')
            """, arguments: ["copy": copy, "kept": kept])
        try moveSearchRow(db, "mediaSearch", from: copy, to: kept)
        try db.execute(sql: "UPDATE OR IGNORE mediaText SET messageID = ? WHERE messageID = ?", arguments: [kept, copy])
        for table in ["edit", "change"] {
            try db.execute(sql: "UPDATE \(table) SET messageID = ? WHERE messageID = ?", arguments: [kept, copy])
        }
        for table in ["messageSearch", "mediaSearch"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE rowid = ?", arguments: [copy])
        }
        try db.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [copy])
        try index(db, rowID: kept)
    }

    static func moveSearchRow(_ db: Database, _ table: String, from: Int64, to: Int64) throws {
        guard try Row.fetchOne(db, sql: "SELECT 1 FROM \(table) WHERE rowid = ?", arguments: [to]) == nil,
              let body = try String.fetchOne(db, sql: "SELECT body FROM \(table) WHERE rowid = ?", arguments: [from])
        else { return }
        try db.execute(sql: "INSERT INTO \(table) (rowid, body) VALUES (?, ?)", arguments: [to, body])
    }

    /// Moves a chat that existed only because of an import into the chat it turned out to be.
    static func move(_ db: Database, account: AccountID, from: String, to: String) throws {
        guard from != to, ImportedMessage.isImported(chatID: from) else { return }
        let writer = MergeWriter(db: db, account: account)
        try writer.ensureChat(to)
        if let row = try Row.fetchOne(
            db, sql: "SELECT kind, name FROM chat WHERE account = ? AND id = ?", arguments: [account.rawValue, from]) {
            let chat = Chat(id: to, kind: ChatKind(rawValue: row["kind"]) ?? .other, name: row["name"])
            // Dated long ago, so anything a sync says about the chat wins.
            try writer.upsert(Seen(value: chat, seenAt: Date(timeIntervalSinceReferenceDate: 0)))
        }
        let twins = try Row.fetchAll(db, sql: """
            SELECT a.id AS copy, b.id AS kept FROM message AS a
            JOIN message AS b ON b.account = a.account AND b.chatID = ? AND b.stanzaID = a.stanzaID
            WHERE a.account = ? AND a.chatID = ?
            """, arguments: [to, account.rawValue, from])
        // The same export imported under both chats.
        for twin in twins { try fold(db, copy: twin["copy"], into: twin["kept"]) }
        for sql in [
            "UPDATE message SET chatID = ? WHERE account = ? AND chatID = ?",
            "UPDATE removal SET chatID = ? WHERE account = ? AND chatID = ?",
        ] {
            try db.execute(sql: sql, arguments: [to, account.rawValue, from])
        }
        try db.execute(sql: "DELETE FROM chat WHERE account = ? AND id = ?", arguments: [account.rawValue, from])
    }
}
