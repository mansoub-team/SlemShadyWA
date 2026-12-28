import Foundation
import GRDB

public struct MergeResult: Sendable, Hashable, Codable {
    public var added = 0
    public var updated = 0
    /// Archived messages now deleted in WhatsApp; their content was kept.
    public var keptAfterDeletion = 0
    public init(added: Int = 0, updated: Int = 0, keptAfterDeletion: Int = 0) {
        self.added = added; self.updated = updated; self.keptAfterDeletion = keptAfterDeletion
    }
    public static func + (a: Self, b: Self) -> Self {
        Self(added: a.added + b.added, updated: a.updated + b.updated, keptAfterDeletion: a.keptAfterDeletion + b.keptAfterDeletion)
    }
}

public struct AccountSummary: Identifiable, Hashable, Sendable {
    public var id: AccountID
    public var label: String?
    public var chatCount: Int
    public var messageCount: Int
    public var lastBackupAt: Date?
    public var mode: SyncMode
    /// The last sync that had everything WhatsApp had. Older than `lastBackupAt` when WhatsApp was still receiving.
    public var caughtUpAt: Date?

    public init(
        id: AccountID, label: String?, chatCount: Int, messageCount: Int, lastBackupAt: Date?, mode: SyncMode = .ask,
        caughtUpAt: Date? = nil
    ) {
        self.id = id; self.label = label; self.chatCount = chatCount
        self.messageCount = messageCount; self.lastBackupAt = lastBackupAt; self.mode = mode
        self.caughtUpAt = caughtUpAt
    }
}

public struct ChatSummary: Identifiable, Hashable, Sendable {
    public var chat: Chat
    public var messageCount: Int
    public var lastMessageAt: Date?
    public var lastMessagePreview: String?
    public var id: String { chat.id }

    public init(chat: Chat, messageCount: Int, lastMessageAt: Date?, lastMessagePreview: String?) {
        self.chat = chat; self.messageCount = messageCount
        self.lastMessageAt = lastMessageAt; self.lastMessagePreview = lastMessagePreview
    }
}

public struct ArchivedMessage: Identifiable, Hashable, Sendable {
    /// Database row, used as the paging cursor together with the date.
    public var rowID: Int64
    public var message: Message
    public var reactions: [Reaction]
    public var id: Int64 { rowID }

    public init(rowID: Int64, message: Message, reactions: [Reaction]) {
        self.rowID = rowID; self.message = message; self.reactions = reactions
    }
}

public struct SearchHit: Identifiable, Hashable, Sendable {
    public var account: AccountID
    public var chat: Chat
    public var message: ArchivedMessage
    public var id: Int64 { message.rowID }

    public init(account: AccountID, chat: Chat, message: ArchivedMessage) {
        self.account = account; self.chat = chat; self.message = message
    }
}

public struct BackupRun: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var account: AccountID
    public var sourceID: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var result: MergeResult
    public var error: String?
}

/// One edited message's earlier text.
public struct MessageVersion: Hashable, Sendable {
    public var text: String
    public var replacedAt: Date
}

public final class ArchiveStore: Sendable {
    let database: any DatabaseWriter

    public init(url: URL) throws { database = try DatabaseSetup.openFile(at: url) }
    /// For tests and demo mode.
    public init(inMemory: Void) throws { database = try DatabaseSetup.openInMemory() }

    public func accounts() throws -> [AccountSummary] { try database.read(ArchiveQueries.accounts) }

    public func setLabel(_ label: String?, for account: AccountID) throws {
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        try database.write { db in
            try MergeWriter(db: db, account: account).ensureAccount()
            try db.execute(sql: "UPDATE account SET label = ? WHERE id = ?", arguments: [trimmed, account.rawValue])
        }
    }

    public func merge(_ batch: PullBatch, into account: AccountID, at date: Date) throws -> MergeResult {
        try merge(VersionedBatch(batch, seenAt: date), into: account)
    }

    func merge(_ batch: VersionedBatch, into account: AccountID) throws -> MergeResult {
        try database.write { db in try MergeWriter(db: db, account: account).apply(batch) }
    }

    public func missing(from keys: [MessageKey], account: AccountID) throws -> Set<MessageKey> {
        try database.read { db in
            let statement = try db.cachedStatement(
                sql: "SELECT 1 FROM message WHERE account = ? AND chatID = ? AND stanzaID = ?")
            var phones = PhoneChats(db: db, account: account)
            var missing: Set<MessageKey> = []
            for key in keys {
                let chatID = try phones.chatID(key.chatID)
                if try Row.fetchOne(statement, arguments: [account.rawValue, chatID, key.stanzaID]) == nil { missing.insert(key) }
            }
            return missing
        }
    }

    /// Newest first. An empty filter returns every chat that has messages.
    public func chats(account: AccountID, nameFilter: String) throws -> [ChatSummary] {
        try database.read { db in try ArchiveQueries.chats(db, account: account, nameFilter: nameFilter) }
    }

    /// A page in reading order (oldest to newest) that ends just before `before`, or at the newest message when `nil`.
    public func messages(account: AccountID, chatID: String, before: ArchivedMessage?, limit: Int) throws -> [ArchivedMessage] {
        let page = PageQuery(account: account, chatID: chatID)
        return try database.read { db in try page.fetch(db, before.map { .before($0) } ?? .newest, limit: limit) }
    }

    /// A page centred on one message, for opening a search result.
    public func messages(around hit: ArchivedMessage, account: AccountID, chatID: String, limit: Int) throws -> [ArchivedMessage] {
        let page = PageQuery(account: account, chatID: chatID)
        return try database.read { db in try page.around(db, hit, limit: limit) }
    }

    /// `account == nil` searches every number. Dates include `from` and end before `to`.
    public func search(
        _ query: String, account: AccountID?, chatID: String? = nil, from: Date? = nil, to: Date? = nil, limit: Int
    ) throws -> [SearchHit] {
        try database.read { db in
            try SearchQueries.run(db, query: query, account: account, chatID: chatID, from: from, to: to, limit: limit)
        }
    }

    /// One message by its row, with its chat.
    public func message(rowID: Int64) throws -> SearchHit? {
        try database.read { db in try SearchQueries.message(db, rowID: rowID) }
    }

    /// The words read from a message's picture.
    public func pictureText(rowID: Int64) throws -> String? {
        try database.read { db in
            try String.fetchOne(db, sql: "SELECT text FROM mediaText WHERE messageID = ?", arguments: [rowID])
        }.nonEmpty
    }

    /// Earlier texts of an edited message, oldest first.
    public func editHistory(messageRowID: Int64) throws -> [MessageVersion] {
        try database.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT text, replacedAt FROM edit WHERE messageID = ? ORDER BY replacedAt, id",
                arguments: [messageRowID])
            return rows.map {
                MessageVersion(text: $0["text"], replacedAt: Date(timeIntervalSinceReferenceDate: $0["replacedAt"]))
            }
        }
    }

    public func beginRun(account: AccountID, sourceID: String, at date: Date) throws -> Int64 {
        try database.write { db in try RunQueries.begin(db, account: account, sourceID: sourceID, at: date) }
    }

    public func finishRun(_ id: Int64, result: MergeResult, error: String?, at date: Date) throws {
        try database.write { db in try RunQueries.finish(db, id: id, result: result, error: error, at: date) }
    }

    public func runs(account: AccountID?, limit: Int) throws -> [BackupRun] {
        try database.read { db in try RunQueries.list(db, account: account, limit: limit) }
    }
}
