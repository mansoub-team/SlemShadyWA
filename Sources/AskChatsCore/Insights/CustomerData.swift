import Foundation
import GRDB

/// Builds people out of chats. Groups, channels, broadcasts and the owner's own numbers are not people here.
enum CustomerData {
    /// A first message this close to the start of the archive may not be the first ever.
    static let archiveEdge: TimeInterval = 24 * 60 * 60

    /// When each number's archive begins.
    static func starts(_ db: Database, numbers: [String]) throws -> [String: Date] {
        var starts: [String: Date] = [:]
        let statement = try db.cachedStatement(sql: """
            SELECT MIN(sentAt) FROM message WHERE account = ? AND removalID IS NULL AND kind <> 'system'
            """)
        for number in numbers {
            starts[number] = Date(stored: try Double.fetchOne(statement, arguments: [number]))
        }
        return starts
    }

    /// Keyed by phone, or by the private ID when the phone is unknown.
    static func people(
        _ db: Database, numbers: [String], people: PeopleDirectory, starts: [String: Date]
    ) throws -> [String: Customer] {
        let filter = InsightSQL.within("account", numbers)
        let rows = try Row.fetchCursor(db, sql: """
            SELECT account, chatID, MIN(sentAt) AS first, MAX(sentAt) AS last,
                MAX(CASE WHEN NOT isFromMe THEN sentAt END) AS lastReceived,
                SUM(NOT isFromMe) AS received, SUM(isFromMe) AS sent
            FROM message WHERE removalID IS NULL AND kind <> 'system' AND \(filter.sql)
            GROUP BY account, chatID ORDER BY account, chatID
            """, arguments: filter.arguments)
        var customers: [String: Customer] = [:]
        while let row = try rows.next() {
            let number: String = row["account"], chatID: String = row["chatID"]
            guard let account = AccountID(rawValue: number), people.kind(account: number, chatID: chatID) == .person else {
                continue
            }
            let phone = people.phone(account: number, id: chatID)
            // A short code such as WhatsApp's own service chat has no phone and is nobody.
            if phone == nil, WhatsAppID.phone(chatID) != nil { continue }
            if let phone, people.ownNumbers.contains(phone) { continue }
            let key = phone ?? chatID
            var customer = customers[key] ?? Customer(
                id: key, phone: phone, phoneUnknown: phone == nil, name: nil, chats: [], numbers: [],
                messagesReceived: 0, messagesSent: 0, paid: [], paymentCount: 0, unconfirmedPaymentCount: 0,
                mayBeOlder: false)
            customer.name = customer.name ?? people.name(account: number, id: chatID)
            customer.chats.append(CustomerChat(account: account, chatID: chatID))
            if !customer.numbers.contains(account) { customer.numbers.append(account) }
            customer.messagesReceived += row["received"] as Int
            customer.messagesSent += row["sent"] as Int
            let first = Date(stored: row["first"])
            if let first, customer.firstMessageAt.map({ first < $0 }) ?? true {
                customer.firstMessageAt = first
                customer.mayBeOlder = starts[number].map { first.timeIntervalSince($0) <= archiveEdge } ?? false
            }
            customer.lastMessageAt = latest(customer.lastMessageAt, Date(stored: row["last"]))
            customer.lastReceivedAt = latest(customer.lastReceivedAt, Date(stored: row["lastReceived"]))
            customers[key] = customer
        }
        return customers
    }

    private static func latest(_ a: Date?, _ b: Date?) -> Date? { [a, b].compactMap { $0 }.max() }

    /// Money that came in, credited to the person who sent the message.
    static func addPayments(_ records: [PaymentRecord], to customers: inout [String: Customer]) {
        for record in records where record.direction == .received {
            let key = record.phone ?? record.senderID ?? record.chatID
            guard var customer = customers[key] else { continue }
            if record.countsInTotals {
                customer.paymentCount += 1
                let currency = record.payment.currency
                if let index = customer.paid.firstIndex(where: { $0.currency == currency }) {
                    customer.paid[index].amount += record.payment.amount
                } else {
                    customer.paid.append(CurrencyAmount(currency: currency, amount: record.payment.amount))
                    customer.paid.sort { $0.currency < $1.currency }
                }
            } else {
                customer.unconfirmedPaymentCount += 1
            }
            customers[key] = customer
        }
    }
}
