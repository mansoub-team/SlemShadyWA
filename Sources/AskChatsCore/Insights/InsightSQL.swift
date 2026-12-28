import Foundation
import GRDB

/// Pieces shared by the insight queries.
enum InsightSQL {
    /// Status, broadcasts and channels are not conversations with anyone.
    static let conversationsOnly = "message.chatID NOT LIKE '%@newsletter' AND message.chatID NOT LIKE '%@broadcast'"

    /// Text holding a digit, Latin or Arabic-Indic. Nothing without one can be a payment.
    static func hasDigit(_ column: String) -> String { "\(column) GLOB '*[0-9٠-٩۰-۹]*'" }

    /// `nil` means every number. The list is always written out, so indexes that start with `account` serve it.
    static func accounts(_ db: Database, _ wanted: [AccountID]?) throws -> [String] {
        try wanted.map { $0.map(\.rawValue) } ?? String.fetchAll(db, sql: "SELECT id FROM account ORDER BY id")
    }

    /// `IN ()` is valid in SQLite and matches nothing.
    static func within(_ column: String, _ values: [String]) -> (sql: String, arguments: StatementArguments) {
        ("\(column) IN (\(databaseQuestionMarks(count: values.count)))", StatementArguments(values))
    }
}

/// Who is behind a chat or sender ID, loaded once for the length of one read.
struct PeopleDirectory {
    private struct Entry {
        var name: String?
        var phone: String?
    }

    struct ChatEntry {
        var kind: ChatKind
        var name: String
    }

    private var contacts: [String: Entry] = [:]
    private var phonesByID: [String: String] = [:]
    private var namesByPhone: [String: String] = [:]
    private var chats: [String: ChatEntry] = [:]
    /// The archived numbers themselves.
    let ownNumbers: Set<String>

    /// WhatsApp's own service chats and other short codes are shorter than any phone number.
    private static let shortestPhone = 7

    init(_ db: Database) throws {
        ownNumbers = Set(try String.fetchAll(db, sql: "SELECT id FROM account").map(Self.normalizePhone))
        let rows = try Row.fetchCursor(db, sql: "SELECT account, id, phone, name FROM contact ORDER BY account, id")
        while let row = try rows.next() {
            let account: String = row["account"], id: String = row["id"]
            let rawPhone = (row["phone"] as String?).nonEmpty
            let phone = rawPhone.map(Self.normalizePhone)
            let stored: String? = row["name"]
            let name = NameRank(stored, id: id) == .real ? stored : nil
            contacts[Self.key(account, id)] = Entry(name: name, phone: phone)
            guard let number = phone ?? WhatsAppID.phone(id).map(Self.normalizePhone) else { continue }
            if let phone { phonesByID[id] = phone }
            if let name, namesByPhone[number] == nil { namesByPhone[number] = name }
        }
        let chatRows = try Row.fetchCursor(db, sql: "SELECT account, id, kind, name FROM chat")
        while let row = try chatRows.next() {
            let id: String = row["id"]
            let guessed = ChatKind.guessed(from: id)
            let kind = guessed == .person ? (ChatKind(rawValue: row["kind"]) ?? .person) : guessed
            chats[Self.key(row["account"], id)] = ChatEntry(kind: kind, name: row["name"])
        }
    }

    private static func key(_ account: String, _ id: String) -> String { account + "\u{0}" + id }

    func kind(account: String, chatID: String) -> ChatKind {
        chats[Self.key(account, chatID)]?.kind ?? .guessed(from: chatID)
    }

    /// Digits with the country code, or `nil` when only a private ID is known.
    func phone(account: String, id: String) -> String? {
        let found = WhatsAppID.phone(id) ?? contacts[Self.key(account, id)]?.phone ?? phonesByID[id]
        guard let found else { return nil }
        let digits = Self.normalizePhone(found)
        return digits.count >= Self.shortestPhone ? digits : nil
    }

    /// Strips `00` international prefix and normalizes Egyptian local mobile `01[0125]...` to `201...`.
    static func normalizePhone(_ raw: String) -> String {
        var digits = raw.filter(\.isNumber)
        if digits.hasPrefix("00"), digits.count > 9 { digits.removeFirst(2) }
        if digits.count == 11, digits.hasPrefix("01"),
           let third = digits.dropFirst(2).first, "0125".contains(third) {
            digits = "2" + digits
        }
        return digits
    }

    /// A real name, never a number or an ID.
    func name(account: String, id: String) -> String? {
        if let stored = chats[Self.key(account, id)]?.name, NameRank(stored, id: id) == .real { return stored }
        if let name = contacts[Self.key(account, id)]?.name { return name }
        return phone(account: account, id: id).flatMap { namesByPhone[$0] }
    }

    /// What to show for a chat or person: a name, else the number, else the ID.
    func title(account: String, id: String) -> String {
        name(account: account, id: id) ?? phone(account: account, id: id).map { "+" + $0 }
            ?? String(id.prefix { $0 != "@" })
    }
}
