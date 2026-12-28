import Foundation
import Testing
@testable import AskChatsCore

/// A receipt that cannot be read must be named, or the totals look complete.
@Suite struct UnclearReceiptTests {
    private func report(_ words: String, _ query: PaymentQuery = PaymentQuery()) throws -> PaymentReport {
        let store = try memoryStore()
        try insightMerge(store, [
            insightMessage("good", insightCustomer, nil, 1, kind: .image), insightMessage("odd", insightSecondCustomer, nil, 2, kind: .image),
        ])
        try insightPicture(store, "good", insightCustomer, words: insightReceipt("500", reference: "111122223333"))
        try insightPicture(store, "odd", insightSecondCustomer, words: words)
        return try Payments.find(store, query)
    }

    @Test(arguments: [
        "InstaPay\nTransaction Successful\nl,5OO EGP\nReference Number 73I0927825",
        "تم التحويل بنجاح\nالمبلغ جنيه\nانستاباي\nرقم مرجعي 7٣ا٠٩٢",
        "Transaction Successful\nl,5OO EGP\n13 Oct 2026",
    ])
    func aTransferWithoutAReadableAmountIsListedAndNotAdded(words: String) throws {
        let report = try report(words)
        #expect(report.payments.map(\.payment.amount) == [500])
        #expect(report.unclear.map(\.chatID) == [insightSecondCustomer])
        #expect(report.unclear.first?.direction == .received)
        #expect(report.unclear.first?.picturePath == "\(accountA.rawValue)/odd.png")
        #expect(report.totals.map(\.count) == [1])
    }

    @Test(arguments: [
        "Family photo at the beach 2026", "InstaPay\nTransaction failed\nl,5OO EGP", "Menu\nPizza\nBurger", "قيد التنفيذ\nانستاباي 5",
        "Workout completed\n45 min", "الدفع عن طريق انستاباي\n01000000001",
    ])
    func otherPicturesAreNotListed(words: String) throws {
        #expect(try report(words).unclear.isEmpty)
    }

    @Test func theSameFiltersApply() throws {
        let words = "InstaPay\nTransaction Successful\nl,5OO EGP"
        #expect(try report(words, PaymentQuery(to: day(2))).unclear.isEmpty)
        #expect(try report(words, PaymentQuery(direction: .sent)).unclear.isEmpty)
        #expect(try report(words, PaymentQuery(accounts: [accountB])).unclear.isEmpty)
        #expect(try report(words, PaymentQuery(from: day(2), direction: .received)).unclear.count == 1)
    }
}
