import Foundation
import AskChatsCore

/// The `ArchiveStore` methods the interface uses. The demo archive implements the same ones.
protocol ArchiveReading: Sendable {
    func accounts() throws -> [AccountSummary]
    func setLabel(_ label: String?, for account: AccountID) throws
    func chats(account: AccountID, nameFilter: String) throws -> [ChatSummary]
    func messages(account: AccountID, chatID: String, before: ArchivedMessage?, limit: Int) throws -> [ArchivedMessage]
    func messages(around hit: ArchivedMessage, account: AccountID, chatID: String, limit: Int) throws -> [ArchivedMessage]
    func setMode(_ mode: SyncMode, for account: AccountID) throws
    func previewRemoval(_ request: RemovalRequest) throws -> RemovalPreview
    func remove(_ request: RemovalRequest, at date: Date) throws -> Removal?
    func restore(removal id: Int64) throws
    func removals() throws -> [Removal]
    func search(_ query: String, account: AccountID?, limit: Int) throws -> [SearchHit]
}

extension ArchiveStore: ArchiveReading {
    func search(_ query: String, account: AccountID?, limit: Int) throws -> [SearchHit] {
        try search(query, account: account, chatID: nil, limit: limit)
    }
}
