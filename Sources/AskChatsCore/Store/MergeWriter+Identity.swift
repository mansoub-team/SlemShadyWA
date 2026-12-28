import Foundation
import GRDB

/// WhatsApp can name one person by a private `@lid` first and by phone number later. Everything archived
/// under the private ID then moves to the phone chat: one person, one chat, and deletions stay deleted.
extension MergeWriter {
    /// Moves every `@lid` chat whose number is known. It reads the chat list and contacts, never the messages.
    func joinPhoneChats() throws {
        let statement = try db.cachedStatement(sql: """
            SELECT chat.id AS lid, contact.phone AS phone FROM chat
            JOIN contact ON contact.account = chat.account AND contact.id = chat.id
            WHERE chat.account = ? AND chat.id LIKE '%@lid' AND contact.phone <> ''
            """)
        for row in try Row.fetchAll(statement, arguments: [account.rawValue]) {
            guard let target = PhoneChats.address(phone: row["phone"]) else { continue }
            try ChatJoin(writer: self, from: row["lid"], to: target).run()
        }
    }

    /// The batch with every private ID whose number is known written as the phone chat.
    func underPhones(_ batch: VersionedBatch) throws -> VersionedBatch {
        var phones = PhoneChats(db: db, account: account)
        var batch = batch
        for index in batch.chats.indices {
            let id = batch.chats[index].value.id, target = try phones.chatID(id)
            guard target != id else { continue }
            batch.chats[index].value.id = target
            // The private ID is no name for the phone chat.
            if batch.chats[index].value.name == WhatsAppID.user(id) { batch.chats[index].value.name = "" }
        }
        for index in batch.messages.indices {
            let id = batch.messages[index].value.key.chatID, target = try phones.chatID(id)
            if target != id { batch.messages[index].value.key.chatID = target }
            if let sender = batch.messages[index].value.senderID {
                let mapped = try phones.chatID(sender)
                if mapped != sender { batch.messages[index].value.senderID = mapped }
            }
        }
        for index in batch.edits.indices {
            batch.edits[index].key.chatID = try phones.chatID(batch.edits[index].key.chatID)
        }
        for index in batch.reactions.indices {
            let id = batch.reactions[index].value.message.chatID, target = try phones.chatID(id)
            if target != id { batch.reactions[index].value.message.chatID = target }
            let sender = batch.reactions[index].value.senderID
            let mapped = try phones.chatID(sender)
            if mapped != sender { batch.reactions[index].value.senderID = mapped }
        }
        return batch
    }
}

/// Which chat a private ID's messages belong in, remembered for one transaction.
struct PhoneChats {
    let db: Database
    let account: AccountID
    private var known: [String: String] = [:]

    init(db: Database, account: AccountID) {
        self.db = db
        self.account = account
    }

    mutating func chatID(_ id: String) throws -> String {
        guard id.hasSuffix("@lid") else { return id }
        if let found = known[id] { return found }
        let statement = try db.cachedStatement(sql: "SELECT phone FROM contact WHERE account = ? AND id = ?")
        let phone = try String.fetchOne(statement, arguments: [account.rawValue, id])
        let found = phone.flatMap(Self.address) ?? id
        known[id] = found
        return found
    }

    static func address(phone: String) -> String? {
        !phone.isEmpty && phone.allSatisfy { $0.isASCII && $0.isNumber } ? "\(phone)@c.us" : nil
    }
}
