import Foundation
import GRDB

/// Modes, removals and media: everything about the archive that is not merging or reading chats.
extension ArchiveStore {
    /// A number the archive has never seen is asked about.
    public func mode(for account: AccountID) throws -> SyncMode {
        let stored = try database.read { db in
            try String.fetchOne(db, sql: "SELECT mode FROM account WHERE id = ?", arguments: [account.rawValue])
        }
        return stored.flatMap(SyncMode.init(rawValue:)) ?? .ask
    }

    public func setMode(_ mode: SyncMode, for account: AccountID) throws {
        try database.write { db in
            try MergeWriter(db: db, account: account).ensureAccount()
            try db.execute(sql: "UPDATE account SET mode = ? WHERE id = ?", arguments: [mode.rawValue, account.rawValue])
        }
    }

    func mappingVersion(of account: AccountID) throws -> Int {
        try database.read {
            try Int.fetchOne($0, sql: "SELECT mappingVersion FROM account WHERE id = ?", arguments: [account.rawValue]) ?? 0
        }
    }

    func setMappingVersion(_ version: Int, of account: AccountID) throws {
        try database.write {
            try $0.execute(
                sql: "UPDATE account SET mappingVersion = ? WHERE id = ?", arguments: [version, account.rawValue])
        }
    }

    public func setCaughtUp(_ account: AccountID, at date: Date) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE account SET caughtUpAt = ? WHERE id = ?",
                arguments: [date.timeIntervalSinceReferenceDate, account.rawValue])
        }
    }

    public func previewRemoval(_ request: RemovalRequest) throws -> RemovalPreview {
        try database.read { try RemovalQueries.preview($0, request) }
    }

    /// Hides the messages. They can be restored until `Removal.gone`. `nil` when nothing matched.
    public func remove(_ request: RemovalRequest, at date: Date = .now) throws -> Removal? {
        try database.write { try RemovalQueries.remove($0, request, at: date) }
    }

    public func restore(removal id: Int64) throws { try database.write { try RemovalQueries.restore($0, id: id) } }

    /// Removals that can still be undone, newest first.
    public func removals() throws -> [Removal] { try database.read(RemovalQueries.list) }

    /// Erases removals whose time is up, with files nothing else uses.
    public func eraseExpiredRemovals(media: MediaFolder, now: Date = .now) throws {
        let limit = now.addingTimeInterval(-Removal.keptFor)
        let freed = try database.write { try RemovalQueries.erase($0, removedBefore: limit, now: now) }
        for path in freed { try media.delete(path) }
    }

    public func mediaWanted(account: AccountID, kinds: Set<MessageKind>, limit: Int, now: Date = .now) throws -> [MediaRequest] {
        try database.read { try MediaQueries.wanted($0, account: account, kinds: kinds, limit: limit, now: now) }
    }

    public func mediaSaved(_ id: Int64, path: String) throws { try database.write { try MediaQueries.saved($0, id: id, path: path) } }

    /// `reason` must not contain message text or numbers.
    public func mediaFailed(_ id: Int64, reason: String, at date: Date = .now) throws {
        try database.write { try MediaQueries.failed($0, id: id, reason: reason, at: date) }
    }

    public func unreadPictureCount() throws -> Int { try database.read(MediaQueries.unreadCount) }

    public func picturesToRead(limit: Int) throws -> [PictureToRead] { try database.read { try MediaQueries.unread($0, limit: limit) } }

    public func savePictureText(_ id: Int64, text: String, at date: Date = .now) throws {
        try database.write { try MediaQueries.saveText($0, id: id, text: text, at: date) }
    }
}
