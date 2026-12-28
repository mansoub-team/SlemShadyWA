import GRDB

/// Dates are stored as seconds since 2001 so that they come back bit for bit.
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: directoryTables)
            try db.execute(sql: messageTables)
            try db.execute(sql: runTable)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: upkeepTables)
            try indexMessagesAgain(db)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: voteTables)
            try db.execute(sql: changeTable)
            try indexMessagesAgain(db)
            try indexPicturesAgain(db)
        }
        return migrator
    }

    private static let directoryTables = """
        CREATE TABLE account (id TEXT PRIMARY KEY, label TEXT, lastBackupAt DOUBLE);
        CREATE TABLE contact (
            account TEXT NOT NULL, id TEXT NOT NULL, phone TEXT, name TEXT, seenAt DOUBLE NOT NULL,
            PRIMARY KEY (account, id)
        ) WITHOUT ROWID;
        CREATE INDEX contactPhone ON contact (account, phone);
        CREATE TABLE chat (
            account TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL,
            isArchived BOOLEAN NOT NULL, seenAt DOUBLE NOT NULL,
            PRIMARY KEY (account, id)
        ) WITHOUT ROWID;
        """

    /// `sortAt` repeats `sentAt` with a very old value for "no date", so one index serves all paging.
    private static let messageTables = """
        CREATE TABLE message (
            id INTEGER PRIMARY KEY, account TEXT NOT NULL, chatID TEXT NOT NULL, stanzaID TEXT NOT NULL,
            senderID TEXT, senderName TEXT, isFromMe BOOLEAN NOT NULL, sentAt DOUBLE, sortAt DOUBLE NOT NULL,
            kind TEXT NOT NULL, sourceType TEXT NOT NULL, text TEXT,
            hasMedia BOOLEAN NOT NULL, mimeType TEXT, fileName TEXT, byteCount INTEGER, duration DOUBLE, archivedPath TEXT,
            quotedStanzaID TEXT, quotedText TEXT, isForwarded BOOLEAN NOT NULL, isStarred BOOLEAN NOT NULL,
            isEdited BOOLEAN NOT NULL, isDeletedAtSource BOOLEAN NOT NULL, versionAt DOUBLE NOT NULL, confirmedAt DOUBLE NOT NULL, vanishedAt DOUBLE,
            UNIQUE (account, chatID, stanzaID)
        );
        CREATE INDEX messageOrder ON message (account, chatID, sortAt, id);
        CREATE TABLE edit (
            id INTEGER PRIMARY KEY, messageID INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
            text TEXT NOT NULL, replacedAt DOUBLE NOT NULL
        );
        CREATE INDEX editMessage ON edit (messageID);
        CREATE TABLE reaction (
            account TEXT NOT NULL, chatID TEXT NOT NULL, stanzaID TEXT NOT NULL, senderID TEXT NOT NULL,
            senderName TEXT, emoji TEXT NOT NULL, sentAt DOUBLE, seenAt DOUBLE NOT NULL,
            PRIMARY KEY (account, chatID, stanzaID, senderID)
        ) WITHOUT ROWID;
        CREATE VIRTUAL TABLE messageSearch USING fts5(body, tokenize = 'unicode61 remove_diacritics 2', prefix = '2 3');
        """

    /// `caughtUpAt` is the last sync that WhatsApp was up to date for; `lastBackupAt` counts every finished one.
    /// `mode` is the user's decision about a number. `removalID` marks a message the user deleted here.
    /// `messageMark` remembers the highest row ID ever deleted: a row ID is never used twice, so a place kept in
    /// "what is new" stays right after the newest row is folded into another.
    private static let upkeepTables = """
        ALTER TABLE account ADD COLUMN mode TEXT NOT NULL DEFAULT 'ask';
        ALTER TABLE account ADD COLUMN caughtUpAt DOUBLE;
        CREATE TABLE removal (
            id INTEGER PRIMARY KEY AUTOINCREMENT, account TEXT NOT NULL, chatID TEXT, before DOUBLE,
            removedAt DOUBLE NOT NULL, messages INTEGER NOT NULL, erasedAt DOUBLE
        );
        ALTER TABLE message ADD COLUMN removalID INTEGER;
        CREATE INDEX messageRemoval ON message (removalID) WHERE removalID IS NOT NULL;
        CREATE INDEX messageMedia ON message (account, kind, sortAt) WHERE hasMedia;
        CREATE TABLE mediaAttempt (
            messageID INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,
            attempts INTEGER NOT NULL, lastAt DOUBLE NOT NULL, reason TEXT NOT NULL
        );
        CREATE TABLE mediaText (
            messageID INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE, text TEXT NOT NULL, readAt DOUBLE NOT NULL
        );
        CREATE VIRTUAL TABLE mediaSearch USING fts5(body, tokenize = 'unicode61 remove_diacritics 2', prefix = '2 3');
        CREATE TABLE messageMark (id INTEGER NOT NULL);
        INSERT INTO messageMark (id) VALUES (0);
        CREATE TRIGGER messageDeleted AFTER DELETE ON message BEGIN UPDATE messageMark SET id = max(id, OLD.id); END;
        CREATE INDEX messageTime ON message (sortAt);
        """

    /// `mappingVersion` is how the number's messages were last read as a whole; see `SourceReader`.
    /// An album is only the frame around its pictures, which are messages of their own.
    private static let voteTables = """
        ALTER TABLE account ADD COLUMN mappingVersion INTEGER NOT NULL DEFAULT 0;
        CREATE TABLE newReaction (
            account TEXT NOT NULL, chatID TEXT NOT NULL, stanzaID TEXT NOT NULL, senderID TEXT NOT NULL,
            isVote BOOLEAN NOT NULL DEFAULT 0, senderName TEXT, emoji TEXT NOT NULL, sentAt DOUBLE, seenAt DOUBLE NOT NULL,
            PRIMARY KEY (account, chatID, stanzaID, senderID, isVote)
        ) WITHOUT ROWID;
        INSERT INTO newReaction (account, chatID, stanzaID, senderID, senderName, emoji, sentAt, seenAt)
            SELECT account, chatID, stanzaID, senderID, senderName, emoji, sentAt, seenAt FROM reaction;
        DROP TABLE reaction;
        ALTER TABLE newReaction RENAME TO reaction;
        DELETE FROM mediaAttempt WHERE messageID IN (SELECT id FROM message WHERE sourceType = 'album');
        UPDATE message SET kind = 'system', hasMedia = 0, mimeType = NULL, fileName = NULL, byteCount = NULL, duration = NULL
            WHERE sourceType = 'album' AND archivedPath IS NULL;
        """

    /// What happened to a message after it was archived, in the order it was noticed, for "what is new".
    private static let changeTable = """
        CREATE TABLE change (
            id INTEGER PRIMARY KEY AUTOINCREMENT, messageID INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
            isDeletion BOOLEAN NOT NULL
        );
        CREATE INDEX changeMessage ON change (messageID);
        """

    private static let indexBatch = 2_000

    /// Version 2 folds Arabic and Persian digits; version 3 adds the word without "the" and numbers without commas.
    private static func indexMessagesAgain(_ db: Database) throws {
        try indexAgain(db, "messageSearch", rows: "SELECT id, text, fileName FROM message")
    }

    private static func indexPicturesAgain(_ db: Database) throws {
        try indexAgain(db, "mediaSearch", rows: "SELECT messageID AS id, text, NULL AS fileName FROM mediaText")
    }

    private static func indexAgain(_ db: Database, _ table: String, rows query: String) throws {
        try db.execute(sql: "DELETE FROM \(table)")
        let insert = try db.makeStatement(sql: "INSERT INTO \(table) (rowid, body) VALUES (?, ?)")
        var last: Int64 = 0
        while true {
            // A batch at a time, so that a large archive is never held in memory at once.
            let rows = try Row.fetchAll(
                db, sql: "SELECT * FROM (\(query)) WHERE id > ? ORDER BY id LIMIT ?", arguments: [last, indexBatch])
            guard let end = rows.last else { return }
            for row in rows {
                let words = [row["text"] as String?, row["fileName"] as String?].compactMap { $0 }.joined(separator: "\n")
                let body = SearchText.indexed(words)
                if !body.isEmpty { try insert.execute(arguments: [row["id"] as Int64, body]) }
            }
            last = end["id"]
        }
    }

    private static let runTable = """
        CREATE TABLE run (
            id INTEGER PRIMARY KEY, account TEXT NOT NULL, sourceID TEXT NOT NULL,
            startedAt DOUBLE NOT NULL, finishedAt DOUBLE,
            added INTEGER NOT NULL DEFAULT 0, updated INTEGER NOT NULL DEFAULT 0,
            keptAfterDeletion INTEGER NOT NULL DEFAULT 0, error TEXT
        );
        """
}
