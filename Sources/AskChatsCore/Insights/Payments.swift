import Foundation
import GRDB

public struct PaymentQuery: Codable, Sendable, Hashable {
    /// `nil` means every number.
    public var accounts: [AccountID]?
    /// Payments first sent at or after this.
    public var from: Date?
    /// Payments first sent before this.
    public var to: Date?
    public var direction: PaymentDirection?

    public init(accounts: [AccountID]? = nil, from: Date? = nil, to: Date? = nil, direction: PaymentDirection? = nil) {
        self.accounts = accounts; self.from = from; self.to = to; self.direction = direction
    }
}

/// One message that shows a payment.
public struct PaymentCopy: Codable, Sendable, Hashable {
    public var account: AccountID
    public var chatID: String
    public var messageRowID: Int64
    public var sentAt: Date?
    public var direction: PaymentDirection
    public var evidence: PaymentEvidence
    /// Path of the picture inside the archive's media folder.
    public var picturePath: String?
}

/// One payment, however many messages show it. The fields describe the strongest of them.
public struct PaymentRecord: Codable, Sendable, Hashable, Identifiable {
    public var account: AccountID
    public var chatID: String
    public var chatName: String
    /// The person on the other side; in a group, whoever sent the message.
    public var contactName: String?
    public var phone: String?
    /// The other side's WhatsApp ID when known (the sender in a group, or the chat in a direct chat).
    public var senderID: String? = nil
    /// When it was first sent.
    public var sentAt: Date?
    public var picturePath: String?
    public var messageRowID: Int64
    public var direction: PaymentDirection
    public var evidence: PaymentEvidence
    public var payment: ParsedPayment
    /// Other messages showing the same payment.
    public var duplicates: [PaymentCopy]
    public var id: Int64 { messageRowID }

    /// Only finished-looking screenshots are added into totals.
    public var countsInTotals: Bool { evidence == .screenshot && payment.confidence >= .medium }
}

public struct PaymentTotal: Codable, Sendable, Hashable {
    public var currency: String
    public var direction: PaymentDirection
    public var amount: Decimal
    public var count: Int

    static func of(_ records: [PaymentRecord]) -> [PaymentTotal] {
        var totals: [String: PaymentTotal] = [:]
        for record in records where record.countsInTotals {
            let key = record.payment.currency + " " + record.direction.rawValue
            var total = totals[key] ?? PaymentTotal(
                currency: record.payment.currency, direction: record.direction, amount: 0, count: 0)
            total.amount += record.payment.amount
            total.count += 1
            totals[key] = total
        }
        return totals.keys.sorted().compactMap { totals[$0] }
    }
}

/// How much of the period's pictures could be looked at.
public struct PictureCoverage: Codable, Sendable, Hashable {
    public var pictures: Int
    /// The file is in the archive.
    public var saved: Int
    /// Its words have been read.
    public var read: Int
    /// The file was never saved, so a receipt in it cannot be seen.
    public var missing: Int
}

/// A picture that tells of a transfer whose amount could not be read. Not in any total.
public struct UnclearReceipt: Codable, Sendable, Hashable, Identifiable {
    public var account: AccountID
    public var chatID: String
    public var chatName: String
    public var sentAt: Date?
    public var picturePath: String?
    public var messageRowID: Int64
    public var direction: PaymentDirection
    public var id: Int64 { messageRowID }
}

public struct PaymentReport: Codable, Sendable, Hashable {
    public static let screenshotWarning =
        "A screenshot is evidence, not proof that money arrived. Check the InstaPay, wallet or bank account before relying on it."

    /// Newest first.
    public var payments: [PaymentRecord]
    public var totals: [PaymentTotal]
    /// Newest first.
    public var unclear: [UnclearReceipt] = []
    public var coverage: PictureCoverage
    public var note: String
}

/// Payments found in the words of pictures and messages.
public enum Payments {
    /// Copies without a reference number count as one payment when they are this close together.
    static let nearWindow: TimeInterval = 15 * 60

    public static func find(
        _ store: ArchiveStore, _ query: PaymentQuery = PaymentQuery(), timeZone: TimeZone = .current
    ) throws -> PaymentReport {
        try store.database.read { db in
            let people = try PeopleDirectory(db)
            func isWanted(_ direction: PaymentDirection, _ date: Date?) -> Bool {
                (query.direction == nil || direction == query.direction) && isInside(date, from: query.from, to: query.to)
            }
            let found = try PaymentSightings.find(db, accounts: query.accounts, timeZone: timeZone)
            let records = records(found.payments, people: people).filter { isWanted($0.direction, $0.sentAt) }
            let unclear = found.unclear.filter { isWanted($0.direction, $0.sentAt) }.compactMap { sighting in
                AccountID(rawValue: sighting.account).map {
                    UnclearReceipt(
                        account: $0, chatID: sighting.chatID,
                        chatName: people.title(account: sighting.account, id: sighting.chatID), sentAt: sighting.sentAt,
                        picturePath: sighting.picturePath, messageRowID: sighting.rowID, direction: sighting.direction)
                }
            }.sorted { ($0.sentAt ?? .distantPast, $0.messageRowID) > ($1.sentAt ?? .distantPast, $1.messageRowID) }
            return PaymentReport(
                payments: records, totals: PaymentTotal.of(records), unclear: unclear, coverage: try coverage(db, query),
                note: PaymentReport.screenshotWarning)
        }
    }

    static func isInside(_ date: Date?, from: Date?, to: Date?) -> Bool {
        if from == nil, to == nil { return true }
        guard let date else { return false }
        return (from.map { date >= $0 } ?? true) && (to.map { date < $0 } ?? true)
    }

    /// Every payment of the numbers, merged and newest first. Dates are not filtered here, so that a
    /// receipt sent again later stays one payment, dated when it first appeared.
    static func records(
        _ db: Database, accounts: [AccountID]?, people: PeopleDirectory, timeZone: TimeZone
    ) throws -> [PaymentRecord] {
        records(try PaymentSightings.find(db, accounts: accounts, timeZone: timeZone).payments, people: people)
    }

    private static func records(_ sightings: [PaymentSighting], people: PeopleDirectory) -> [PaymentRecord] {
        PaymentMerge.merge(sightings).compactMap { record(for: $0, people: people) }
            .sorted { ($0.sentAt ?? .distantPast, $0.messageRowID) > ($1.sentAt ?? .distantPast, $1.messageRowID) }
    }

    private static func record(for group: [PaymentSighting], people: PeopleDirectory) -> PaymentRecord? {
        // The strongest copy describes the payment; one passed between the owner's own numbers only as a last resort.
        let outside = group.filter { sighting in
            people.phone(account: sighting.account, id: sighting.chatID).map { !people.ownNumbers.contains($0) } ?? true
        }
        guard let best = (outside.isEmpty ? group : outside).max(by: { $0.strength < $1.strength }),
              let account = AccountID(rawValue: best.account) else { return nil }
        let isPerson = people.kind(account: best.account, chatID: best.chatID) == .person
        // In a group the other side of the owner's own message is nobody in particular.
        let other = isPerson ? best.chatID : best.direction == .received ? best.senderID : nil
        let duplicates = group.filter { $0.rowID != best.rowID }.sorted { $0.rowID < $1.rowID }.compactMap(\.copy)
        return PaymentRecord(
            account: account, chatID: best.chatID, chatName: people.title(account: best.account, id: best.chatID),
            contactName: other.flatMap { people.name(account: best.account, id: $0) } ?? (isPerson ? nil : best.senderName),
            phone: other.flatMap { people.phone(account: best.account, id: $0) },
            senderID: other,
            sentAt: group.compactMap(\.sentAt).min(), picturePath: best.picturePath, messageRowID: best.rowID,
            direction: best.direction, evidence: best.evidence, payment: best.payment, duplicates: duplicates)
    }

    private static func coverage(_ db: Database, _ query: PaymentQuery) throws -> PictureCoverage {
        let numbers = InsightSQL.within("message.account", try InsightSQL.accounts(db, query.accounts))
        var conditions = [numbers.sql, "hasMedia", "kind = 'image'", "removalID IS NULL", InsightSQL.conversationsOnly]
        var arguments = numbers.arguments
        if let from = query.from {
            conditions.append("sentAt >= ?")
            arguments += [from.timeIntervalSinceReferenceDate]
        }
        if let to = query.to {
            conditions.append("sentAt < ?")
            arguments += [to.timeIntervalSinceReferenceDate]
        }
        if let direction = query.direction {
            conditions.append(direction == .sent ? "isFromMe" : "NOT isFromMe")
        }
        let row = try Row.fetchOne(db, sql: """
            SELECT COUNT(*) AS pictures, COUNT(archivedPath) AS saved, COUNT(mediaText.messageID) AS read
            FROM message LEFT JOIN mediaText ON mediaText.messageID = message.id
            WHERE \(conditions.joined(separator: " AND "))
            """, arguments: arguments)
        let pictures: Int = row?["pictures"] ?? 0, saved: Int = row?["saved"] ?? 0
        return PictureCoverage(pictures: pictures, saved: saved, read: row?["read"] ?? 0, missing: pictures - saved)
    }
}
