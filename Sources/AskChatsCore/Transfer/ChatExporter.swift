import Foundation
import GRDB

/// Writes one chat in a form that can be read without AskChats.
public enum ChatExporter {
    public static func writeText(
        store: ArchiveStore, account: AccountID, chatID: String, to url: URL, timeZone: TimeZone = .current
    ) throws {
        try write(store: store, account: account, chatID: chatID, to: url, format: TextFormat(timeZone: timeZone))
    }

    /// A single self-contained page. Media is named, not embedded.
    public static func writeHTML(
        store: ArchiveStore, account: AccountID, chatID: String, to url: URL, timeZone: TimeZone = .current
    ) throws {
        try write(store: store, account: account, chatID: chatID, to: url, format: HTMLFormat(timeZone: timeZone))
    }

    private static func write(
        store: ArchiveStore, account: AccountID, chatID: String, to url: URL, format: some ChatFormat
    ) throws {
        let files = FileManager.default
        if let type = SafePaths.itemType(url), type != .typeRegular { throw TransferError.destinationExists }
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard files.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        defer { try? files.removeItem(at: partial) }

        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        let bufferLimit = 256 * 1024
        var buffer = Data()
        buffer.reserveCapacity(bufferLimit + 4096)
        func flush() throws {
            guard !buffer.isEmpty else { return }
            try handle.write(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        func append(_ text: String) throws {
            buffer.append(contentsOf: text.utf8)
            if buffer.count >= bufferLimit { try flush() }
        }

        try store.database.read { db in
            var names = NameDirectory(db: db)
            let chat = try ArchiveQueries.chat(db, account: account.rawValue, id: chatID, names: &names)
            try append(format.header(chat: chat))
            try forEachMessage(db, account: account, chatID: chatID, names: &names) { try append(format.entry($0, in: chat)) }
            try append(format.footer)
        }
        try flush()
        try handle.close()
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: partial)
        } else {
            try files.moveItem(at: partial, to: url)
        }
    }

    private static func forEachMessage(
        _ db: Database, account: AccountID, chatID: String, names: inout NameDirectory,
        _ body: (ArchivedMessage) throws -> Void
    ) throws {
        // Load all reactions for the chat in one query instead of querying per message.
        var reactionsByStanza: [String: [Reaction]] = [:]
        let reactionCursor = try Row.fetchCursor(
            db,
            sql: """
                SELECT stanzaID, senderID, senderName, emoji, sentAt, isVote FROM reaction
                WHERE account = ? AND chatID = ? AND emoji <> '' ORDER BY sentAt, senderID
                """,
            arguments: [account.rawValue, chatID])
        while let reaction = try reactionCursor.next() {
            let stanzaID: String = reaction["stanzaID"]
            let sender: String = reaction["senderID"]
            var name: String? = reaction["senderName"]
            if name == nil { name = try names.senderName(account: account.rawValue, id: sender) }
            reactionsByStanza[stanzaID, default: []].append(Reaction(
                message: MessageKey(chatID: chatID, stanzaID: stanzaID), senderID: sender, senderName: name,
                emoji: reaction["emoji"], sentAt: Date(stored: reaction["sentAt"]), isVote: reaction["isVote"]))
        }

        let cursor = try Row.fetchCursor(
            db,
            sql: """
                SELECT id, \(StoredMessage.columns) FROM message
                WHERE account = ? AND chatID = ? AND removalID IS NULL ORDER BY sortAt, id
                """,
            arguments: [account.rawValue, chatID])
        while let row = try cursor.next() {
            var message = StoredMessage(row: row).message
            if message.senderName == nil, let sender = message.senderID {
                message.senderName = try names.senderName(account: account.rawValue, id: sender)
            }
            let reactions = reactionsByStanza[message.key.stanzaID] ?? []
            try body(ArchivedMessage(rowID: row["id"], message: message, reactions: reactions))
        }
    }
}
