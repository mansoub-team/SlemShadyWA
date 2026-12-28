import Foundation

extension ExportTable {
    public static func payments(_ report: PaymentReport) -> ExportTable {
        let columns = [
            "Sent", "My number", "Chat", "Name", "Phone", "Amount", "Currency", "Provider", "Reference", "Direction",
            "Evidence", "Confidence", "Why", "Counted in totals", "Date on receipt", "From", "To", "Times seen", "Picture",
        ]
        let rows = report.payments.map { record -> [ExportCell] in
            let payment = record.payment
            return [
                .optional(record.sentAt), .optional(phone: record.account.rawValue), .optional(record.chatName),
                .optional(record.contactName), .optional(phone: record.phone), .number(payment.amount),
                .text(payment.currency), .text(payment.provider.title), .optional(payment.reference),
                .text(record.direction.rawValue), .text(record.evidence.rawValue), .text(payment.confidence.rawValue),
                .text(payment.reasons.joined(separator: "; ")), .text(record.countsInTotals ? "yes" : "no"), .optional(payment.paidAt), .optional(payment.sender),
                .optional(payment.receiver), .number(Decimal(record.duplicates.count + 1)),
                .optional(record.picturePath),
            ]
        }
        return ExportTable(name: "Payments", columns: columns, rows: rows)
    }

    /// One amount column per currency, so that sums stay numbers.
    public static func customers(_ customers: [Customer]) -> ExportTable {
        let currencies = Set(customers.flatMap { $0.paid.map(\.currency) }).sorted()
        let paid = (currencies.isEmpty ? ["EGP"] : currencies)
        let columns = ["Name", "Phone", "My numbers", "First message", "Last message", "Received", "Sent", "Payments"]
            + paid.map { "Paid \($0)" } + ["Unconfirmed payments", "May be older"]
        let rows = customers.map { customer -> [ExportCell] in
            let start: [ExportCell] = [
                .optional(customer.name), .optional(phone: customer.phone),
                .text(customer.numbers.map { "+" + $0.rawValue }.joined(separator: ", ")),
                .optional(customer.firstMessageAt), .optional(customer.lastMessageAt),
                .number(Decimal(customer.messagesReceived)), .number(Decimal(customer.messagesSent)),
                .number(Decimal(customer.paymentCount)),
            ]
            let amounts = paid.map { currency -> ExportCell in
                customer.paid.first { $0.currency == currency }.map { .number($0.amount) } ?? .empty
            }
            let end: [ExportCell] = [
                .number(Decimal(customer.unconfirmedPaymentCount)), .text(customer.mayBeOlder ? "yes" : "no"),
            ]
            return start + amounts + end
        }
        return ExportTable(name: "Customers", columns: columns, rows: rows)
    }

    public static func contacts(_ cards: [ContactCard]) -> ExportTable {
        ExportTable(name: "Contacts", columns: ["Name", "Phone"], rows: cards.map { [.optional($0.name), .optional(phone: $0.phone)] })
    }
}
