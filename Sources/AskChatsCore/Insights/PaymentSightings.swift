import Foundation
import GRDB

/// A message whose words read as a payment, before copies are merged.
struct PaymentSighting {
    var rowID: Int64
    var account: String
    var chatID: String
    var senderID: String?
    var senderName: String?
    var direction: PaymentDirection
    var sentAt: Date?
    var picturePath: String?
    var evidence: PaymentEvidence
    var payment: ParsedPayment

    /// A screenshot beats a claim, what the other side sent beats a forward of it, then the surer reading.
    var strength: (Int, Int, Int, Int, Int64) {
        (evidence == .screenshot ? 1 : 0, direction == .received ? 1 : 0,
         PaymentConfidence.allCases.firstIndex(of: payment.confidence) ?? 0, payment.reference == nil ? 0 : 1, -rowID)
    }

    var copy: PaymentCopy? {
        AccountID(rawValue: account).map {
            PaymentCopy(
                account: $0, chatID: chatID, messageRowID: rowID, sentAt: sentAt, direction: direction,
                evidence: evidence, picturePath: picturePath)
        }
    }
}

enum PaymentSightings {
    /// Starts of words a written claim can begin with, so that only those messages are parsed.
    private static let claimWords = [
        "حول", "وحول", "فحول", "دفع", "ودفع", "فدفع", "بعت", "وبعت", "فبعت", "تحويل", "التحويل", "اتحول", "واتحول",
        "transferred", "paid", "sent", "haw", "hwl", "7aw", "7wl", "7w", "daf", "df3", "ba3a",
    ]
    private static let claimExpression = claimWords.map { "\"\($0)\"*" }.joined(separator: " OR ")

    private static let columns = """
        message.id, message.account, message.chatID, message.senderID, message.senderName, message.isFromMe,
        message.sentAt, message.kind, message.archivedPath
        """

    struct Found {
        var payments: [PaymentSighting] = []
        /// Receipts whose amount could not be read; their `payment` holds none.
        var unclear: [PaymentSighting] = []
    }

    static func find(_ db: Database, accounts: [AccountID]?, timeZone: TimeZone) throws -> Found {
        let numbers = InsightSQL.within("message.account", try InsightSQL.accounts(db, accounts))
        var found = try receipts(db, numbers, timeZone: timeZone)
        let pictures = Set(found.payments.map(\.rowID))
        found.payments += try claims(db, numbers, timeZone: timeZone).payments.filter { !pictures.contains($0.rowID) }
        return found
    }

    private static func receipts(
        _ db: Database, _ numbers: (sql: String, arguments: StatementArguments), timeZone: TimeZone
    ) throws -> Found {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT \(columns), mediaText.text AS words
            FROM mediaText JOIN message ON message.id = mediaText.messageID
            WHERE message.removalID IS NULL AND message.kind = 'image' AND \(InsightSQL.hasDigit("mediaText.text"))
                AND \(numbers.sql) AND \(InsightSQL.conversationsOnly)
            """, arguments: numbers.arguments)
        return try sightings(rows, evidence: .screenshot, timeZone: timeZone)
    }

    /// `CROSS JOIN` makes SQLite start from the text index.
    private static func claims(
        _ db: Database, _ numbers: (sql: String, arguments: StatementArguments), timeZone: TimeZone
    ) throws -> Found {
        var arguments: StatementArguments = [claimExpression]
        arguments += numbers.arguments
        let rows = try Row.fetchCursor(db, sql: """
            SELECT \(columns), message.text AS words
            FROM (SELECT rowid AS hit FROM messageSearch WHERE messageSearch MATCH ?) CROSS JOIN message ON message.id = hit
            WHERE message.removalID IS NULL AND message.kind NOT IN ('system', 'deleted')
                AND \(InsightSQL.hasDigit("message.text")) AND \(numbers.sql) AND \(InsightSQL.conversationsOnly)
            """, arguments: arguments)
        return try sightings(rows, evidence: .claimed, timeZone: timeZone)
    }

    private static func sightings(
        _ rows: RowCursor, evidence: PaymentEvidence, timeZone: TimeZone
    ) throws -> Found {
        var candidates: [(words: String, sighting: PaymentSighting)] = []
        let unread = ParsedPayment(amount: 0)
        while let row = try rows.next() {
            let isFromMe: Bool = row["isFromMe"]
            let kind: String = row["kind"]
            candidates.append((row["words"], PaymentSighting(
                rowID: row["id"], account: row["account"], chatID: row["chatID"], senderID: row["senderID"],
                senderName: row["senderName"], direction: isFromMe ? .sent : .received,
                sentAt: Date(stored: row["sentAt"]), picturePath: kind == MessageKind.image.rawValue ? row["archivedPath"] : nil,
                evidence: evidence, payment: unread)))
        }
        // Many chats repeat the same words, so each text is parsed once.
        let parsed = ParsedTexts.parse(Array(Set(candidates.map(\.words))), evidence: evidence, timeZone: timeZone)
        var found = Found()
        for (words, sighting) in candidates {
            if let payment = parsed.payments[words] {
                var sighting = sighting
                sighting.payment = payment
                found.payments.append(sighting)
            } else if parsed.unclear.contains(words) {
                found.unclear.append(sighting)
            }
        }
        return found
    }
}

/// Parses many texts on all cores; a large archive has thousands of them.
private final class ParsedTexts: @unchecked Sendable {
    private static let chunk = 64
    private let lock = NSLock()
    /// Only touched while `lock` is held, or after all the work has ended.
    private var payments: [String: ParsedPayment] = [:]
    private var unclear: Set<String> = []

    static func parse(
        _ texts: [String], evidence: PaymentEvidence, timeZone: TimeZone
    ) -> (payments: [String: ParsedPayment], unclear: Set<String>) {
        let results = ParsedTexts()
        DispatchQueue.concurrentPerform(iterations: (texts.count + chunk - 1) / chunk) { index in
            let part = texts[index * chunk..<min((index + 1) * chunk, texts.count)]
            let parsed = part.map { text in (text, PaymentParser.parse(text, from: evidence, timeZone: timeZone)) }
            let unclear = parsed.filter { evidence == .screenshot && $0.1 == nil && PaymentParser.isUnclear($0.0) }.map(\.0)
            results.lock.withLock {
                for case (let text, let payment?) in parsed { results.payments[text] = payment }
                results.unclear.formUnion(unclear)
            }
        }
        return (results.payments, results.unclear)
    }
}

/// Puts together the messages that show one payment: a claim and its receipt, or a receipt sent twice.
enum PaymentMerge {
    private struct Group {
        var items: [PaymentSighting]
        var reference: String?
        var startedAt: Date?
    }

    static func merge(_ sightings: [PaymentSighting]) -> [[PaymentSighting]] {
        var groups: [Group] = []
        var byReference: [String: Int] = [:]
        var nearby: [String: [Int]] = [:]
        let ordered = sightings.sorted { ($0.sentAt ?? .distantPast, $0.rowID) < ($1.sentAt ?? .distantPast, $1.rowID) }
        for item in ordered {
            // The same number with another amount or currency is another payment.
            let reference = item.payment.reference.map {
                "\(item.payment.provider.rawValue) \($0.lowercased()) \(item.payment.currency) \(item.payment.amount)"
            }
            let place = [item.account, item.chatID, item.direction.rawValue, item.payment.currency, "\(item.payment.amount)"]
                .joined(separator: "\u{0}")
            let index: Int
            if let reference, let known = byReference[reference] {
                index = known
            } else if let near = nearby[place]?.last(where: { accepts(groups[$0], item, reference: reference) }) {
                index = near
            } else {
                index = groups.count
                groups.append(Group(items: [], reference: nil, startedAt: item.sentAt))
            }
            groups[index].items.append(item)
            if let reference {
                groups[index].reference = reference
                byReference[reference] = index
            }
            if nearby[place]?.contains(index) != true { nearby[place, default: []].append(index) }
        }
        return groups.map(\.items)
    }

    /// Two different reference numbers are two payments.
    private static func accepts(_ group: Group, _ item: PaymentSighting, reference: String?) -> Bool {
        if reference != nil, group.reference != nil { return false }
        guard let start = group.startedAt, let date = item.sentAt else { return false }
        return abs(date.timeIntervalSince(start)) <= Payments.nearWindow
    }
}
