import AskChatsCore
import Foundation

/// The questions about the business: the day, the customers, the money and the contacts.
struct InsightOperations: Sendable {
    let context: ToolContext

    /// Waiting chats listed per number; the count says how many there are in all.
    private static let waitingShown = 15

    // MARK: Overview

    func overview(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let account = try context.account(arguments, book)
        let asked = try Period.read(arguments, context)
        let today = try Period.span("today", context)
        // With only an end date, the period is that last day.
        let lastDay = asked.to.map { context.calendar.startOfDay(for: $0.addingTimeInterval(-1)) }
        let from = asked.from ?? min(today.start, lastDay ?? today.start)
        let to = asked.to ?? today.end
        let report = try Overview.make(store, from: from, to: to, timeZone: context.timeZone)
        let numbers = report.numbers.filter { account == nil || $0.account == account }
        // Every number asked about is in the report, because it came from the same archive.
        let total = account == nil ? report.total : numbers.first?.stats ?? report.total
        let fresh = Freshness.of(book, account, context)
        let rendered = numbers.map { number in
            JSONValue.record([
                "number": .string(number.account.rawValue), "label": .text(number.label), "mode": .string(number.mode.rawValue),
                "last_sync_at": number.lastSyncAt.map { .string(context.stamp($0)) } ?? .string("never"),
                "caught_up_at": number.caughtUpAt.map { .string(context.stamp($0)) } ?? .string("unknown"),
                "archive_starts_at": number.archiveStartsAt.map { .string(context.stamp($0)) },
            ]).merging(stats(number.stats, waiting: Self.waitingShown))
        }
        let data: Fields = [
            "from": .string(context.stamp(from)), "to_before": .string(context.stamp(to)), "numbers": .array(rendered),
            "total": stats(total, waiting: 0), "data_as_of": fresh.data,
        ]
        let summary = "\(Period(from: from, to: to).sentence(context) ?? "") \(total.messagesIn) received, \(total.messagesOut) sent, \(total.activeChats) active chat(s), "
            + "\(total.newCustomers) new customer(s), \(total.waitingCount) waiting for an answer. \(fresh.sentence)"
        return Reply(data: data, summary: summary, lines: rendered.flatMap(Self.overviewLines))
    }

    private func stats(_ stats: ActivityStats, waiting: Int) -> JSONValue {
        .record([
            "messages_in": .int(stats.messagesIn), "messages_out": .int(stats.messagesOut), "active_chats": .int(stats.activeChats),
            "new_customers": .int(stats.newCustomers), "waiting_count": .int(stats.waitingCount),
            "waiting": waiting == 0 ? nil : .array(stats.waiting.prefix(waiting).map { chat in
                .record([
                    "chat_id": .string(chat.chatID), "untrusted_name": .untrusted(chat.name, limit: 120), "phone": .text(chat.phone),
                    "waiting_since": .string(context.stamp(chat.since)),
                ])
            }),
            "median_first_reply_minutes": stats.medianFirstReplySeconds.map { .number(($0 / 6).rounded() / 10) },
            "busiest_hours": stats.busiestHours.isEmpty ? nil : .array(stats.busiestHours.map { .int($0.hour) }),
        ])
    }

    private static func overviewLines(_ number: JSONValue) -> [String] {
        let head = Terminal.join([
            Terminal.field(number, "label") ?? Terminal.field(number, "number"),
            "in \(Terminal.field(number, "messages_in") ?? "0")", "out \(Terminal.field(number, "messages_out") ?? "0")",
            "new \(Terminal.field(number, "new_customers") ?? "0")", "waiting \(Terminal.field(number, "waiting_count") ?? "0")",
        ])
        return [head] + (number["waiting"]?.list ?? []).map { chat in
            "    waiting since \(Terminal.time(chat, "waiting_since") ?? "?"): "
                + Terminal.join([Terminal.field(chat, "untrusted_name"), Terminal.field(chat, "phone")])
        }
    }

    // MARK: Customers

    func customerList(_ store: ArchiveStore, _ book: NumberBook, _ arguments: Arguments, limit: Int) throws -> CustomerList {
        let account = try context.account(arguments, book)
        let period = try Period.read(arguments, context)
        let query = CustomerQuery(
            accounts: account.map { [$0] }, firstSeenFrom: period.from, firstSeenTo: period.to,
            paidOnly: try arguments.flag("paid_only"),
            silentSince: try arguments.string("silent_since").map { try Period.span($0, context).start },
            search: try arguments.string("search"), limit: limit)
        return try Customers.list(store, query, timeZone: context.timeZone)
    }

    func customers(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let list = try customerList(store, book, arguments, limit: .max)
        let slice = Slice.take(
            total: list.total, offset: try arguments.offset, limit: try arguments.count("limit", default: 40, in: 1...200)
        ) { render(list.customers[$0]) }
        let fresh = Freshness.of(book, try context.account(arguments, book), context)
        var data = slice.paging(total: list.total)
        data["customers"] = .array(slice.items)
        data["archive_starts"] = .array(list.archiveStarts.map { start in
            .record([
                "number": .string(start.account.rawValue),
                "starts_at": start.archiveStartsAt.map { .string(context.stamp($0)) },
            ])
        })
        data["data_as_of"] = fresh.data
        return Reply(
            data: data,
            summary: "\(list.total) customer(s), most recent conversation first."
                + "\(try Period.read(arguments, context).sentence(context).map { " First message: \($0)" } ?? "") \(fresh.sentence)",
            lines: slice.items.map { customer in
                Terminal.join([
                    Terminal.time(customer, "last_message_at"), Terminal.field(customer, "untrusted_name"),
                    Terminal.field(customer, "phone").map { "+" + $0 } ?? "phone unknown",
                    Terminal.field(customer, "payments").map { "\($0) payment(s)" },
                    customer["may_be_older"]?.flag == true ? "(may be older than the archive)" : nil,
                ])
            })
    }

    private func render(_ customer: Customer) -> JSONValue {
        var paid: Fields = [:]
        for amount in customer.paid { paid[amount.currency] = .amount(amount.amount) }
        return .record([
            "untrusted_name": .untrusted(customer.name, limit: 120), "phone": .text(customer.phone),
            "phone_unknown": .mark(customer.phoneUnknown),
            "numbers": .array(customer.numbers.map { .string($0.rawValue) }),
            "chats": .array(customer.chats.prefix(5).map {
                .record(["number": .string($0.account.rawValue), "chat_id": .string($0.chatID)])
            }),
            "first_message_at": customer.firstMessageAt.map { .string(context.stamp($0)) },
            "last_message_at": customer.lastMessageAt.map { .string(context.stamp($0)) },
            "last_received_at": customer.lastReceivedAt.map { .string(context.stamp($0)) },
            "received": .int(customer.messagesReceived), "sent": .int(customer.messagesSent),
            "paid": paid.isEmpty ? nil : .object(paid),
            "payments": customer.paymentCount == 0 ? nil : .int(customer.paymentCount),
            "unconfirmed_payments": customer.unconfirmedPaymentCount == 0 ? nil : .int(customer.unconfirmedPaymentCount),
            "may_be_older": .mark(customer.mayBeOlder),
        ])
    }

    // MARK: Payments

    func paymentReport(_ store: ArchiveStore, _ book: NumberBook, _ arguments: Arguments) throws -> PaymentReport {
        let account = try context.account(arguments, book)
        let period = try Period.read(arguments, context)
        var direction: PaymentDirection?
        if let typed = try arguments.string("direction"), typed != "all" {
            guard let known = PaymentDirection(rawValue: typed) else {
                throw ToolError.usage("direction must be received, sent or all.")
            }
            direction = known
        }
        let query = PaymentQuery(accounts: account.map { [$0] }, from: period.from, to: period.to, direction: direction)
        return try Payments.find(store, query, timeZone: context.timeZone)
    }

    /// How much could be looked at, which belongs to every list of payments.
    static func coverage(_ report: PaymentReport) -> JSONValue {
        let coverage = report.coverage
        return .record([
            "pictures": .int(coverage.pictures), "saved": .int(coverage.saved), "read": .int(coverage.read),
            "not_read_yet": .int(coverage.saved - coverage.read), "missing": .int(coverage.missing),
            "unclear": .int(report.unclear.count),
        ])
    }

    static func coverageSentence(_ report: PaymentReport) -> String {
        let coverage = report.coverage
        let waiting = coverage.saved - coverage.read
        var sentence = "Of \(coverage.pictures) picture(s), \(coverage.read) were read"
            + (waiting > 0 ? ", \(waiting) are saved but not read yet" : "") + " and \(coverage.missing) were never saved."
        if !report.unclear.isEmpty {
            sentence += " \(report.unclear.count) look like a transfer whose amount could not be read, so they are in no total: look at them."
        }
        return "\(sentence) \(report.note)"
    }

    private static let unclearShown = 30

    func payments(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let report = try paymentReport(store, book, arguments)
        let slice = Slice.take(
            total: report.payments.count, offset: try arguments.offset,
            limit: try arguments.count("limit", default: 30, in: 1...200)
        ) { render(report.payments[$0], book) }
        let fresh = Freshness.of(book, try context.account(arguments, book), context)
        var data = slice.paging(total: report.payments.count)
        data["payments"] = .array(slice.items)
        data["totals"] = .array(report.totals.map { total in
            .record([
                "currency": .string(total.currency), "direction": .string(total.direction.rawValue),
                "amount": .amount(total.amount), "count": .int(total.count),
            ])
        })
        data["totals_count_only"] = .string(
            "Finished-looking screenshots. Payments with counted_in_totals false and unclear_pictures are listed, not added.")
        if !report.unclear.isEmpty {
            data["unclear_pictures"] = .array(report.unclear.prefix(Self.unclearShown).map { unclear($0, book) })
        }
        data["period"] = .text(try Period.read(arguments, context).sentence(context))
        data["coverage"] = Self.coverage(report)
        data["note"] = .string(report.note)
        data["data_as_of"] = fresh.data
        let totals = report.totals.map { "\($0.direction.rawValue) \($0.amount) \($0.currency) in \($0.count)" }
        let summary = "\(report.payments.count) payment(s) found"
            + (totals.isEmpty ? ". " : ": \(totals.joined(separator: ", ")). ")
            + (try Period.read(arguments, context).sentence(context).map { $0 + " " } ?? "")
            + "\(Self.coverageSentence(report)) \(fresh.sentence)"
        let unclearLines = report.unclear.prefix(Self.unclearShown).map { "#\($0.id)  \($0.sentAt.map(context.stamp)?.prefix(10) ?? "")  amount not readable" }
        return Reply(data: data, summary: summary, lines: slice.items.map { payment in
            Terminal.join([
                "#\(Terminal.field(payment, "id") ?? "")", Terminal.time(payment, "sent_at"),
                Terminal.field(payment, "amount"), Terminal.field(payment, "currency"), Terminal.field(payment, "direction"),
                Terminal.field(payment, "evidence"), Terminal.field(payment, "confidence"), Terminal.field(payment, "provider"),
                payment["counted_in_totals"]?.flag == true ? nil : "not in totals",
                Terminal.field(payment, "untrusted_contact_name") ?? Terminal.field(payment, "untrusted_chat_name"),
                Terminal.field(payment, "phone"), Terminal.field(payment, "untrusted_reference").map { "ref \($0)" },
            ])
        } + unclearLines)
    }

    private func unclear(_ receipt: UnclearReceipt, _ book: NumberBook) -> JSONValue {
        .record([
            "id": .int(receipt.id), "number": .string(receipt.account.rawValue), "label": .text(book.label(receipt.account)),
            "chat_id": .string(receipt.chatID), "untrusted_chat_name": .untrusted(receipt.chatName, limit: 120),
            "sent_at": receipt.sentAt.map { .string(context.stamp($0)) }, "direction": .string(receipt.direction.rawValue),
        ])
    }

    private func render(_ record: PaymentRecord, _ book: NumberBook) -> JSONValue {
        let payment = record.payment
        return .record([
            "id": .int(record.messageRowID), "number": .string(record.account.rawValue), "label": .text(book.label(record.account)),
            "chat_id": .string(record.chatID), "untrusted_chat_name": .untrusted(record.chatName, limit: 120),
            "untrusted_contact_name": .untrusted(record.contactName, limit: 120), "phone": .text(record.phone),
            "sent_at": record.sentAt.map { .string(context.stamp($0)) }, "amount": .amount(payment.amount),
            "currency": .string(payment.currency), "provider": .string(payment.provider.title),
            "untrusted_reference": .untrusted(payment.reference, limit: 80), "direction": .string(record.direction.rawValue),
            "evidence": .string(record.evidence.rawValue), "confidence": .string(payment.confidence.rawValue),
            "confidence_reasons": .array(payment.reasons.map { .string($0) }), "counted_in_totals": .bool(record.countsInTotals),
            "date_on_receipt": payment.paidAt.map { .string(context.stamp($0)) },
            "untrusted_from": .untrusted(payment.sender, limit: 120), "untrusted_to": .untrusted(payment.receiver, limit: 120),
            "times_seen": record.duplicates.isEmpty ? nil : .int(record.duplicates.count + 1),
            "has_picture": .mark(record.picturePath != nil),
        ])
    }

    // MARK: Contacts

    func contacts(_ arguments: Arguments) throws -> Reply {
        let store = try context.openStore()
        let book = try NumberBook.of(store)
        let account = try context.account(arguments, book)
        let cards = try ContactCard.list(store, accounts: account.map { [$0] })
        let slice = Slice.take(
            total: cards.count, offset: try arguments.offset, limit: try arguments.count("limit", default: 100, in: 1...500)
        ) { .record(["untrusted_name": .untrusted(cards[$0].name, limit: 120), "phone": .string(cards[$0].phone)]) }
        var data = slice.paging(total: cards.count)
        data["contacts"] = .array(slice.items)
        return Reply(data: data, summary: "\(cards.count) contact(s).", lines: slice.items.map { card in
            Terminal.join([Terminal.field(card, "phone").map { "+" + $0 }, Terminal.field(card, "untrusted_name")])
        })
    }
}
