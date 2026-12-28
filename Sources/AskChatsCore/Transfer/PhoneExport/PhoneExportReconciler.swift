import Foundation
import GRDB

public struct PhoneExportReconciliation: Sendable, Equatable {
    /// Imported copies folded into the message a sync brought.
    public var removed = 0
    /// Imported chats moved to the real chat they turned out to be.
    public var movedChats = 0
}

/// Run after a sync: what was imported and has now also been synced is kept once.
public enum PhoneExportReconciler {
    /// - Parameter media: When given, a copy's file that nothing uses any more is deleted.
    @discardableResult
    public static func run(
        _ store: ArchiveStore, account: AccountID, media: MediaFolder? = nil
    ) throws -> PhoneExportReconciliation {
        guard try store.database.read({ try hasImports($0, account: account) }) else {
            return PhoneExportReconciliation()
        }
        var result = PhoneExportReconciliation()
        var freed: [String] = []
        try store.database.write { db in
            result.movedChats = try moveChats(db, account: account)
            for (chatID, times) in try overlapping(db, account: account) {
                result.removed += try fold(db, account: account, chatID: chatID, times: times, freed: &freed)
            }
        }
        if let media {
            let unused = try store.database.read { db in
                try freed.filter {
                    try Row.fetchOne(db, sql: "SELECT 1 FROM message WHERE archivedPath = ? LIMIT 1", arguments: [$0]) == nil
                }
            }
            for path in Set(unused) { try media.delete(path) }
        }
        return result
    }

    private static func hasImports(_ db: Database, account: AccountID) throws -> Bool {
        try Row.fetchOne(db, sql: """
            SELECT 1 FROM message WHERE account = ? AND stanzaID >= ? AND stanzaID < ? LIMIT 1
            """, arguments: [account.rawValue, ImportedMessage.stanzaPrefix, ImportedMessage.stanzaEnd]) != nil
    }

    // MARK: Chats

    private static func moveChats(_ db: Database, account: AccountID) throws -> Int {
        let imported = try Row.fetchAll(db, sql: """
            SELECT id, kind, name FROM chat WHERE account = ? AND id >= ? AND id < ?
            """, arguments: [account.rawValue, ImportedMessage.stanzaPrefix, ImportedMessage.stanzaEnd])
        guard !imported.isEmpty else { return 0 }
        let directory = try ExportDirectory.load(db, account: account)
        var moved = 0
        for row in imported {
            let id: String = row["id"]
            guard ImportedMessage.isImported(chatID: id) else { continue }
            let name = exact(row["name"])
            let target: String?
            if ChatKind(rawValue: row["kind"]) == .group {
                target = try group(db, account: account, imported: id, named: name, directory: directory)
            } else {
                let targets = directory.contactTargets(name: name) { exact($0) == name }
                target = targets.count == 1 ? targets.first : nil
            }
            guard let target else { continue }
            try PhoneExportSQL.move(db, account: account, from: id, to: target)
            moved += 1
        }
        return moved
    }

    private static func exact(_ name: String) -> String {
        ExportText.trimmed(ExportText.withoutMarks(name)).precomposedStringWithCanonicalMapping
    }

    /// Group names are not unique for ever, so one message must also be found in both.
    private static func group(
        _ db: Database, account: AccountID, imported: String, named name: String, directory: ExportDirectory
    ) throws -> String? {
        let named = directory.chats.filter { $0.kind == .group && $0.id.hasSuffix("@g.us") && exact($0.name) == name }
        guard named.count == 1 else { return nil }
        let sql = "SELECT \(ExportRow.columns) FROM message WHERE account = ? AND chatID = ? AND removalID IS NULL"
        let copies = try Row.fetchAll(db, sql: sql, arguments: [account.rawValue, imported]).map(ExportRow.init(row:))
        let times = copies.map(\.probe.time)
        guard let first = times.min(), let last = times.max() else { return nil }
        let synced = try rows(db, account: account, chatID: named[0].id, times: first...last, includeRemovedSynced: false).filter { !$0.isImported }
        return ExportMatcher.pair(copies.map(\.probe), with: synced.map(\.probe)).isEmpty ? nil : named[0].id
    }

    // MARK: Messages

    /// The chats where an imported message has a synced one close in time (including removed synced rows).
    private static func overlapping(_ db: Database, account: AccountID) throws -> [(String, ClosedRange<Double>)] {
        try Row.fetchAll(db, sql: """
            SELECT i.chatID AS chatID, MIN(i.sortAt) AS first, MAX(i.sortAt) AS last FROM message AS i
            WHERE i.account = :account AND i.stanzaID >= :prefix AND i.stanzaID < :end AND i.removalID IS NULL
                AND EXISTS (
                    SELECT 1 FROM message AS s INDEXED BY messageOrder
                    WHERE s.account = i.account AND s.chatID = i.chatID
                        AND s.sortAt BETWEEN i.sortAt - 61 AND i.sortAt + 61
                        AND (s.stanzaID < :prefix OR s.stanzaID >= :end))
            GROUP BY i.chatID
            """, arguments: [
                "account": account.rawValue, "prefix": ImportedMessage.stanzaPrefix, "end": ImportedMessage.stanzaEnd,
            ]).map { ($0["chatID"], ($0["first"] as Double)...($0["last"] as Double)) }
    }

    private static func rows(
        _ db: Database, account: AccountID, chatID: String, times: ClosedRange<Double>,
        includeRemovedSynced: Bool = true
    ) throws -> [ExportRow] {
        let filter = includeRemovedSynced
            ? "(removalID IS NULL OR stanzaID < ? OR stanzaID >= ?)"
            : "removalID IS NULL"
        var args: StatementArguments = [account.rawValue, chatID, times.lowerBound - 61, times.upperBound + 61]
        if includeRemovedSynced { args += [ImportedMessage.stanzaPrefix, ImportedMessage.stanzaEnd] }
        return try Row.fetchAll(db, sql: """
            SELECT \(ExportRow.columns) FROM message
            WHERE account = ? AND chatID = ? AND sortAt BETWEEN ? AND ? AND \(filter) ORDER BY sortAt, id
            """, arguments: args)
            .map(ExportRow.init(row:))
    }

    private static func fold(
        _ db: Database, account: AccountID, chatID: String, times: ClosedRange<Double>, freed: inout [String]
    ) throws -> Int {
        let all = try rows(db, account: account, chatID: chatID, times: times)
        let copies = all.filter(\.isImported), synced = all.filter { !$0.isImported }
        let pairs = ExportMatcher.pair(copies.map(\.probe), with: synced.map(\.probe))
        for (copy, match) in pairs {
            if let path = copies[copy].archivedPath { freed.append(path) }
            if synced[match].probe.isRemoved {
                let copyID = copies[copy].rowID
                for table in ["messageSearch", "mediaSearch"] {
                    try db.execute(sql: "DELETE FROM \(table) WHERE rowid = ?", arguments: [copyID])
                }
                try db.execute(sql: "DELETE FROM message WHERE id = ?", arguments: [copyID])
            } else {
                try PhoneExportSQL.fold(db, copy: copies[copy].rowID, into: synced[match].rowID)
            }
        }
        return pairs.count
    }
}
